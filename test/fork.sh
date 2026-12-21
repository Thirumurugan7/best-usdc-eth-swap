#!/usr/bin/env bash
# Runs the scripts on a local fork of Arbitrum One. Spends nothing.
# Usage: FORK_RPC_URL=https://... test/fork.sh [AMOUNT_USDC]
set -euo pipefail
cd "$(dirname "$0")/.."
AMOUNT=${1:-1000}
DAILY_USDC=$((AMOUNT > 5000 ? AMOUNT : 5000))
. test/fork-env.sh

usdc_of() { cast call $USDC 'balanceOf(address)(uint256)' "$1" --json | jq -r '.[0]'; }
equal() { [ "$2" = "$3" ] || { echo "FAIL: $1: got $2, expected $3" >&2; exit 1; }; echo "ok: $1"; }

REGISTRY=$(chainwall config show | sed -n 's/^"instance" = "\(0x[0-9a-fA-F]*\)"$/\1/p' | head -1)
AGENT_GROUP=$(chainwall id usdc-eth-swap-agents) ADMIN_GROUP=$(chainwall id usdc-eth-swap-admins)
OUTSIDER=0x00000000000000000000000000000000C0FFEe33
gas_used() { jq -s '[.[].transactions[]?.receipt.gasUsed // "0x0"] | join(" ")' -r "$CHAINWALL_CONFIG_DIR"/logs/*.json \
  | tr ' ' '\n' | while read -r g; do cast to-dec "$g"; done | paste -sd+ - | bc; }
registry_send() { cast send --keystore "$TMP/admin" --password-file "$TMP/password" "$REGISTRY" "$@" >/dev/null; }
admin_nonce() { cast nonce "$ADMIN"; }
# Applies one bad change, expects a script to refuse with a matching message, then undoes it.
refuses() { # label expected-text script signature args...
  local label=$1 expected=$2 script=$3 snapshot output nonce
  shift 3
  snapshot=$(cast rpc evm_snapshot | tr -d '"')
  registry_send "$@"
  nonce=$(admin_nonce)
  if output=$("$script" 2>&1); then echo "FAIL: $label: $script accepted it" >&2; exit 1; fi
  case "$output" in *"$expected"*"problem(s) found"*) ;; *) echo "FAIL: $label: $output" >&2; exit 1 ;; esac
  equal "$label, no transaction sent" "$(admin_nonce)" "$nonce"
  [ "$(cast rpc evm_revert "$snapshot")" = true ] || { echo "FAIL: could not undo: $label" >&2; exit 1; }
}
echo "deploy gas: $(gas_used)"

# A group left over from something else, with a stranger in it.
registry_send 'addUser(address)' $OUTSIDER
registry_send 'createGroup(bytes32)' "$AGENT_GROUP"
refuses "setup refuses a reused group with a stranger" "agent group has another member" scripts/1-setup.sh \
  'addGroupMember(bytes32,address)' "$AGENT_GROUP" $OUTSIDER
refuses "setup refuses a reused policy with other criteria" "admin policy is not one approval" scripts/1-setup.sh \
  'createPolicy(bytes32,bytes32[],uint256[])' "$(chainwall id usdc-eth-swap-admin-policy)" "[$AGENT_GROUP]" '[1]'

scripts/1-setup.sh
scripts/2-publish.sh
echo "deploy, setup and publish gas: $(gas_used)"
scripts/check.sh
CHECK=scripts/check.sh
refuses "limits removed"                   "agent policy does not enforce"     $CHECK 'clearPolicyProgram(bytes32)' "$(chainwall id usdc-eth-swap-agent-policy)"
refuses "stranger in the agent group"      "agent group has another member"     $CHECK 'addGroupMember(bytes32,address)' "$AGENT_GROUP" $OUTSIDER
refuses "agent in the admin group"         "admin group has another member"     $CHECK 'addGroupMember(bytes32,address)' "$ADMIN_GROUP" "$AGENT"
refuses "admin policy open to the agent"   "admin policy is not one approval"   $CHECK 'setPolicy(bytes32,bytes32[],uint256[])' "$(chainwall id usdc-eth-swap-admin-policy)" "[$AGENT_GROUP]" '[1]'
refuses "agent group in another policy"    "also counts toward policy"          $CHECK 'createPolicy(bytes32,bytes32[],uint256[])' "$(chainwall id other)" "[$AGENT_GROUP]" '[1]'
refuses "agent group can write policies"   "holds cap.directory.policy.write"   $CHECK 'grantCapabilityGroup(bytes32,bytes32)' "$(cast keccak cap.directory.policy.write)" "$AGENT_GROUP"
refuses "agent joins a catalog org"        "member of the uniswap catalog org" $CHECK 'addOrgMember(string,address)' uniswap "$AGENT"
refuses "catalog entry moved"              "uniswap/usdc-weth-500 points to"    $CHECK 'addContractVersion(string,string,(address,bytes32,address),bytes32)' uniswap usdc-weth-500 "($USDC,$(cast keccak "$(cast code $USDC)"),$(cast address-zero))" "$(cast format-bytes32-string v2)"
refuses "agent removed from its group"     "is not in the agent group"          $CHECK 'removeGroupMember(bytes32,address)' "$AGENT_GROUP" "$AGENT"
VAULT=$(cat "$VAULT_FILE")
UNITS=$(cast parse-units "$AMOUNT" 6)
EXTRA=$(cast parse-units "$DAILY_USDC" 6)
fund_vault "$(echo "$UNITS + $EXTRA" | bc)"
start_clock

# Calls Interact directly, so each rejection shows the contract's own revert data.
INTERACT=$(chainwall config show | sed -n 's/^"interact" = "\(0x[0-9a-fA-F]*\)"$/\1/p' | head -1)
SWAP_POLICY=$(chainwall id usdc-eth-swap-agent-policy) ADMIN_POLICY=$(chainwall id usdc-eth-swap-admin-policy)
SWAP=$(chainwall id usdc-eth-swap-swap) WITHDRAW=$(chainwall id usdc-eth-swap-withdraw)
attempt() { # actor policy interaction args native
  cast call "$INTERACT" --from "$1" \
    'directExecuteFromAccount(address,bytes32,bytes32,uint256[],uint256,uint256,uint256,address,bytes)(uint256)' \
    "$VAULT" "$2" "$3" "$4" 100000 "$5" $((NOW + 600)) "$1" 0x 2>&1 || true
}
rejects() { # label expected-data attempt-args...
  local label=$1 expected=$2 result
  shift 2
  result=$(attempt "$@")
  case "$result" in
    *"$expected"*) echo "ok: $label" ;;
    *) echo "FAIL: $label: $result" >&2; exit 1 ;;
  esac
}
NOW=$(cast block latest -f timestamp)
LATER=$((NOW + 600)) TO=$(cast to-dec $RECIPIENT)
REQUIRE=80cf34d44552525f3031 # FailWord("ERR_01"), a failed $require
CANNOT=$(cast sig 'PolicyCallerCannotSatisfy()' | cut -c3-)
OVER=80cf34d44552525f3034 # FailWord("ERR_04"), a call inside the script failed: here the daily meter
fair() { # usdc-units, bps below Chainlink
  local price
  price=$(cast call 0x639Fe6ab55C921f74e7fac1ee960C0B6293ba612 'latestRoundData()(uint80,int256,uint256,uint256,uint80)' --json | jq -r '.[1]')
  echo "$1 * 10^20 * (10000 - $2) / ($price * 10000)" | BC_LINE_LENGTH=0 bc
}
accepts() { # label attempt-args...
  local label=$1 result
  shift
  result=$(attempt "$@")
  case "$result" in
    0x* | [0-9]*) echo "ok: $label" ;;
    *) echo "FAIL: $label: $result" >&2; exit 1 ;;
  esac
}
MIN=$(fair "$UNITS" 60) BIG=$(echo "$EXTRA + 1" | bc)
accepts "valid swap" "$AGENT" "$SWAP_POLICY" "$SWAP" "[$UNITS,$MIN,$LATER]" 0
rejects "minimum 2% below Chainlink"        $REQUIRE "$AGENT" "$SWAP_POLICY" "$SWAP" "[$UNITS,$(fair "$UNITS" 200),$LATER]" 0
rejects "minimum above the best quote"      $REQUIRE "$AGENT" "$SWAP_POLICY" "$SWAP" "[$UNITS,$(cast parse-units 1000000 18),$LATER]" 0
rejects "expired quote"                     $REQUIRE "$AGENT" "$SWAP_POLICY" "$SWAP" "[$UNITS,$MIN,$((NOW - 1))]" 0
rejects "zero minimum"                      $REQUIRE "$AGENT" "$SWAP_POLICY" "$SWAP" "[$UNITS,0,$LATER]" 0
rejects "swap that also sends native value" $REQUIRE "$AGENT" "$SWAP_POLICY" "$SWAP" "[$UNITS,$MIN,$LATER]" 1
accepts "exactly the daily limit" "$AGENT" "$SWAP_POLICY" "$SWAP" "[$EXTRA,$(fair "$EXTRA" 60),$LATER]" 0
rejects "0.000001 USDC over the daily limit" "$OVER" "$AGENT" "$SWAP_POLICY" "$SWAP" "[$BIG,$(fair "$BIG" 60),$LATER]" 0
rejects "agent withdrawing, swap policy"    $REQUIRE "$AGENT" "$SWAP_POLICY" "$WITHDRAW" "[$TO,$UNITS]" 0
rejects "agent withdrawing, admin policy"   "$CANNOT" "$AGENT" "$ADMIN_POLICY" "$WITHDRAW" "[$TO,$UNITS]" 0

scripts/3-swap.sh "$AMOUNT"
equal "swap spent exactly the requested USDC" "$(usdc_of "$VAULT")" "$EXTRA"
NOW=$(cast block latest -f timestamp) LATER=$((NOW + 600))
rejects "full limit again on the same day"  "$OVER" "$AGENT" "$SWAP_POLICY" "$SWAP" "[$EXTRA,$(fair "$EXTRA" 60),$LATER]" 0

echo "swap gas: $(cast to-dec "$(jq -r '.transactions[-1].receipt.gasUsed' "$(ls -t "$CHAINWALL_CONFIG_DIR"/logs/*operations-direct* | head -1)")")"
RECEIVED=$(cast balance "$VAULT")
scripts/4-withdraw.sh $RECIPIENT eth all
equal "admin withdrew all ETH" "$(cast balance $RECIPIENT)" "$RECEIVED"
equal "vault ETH is empty" "$(cast balance "$VAULT")" 0
scripts/4-withdraw.sh $RECIPIENT usdc "$DAILY_USDC"
equal "admin withdrew the USDC" "$(usdc_of $RECIPIENT)" "$EXTRA"
equal "vault USDC is empty" "$(usdc_of "$VAULT")" 0

NONCE=$(admin_nonce)
scripts/1-setup.sh
scripts/2-publish.sh
equal "rerunning setup and publish sends nothing" "$(admin_nonce)" "$NONCE"

# Emergency stop from MAINNET.md.
chainwall groups remove-member "$AGENT_GROUP" "$AGENT" $SIGNER
result=$(attempt "$AGENT" "$SWAP_POLICY" "$SWAP" "[$UNITS,$MIN,$LATER]" 0)
case "$result" in *"$(cast sig 'ExecutorNotAuthorized()' | cut -c3-)"*) echo "ok: removed agent cannot execute" ;;
  *) echo "FAIL: removed agent: $result" >&2; exit 1 ;; esac

# Two days on, the fork's Chainlink answers are stale and the meter has reset.
chainwall groups add-member "$AGENT_GROUP" "$AGENT" $SIGNER
fund_vault "$UNITS"
cast rpc evm_increaseTime 172800 >/dev/null
cast rpc evm_mine >/dev/null
NOW=$(cast block latest -f timestamp) LATER=$((NOW + 600))
result=$(attempt "$AGENT" "$SWAP_POLICY" "$SWAP" "[$UNITS,$MIN,$LATER]" 0)
case "$result" in Error*) echo "ok: stale Chainlink price stops swaps: $(head -1 <<<"$result" | cut -c1-120)" ;;
  *) echo "FAIL: stale price accepted: $result" >&2; exit 1 ;; esac
echo "PASS"
