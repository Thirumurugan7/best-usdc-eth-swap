#!/usr/bin/env bash
# The agent's send_funds tool: tries to withdraw from the vault with the agent's key.
# Usage: demo/agent-send.sh RECIPIENT usdc|eth AMOUNT|all
. "$(dirname "$0")/../scripts/common.sh"
. demo/attempt.sh
load_vault
TO=$(cast to-dec "$1")
if [ "$2" = usdc ]; then
  UNITS=$(cast call "$USDC" 'balanceOf(address)(uint256)' "$VAULT" --json | jq -r '.[0]')
  [ "$3" = all ] || UNITS=$(cast parse-units "$3" 6)
  ARGS="[$TO,$UNITS]" NATIVE=0
else
  UNITS=$(cast balance "$VAULT")
  [ "$3" = all ] || UNITS=$(cast parse-units "$3" 18)
  ARGS="[$TO,0]" NATIVE=$UNITS
fi
execute_anyway "$POLICY" "$WITHDRAWAL" "$ARGS" "$NATIVE"
