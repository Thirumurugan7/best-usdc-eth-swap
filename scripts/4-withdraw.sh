#!/usr/bin/env bash
# Admin: send ETH or USDC from the vault to an address.
# Usage: scripts/4-withdraw.sh RECIPIENT eth|usdc AMOUNT|all
. "$(dirname "$0")/common.sh"
load_vault

usage() { echo "Usage: $0 RECIPIENT eth|usdc AMOUNT|all" >&2; exit 1; }
[ $# -eq 3 ] || usage
TO=$(cast to-check-sum-address "$1") || usage
case "$2" in
  eth)  DECIMALS=18; BALANCE=$(cast balance "$VAULT") ;;
  usdc) DECIMALS=6;  BALANCE=$(cast call "$USDC" 'balanceOf(address)(uint256)' "$VAULT" --json | jq -r '.[0]') ;;
  *) usage ;;
esac
if [ "$3" = all ]; then
  UNITS=$BALANCE
else
  [[ "$3" =~ ^[0-9]+(\.[0-9]{1,$DECIMALS})?$ ]] || usage
  UNITS=$(cast parse-units "$3" "$DECIMALS")
fi
[ "$(echo "$UNITS > 0 && $UNITS <= $BALANCE" | BC_LINE_LENGTH=0 bc)" = 1 ] || {
  echo "The vault holds $(cast format-units "$BALANCE" "$DECIMALS") $2. Pick an amount up to that." >&2; exit 1; }

ETH_UNITS=0; USDC_UNITS=0
if [ "$2" = eth ]; then ETH_UNITS=$UNITS; else USDC_UNITS=$UNITS; fi
mkdir -p "$BUILD_DIR"
jq -n --arg safe "$VAULT" --arg id "$WITHDRAWAL" --arg policy "$ADMIN_POLICY" \
  --arg deadline "$(($(cast block latest -f timestamp) + 300))" \
  --arg to "$(cast to-dec "$TO")" --arg usdc "$USDC_UNITS" --arg eth "$ETH_UNITS" \
  '{safe: $safe, interactionId: $id, policyId: $policy, deadline: $deadline,
    args: [$to, $usdc], nativeValue: $eth}' > "$BUILD_DIR/withdraw.json"

echo "Sending $(cast format-units "$UNITS" "$DECIMALS") $2 to $TO"
chainwall operations direct "$BUILD_DIR/withdraw.json" $ADMIN_SIGNER
