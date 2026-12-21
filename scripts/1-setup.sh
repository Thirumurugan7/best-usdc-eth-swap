#!/usr/bin/env bash
# Admin: agent permissions, catalog entries and the vault. Safe to rerun.
. "$(dirname "$0")/common.sh"
. scripts/verify.sh

echo "Checking what already exists"
check_permissions before
stop_on_problems "Nothing was changed. Fix them, or set a new LABEL if another setup owns these groups or policies."

for user in "$ADMIN_ADDRESS" "$AGENT_ADDRESS"; do
  known=$(registry_read 'isUser(address)(bool)' "$user")
  [ "$known" = true ] || admin users add "$user"
done

add_role() { # group policy member
  local group=$1 policy=$2 member=$3 value
  exists 'getGroupInfo(bytes32)(uint256)' "$group" || admin groups add "$group"
  value=$(registry_read 'isGroupMemberByHash(bytes32,address)(bool)' "$group" "$member")
  [ "$value" = true ] || admin groups add-member "$group" "$member"
  value=$(registry_read 'policyExists(bytes32)(bool)' "$policy")
  [ "$value" = true ] || admin policies create-policy "$policy" "[$group]" '[1]'
  value=$(registry_read 'getCapabilityGroups(bytes32)(bytes32[])' "$EXECUTE")
  words 64 <<<"$value" | grep -qx "$group" || admin capabilities grant-capability-group "$EXECUTE" "$group"
}
add_role "$GROUP" "$POLICY" "$AGENT_ADDRESS"
add_role "$ADMIN_GROUP" "$ADMIN_POLICY" "$ADMIN_ADDRESS"

while read -r org id address <&3; do
  exists 'isOrgSuspended(string)(bool)' "$org" \
    || admin orgs upsert-org "$org" "$ADMIN_ADDRESS" false "[]"
  known=$(registry_read 'contractExists(string,string)(bool)' "$org" "$id")
  [ "$known" = false ] || continue
  admin contracts add-contract-version "$org" "$id" \
    "($address,$(cast keccak "$(cast code "$address")"),$(cast address-zero))" \
    "$(cast format-bytes32-string v1)"
done 3<<<"$CATALOG"

value=$(registry_read 'getOracleEnvironment()(bool,bool,address,uint64)')
[ "$(sed -n 1p <<<"$value")" = true ] || admin tokens set-oracle-environment true "$SEQUENCER_FEED" 3600

add_feed() { # org id feed
  local value age
  age=$(registry_read 'getFeedMaxAge(address)(uint64)' "$3")
  value=$(registry_read 'getToken(string,string)((string,string,string,uint8,address,uint8))' "$1" "$2")
  { [ "$(words 40 <<<"$value")" = "$(lower <<<"$3")" ] && [ "$age" != 0 ]; } \
    || admin tokens configure "$1/$2" --price-feed "$3" --feed-max-age 90000
}
add_feed circle usdc "$USDC_USD_FEED"
add_feed weth weth "$ETH_USD_FEED"

VAULT=$(chainwall accounts create --salt "$VAULT_SALT" --dry-run --json | jq -er .address)
[ "$(cast code "$VAULT")" != 0x ] || admin accounts create --salt "$VAULT_SALT"
echo "$VAULT" > "$VAULT_FILE"
load_vault

echo "Checking the result"
check_permissions after
stop_on_problems "If the instance has timelocks, run: chainwall timelock pending"
echo "Vault: $VAULT"
