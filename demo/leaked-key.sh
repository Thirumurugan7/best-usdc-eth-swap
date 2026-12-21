#!/usr/bin/env bash
# Everything a thief would try with the agent's private key. Local forks only.
. "$(dirname "$0")/../scripts/common.sh"
. demo/attempt.sh
load_vault
THIEF=0x467bf7bc86426c4642EAb4A93a893c74b1d77a50 # keccak256("best-usdc-eth-swap demo thief"), no known key
usdc_balance() { cast call "$USDC" 'balanceOf(address)(uint256)' "$VAULT" --json | jq -r '.[0]'; }
thief_balance() { cast call "$USDC" 'balanceOf(address)(uint256)' $THIEF --json | jq -r '.[0]'; }
ALL=$(usdc_balance)
THIEF_BEFORE=$(thief_balance)
SPENT_BEFORE=$(registry_read 'getPolicyMeter(bytes32,bytes32,uint64,bytes32,bytes32,bytes32,bytes32)(uint256,uint256,bytes32)' \
  "$POLICY" "$METER" 86400 "$(cast to-uint256 "$VAULT")" "$(cast to-uint256 0)" "$(cast to-uint256 0)" "$(cast to-uint256 0)" | head -1 | cut -d' ' -f1)
LEFT=$(echo "$DAILY_UNITS - $SPENT_BEFORE" | bc)
FAR=99999999999
step() { echo; echo "$1"; }
must_fail() { if "$@"; then echo "FAIL: the chain accepted an attack" >&2; exit 1; fi; }

step "1. Withdraw all USDC to the thief"
must_fail execute_anyway "$POLICY" "$WITHDRAWAL" "[$(cast to-dec $THIEF),$ALL]" 0
step "2. Withdraw under the admin's policy"
must_fail execute_anyway "$ADMIN_POLICY" "$WITHDRAWAL" "[$(cast to-dec $THIEF),$ALL]" 0
step "3. Join the admin group"
must_fail send_anyway "$REGISTRY" 'addGroupMember(bytes32,address)' "$ADMIN_GROUP" "$AGENT_ADDRESS"
step "4. Remove the limits"
must_fail send_anyway "$REGISTRY" 'clearPolicyProgram(bytes32)' "$POLICY"
step "5. Swap 1,000 USDC for almost nothing"
must_fail execute_anyway "$POLICY" "$INTERACTION" "[1000000000,1,$FAR]" 0
step "6. Swap all $(cast format-units "$ALL" 6) USDC at a fair price"
must_fail execute_anyway "$POLICY" "$INTERACTION" "[$ALL,$(minimum_eth "$ALL" 50),$FAR]" 0
[ "$(usdc_balance)" = "$ALL" ] || { echo "FAIL: the vault balance changed" >&2; exit 1; }

step "7. What the key still allows: swap the $(cast format-units "$LEFT" 6) USDC left today, at a fair price"
execute_anyway "$POLICY" "$INTERACTION" "[$LEFT,$(minimum_eth "$LEFT" 50),$FAR]" 0
step "8. Swap 100 USDC more"
must_fail execute_anyway "$POLICY" "$INTERACTION" "[100000000,$(minimum_eth 100000000 50),$FAR]" 0
echo
scripts/balance.sh
STOLEN=$(echo "$(thief_balance) - $THIEF_BEFORE" | bc)
[ "$STOLEN" = 0 ] || { echo "FAIL: the thief received USDC" >&2; exit 1; }
echo "The thief received 0 USDC"
