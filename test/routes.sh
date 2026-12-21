#!/usr/bin/env bash
# Makes each of the three DEXes win in turn, with the guard on, on a local fork.
# Usage: FORK_RPC_URL=https://... test/routes.sh
set -euo pipefail
cd "$(dirname "$0")/.."
HOLD_CLOCK=1
. test/fork-env.sh

WETH=0x82aF49447D8a07e3bd95BD0d56f35241523fBab1
QUOTER=0x5e55c9e631fae526cd4b0526c4818d6e0a9ef0e3
UNISWAP=0xC6962004f452bE9203591991D15f6b388e09E8D0
SUSHI=0xf3Eb87C1F6020982173C908E7eB31aA66c1f0296
WOOFI=0x5520385bFcf07Ec87C4c53A7d8d65595Dff69FA4
THIN=0xB658eE5c63922d2852f24458efFA2Bfa2cBA3574 # SushiSwap 0.01% pool, almost empty
AMOUNT=1000000000
fail() { echo "FAIL: $1" >&2; exit 1; }

v3_quote() {
  cast call $QUOTER 'quoteExactInputSingleWithPool((address,address,uint256,address,uint24,uint160))(uint256,uint160,uint32,uint256)' \
    "($USDC,$WETH,$AMOUNT,$1,500,0)" | head -1 | cut -d' ' -f1
}
woofi_quote() { # 0 when WOOFi refuses to quote
  local quote
  quote=$(cast call $WOOFI 'query(address,address,uint256)(uint256)' $USDC $WETH $AMOUNT 2>/dev/null) || quote=0
  cut -d' ' -f1 <<<"$quote"
}
# Swaps 1,000 USDC and checks that it went to the expected DEX at its quote.
swap_goes_to() { # label name pool expected-eth
  local before receipt pools
  before=$(cast balance "$VAULT")
  scripts/3-swap.sh 1000 80 >"$TMP/swap" 2>&1 || fail "$1: $(tail -3 "$TMP/swap")"
  receipt=$(ls -t "$CHAINWALL_CONFIG_DIR"/logs/*operations-direct* | head -1)
  pools=$(cast receipt "$(jq -r '.transactions[-1].receipt.transactionHash' "$receipt")" --json | jq -r '.logs[].address' | tr '[:upper:]' '[:lower:]')
  grep -qx "$(tr '[:upper:]' '[:lower:]' <<<"$3")" <<<"$pools" || fail "$1: the swap did not use $2"
  [ "$(echo "$(cast balance "$VAULT") - $before" | bc)" = "$4" ] || fail "$1: the vault did not receive the quote"
  echo "ok: $1: $2 paid $(cast from-wei "$4") ETH, $(cast to-dec "$(jq -r '.transactions[-1].receipt.gasUsed' "$receipt")") gas"
}
point_at_thin_pool() { # org
  chainwall contracts add-contract-version "$1" usdc-weth-500 \
    "($THIN,$(cast keccak "$(cast code $THIN)"),$(cast address-zero))" "$(cast format-bytes32-string v2)" $SIGNER >/dev/null
}
snapshot() { SNAPSHOT=$(cast rpc evm_snapshot | tr -d '"'); }
restore() { [ "$(cast rpc evm_revert "$SNAPSHOT")" = true ] || fail "could not restore the fork"; }

scripts/1-setup.sh
scripts/2-publish.sh
VAULT=$(cat "$VAULT_FILE")
fund_vault "$(cast parse-units 5000 6)"
U=$(v3_quote $UNISWAP) S=$(v3_quote $SUSHI) W=$(woofi_quote)
echo "Quotes for 1,000 USDC: Uniswap $U, SushiSwap $S, WOOFi $W"
[ "$W" != 0 ] || fail "WOOFi has no live quote at this block. Run the test again."

snapshot
BEST=$(printf '%s\n' "$U" "$S" "$W" | sort -n | tail -1)
case "$BEST" in
  "$U") swap_goes_to "market prices" Uniswap $UNISWAP "$U" ;;
  "$S") swap_goes_to "market prices" SushiSwap $SUSHI "$S" ;;
  *) swap_goes_to "market prices" WOOFi $WOOFI "$W" ;;
esac
restore

snapshot
point_at_thin_pool uniswap
point_at_thin_pool sushi
swap_goes_to "only WOOFi has liquidity" WOOFi $WOOFI "$W"
restore

# From here WOOFi's price is stale and it refuses to quote.
cast rpc anvil_removeBlockTimestampInterval >/dev/null
cast rpc evm_increaseTime 300 >/dev/null
cast rpc evm_mine >/dev/null
[ "$(woofi_quote)" = 0 ] || fail "WOOFi still quotes with a stale price"
snapshot
if [ "$(echo "$U >= $S" | bc)" = 1 ]; then
  swap_goes_to "WOOFi is stale" Uniswap $UNISWAP "$U"
else
  swap_goes_to "WOOFi is stale" SushiSwap $SUSHI "$S"
fi
restore
point_at_thin_pool uniswap
swap_goes_to "only SushiSwap has liquidity" SushiSwap $SUSHI "$S"
point_at_thin_pool sushi
if scripts/3-swap.sh 1000 80 >"$TMP/swap" 2>&1; then fail "swapped with no usable DEX"; fi
grep -q "ERR_01" "$TMP/swap" || fail "unexpected: $(tail -3 "$TMP/swap")"
echo "ok: no DEX has a fair price: refused"
echo "PASS"
