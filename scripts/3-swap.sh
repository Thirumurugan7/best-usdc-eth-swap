#!/usr/bin/env bash
# Agent: swap USDC in the vault to ETH on the best of the three DEXes.
# Usage: scripts/3-swap.sh AMOUNT_USDC [SLIPPAGE_BPS]
. "$(dirname "$0")/common.sh"
load_vault

AMOUNT=${1:-}
SLIPPAGE_BPS=${2:-50}
[[ "$AMOUNT" =~ ^[0-9]+(\.[0-9]{1,6})?$ ]] || { echo "Usage: $0 AMOUNT_USDC [SLIPPAGE_BPS]" >&2; exit 1; }
[[ "$SLIPPAGE_BPS" =~ ^[0-9]{1,4}$ ]] && [ "$((10#$SLIPPAGE_BPS))" -lt 10000 ] \
  || { echo "SLIPPAGE_BPS must be a whole number from 0 to 9999" >&2; exit 1; }

NOW=$(cast block latest -f timestamp)
AMOUNT_IN=$(cast parse-units "$AMOUNT" 6)
BALANCE=$(cast call "$USDC" 'balanceOf(address)(uint256)' "$VAULT" --json | jq -r '.[0]')
[ "$(echo "$AMOUNT_IN > 0 && $AMOUNT_IN <= $BALANCE" | bc)" = 1 ] || {
  echo "The vault holds $(cast format-units "$BALANCE" 6) USDC. Pick an amount up to that." >&2; exit 1; }

MIN_OUT=$(minimum_eth "$AMOUNT_IN" "$((10#$SLIPPAGE_BPS))")
REASON=$(refusal "$POLICY" "$INTERACTION" "[$AMOUNT_IN,$MIN_OUT,$((NOW + 300))]" "$((NOW + 300))")
[ -z "$REASON" ] || { echo "Refused on chain. $REASON" >&2; exit 1; }

mkdir -p "$BUILD_DIR"
jq -n --arg safe "$VAULT" --arg id "$INTERACTION" --arg policy "$POLICY" \
  --arg expiry "$((NOW + 300))" --arg amount "$AMOUNT_IN" --arg min "$MIN_OUT" \
  '{safe: $safe, interactionId: $id, policyId: $policy, deadline: $expiry,
    args: [$amount, $min, $expiry], nativeValue: "0"}' > "$BUILD_DIR/swap.json"

BEFORE=$(cast balance "$VAULT")
echo "Swapping $AMOUNT USDC for at least $(cast from-wei "$MIN_OUT") ETH"
chainwall operations direct "$BUILD_DIR/swap.json" $AGENT_SIGNER
AFTER=$(cast balance "$VAULT")
echo "Vault received $(cast from-wei "$(echo "$AFTER - $BEFORE" | BC_LINE_LENGTH=0 bc)") ETH"
