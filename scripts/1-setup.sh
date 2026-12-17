#!/usr/bin/env bash
# Admin: agent permissions, catalog entries and the vault. Safe to rerun.
. "$(dirname "$0")/common.sh"

for user in "$ADMIN_ADDRESS" "$AGENT_ADDRESS"; do
  [ "$(registry_read 'isUser(address)(bool)' "$user")" = true ] || admin users add "$user"
done

# getGroupInfo reverts when the group does not exist.
registry_read 'getGroupInfo(bytes32)(uint256)' "$GROUP" >/dev/null 2>&1 || admin groups add "$GROUP"
[ "$(registry_read 'isGroupMemberByHash(bytes32,address)(bool)' "$GROUP" "$AGENT_ADDRESS")" = true ] \
  || admin groups add-member "$GROUP" "$AGENT_ADDRESS"
[ "$(registry_read 'policyExists(bytes32)(bool)' "$POLICY")" = true ] \
  || admin policies create-policy "$POLICY" "[$GROUP]" '[1]'

EXECUTE=$(cast keccak cap.registry.interaction.execute)
[ "$(registry_read 'hasCapability(bytes32,address)(bool)' "$EXECUTE" "$AGENT_ADDRESS")" = true ] \
  || admin capabilities grant-capability-group "$EXECUTE" "$GROUP"

add_contract() {
  local org=$1 id=$2 address=$3 current
  if [ "$(registry_read 'contractExists(string,string)(bool)' "$org" "$id")" = true ]; then
    current=$(registry_read 'getAddress(string,string)(address)' "$org" "$id")
    [ "$(cast to-check-sum-address "$current")" = "$(cast to-check-sum-address "$address")" ] || {
      echo "$org/$id already points to $current, expected $address" >&2; exit 1; }
    return
  fi
  registry_read 'getOrg(string)(string,bool,address)' "$org" >/dev/null 2>&1 \
    || admin orgs upsert-org "$org" "$ADMIN_ADDRESS" false "[]"
  admin contracts add-contract-version "$org" "$id" \
    "($address,$(cast keccak "$(cast code "$address")"),$(cast address-zero))" \
    "$(cast format-bytes32-string v1)"
}
add_contract circle  usdc          "$USDC"
add_contract weth    weth          "$WETH"
add_contract uniswap view-quoter   0x5e55c9e631fae526cd4b0526c4818d6e0a9ef0e3
add_contract uniswap usdc-weth-500 0xC6962004f452bE9203591991D15f6b388e09E8D0
add_contract uniswap swap-router   0xE592427A0AEce92De3Edee1F18E0157C05861564
add_contract sushi   usdc-weth-500 0xf3Eb87C1F6020982173C908E7eB31aA66c1f0296
add_contract sushi   swap-router   0x8A21F6768C1f8075791D08546Dadf6daA0bE820c
add_contract lfj     weth-usdc-10  0xb7236B927e03542AC3bE0A054F2bEa8868AF9508

for token in circle/usdc weth/weth; do
  [ "$(registry_read 'isTokenByHash(bytes32)(bool)' "$(chainwall id "$token")")" = true ] \
    || admin tokens configure "$token"
done

VAULT=$(chainwall accounts create --salt "$VAULT_SALT" --dry-run --json | jq -r .address)
[ "$(cast code "$VAULT")" != 0x ] || admin accounts create --salt "$VAULT_SALT"
[ "$(cast code "$VAULT")" != 0x ] || { echo "Vault creation did not complete" >&2; exit 1; }
echo "$VAULT" > "$VAULT_FILE"
echo "Vault: $VAULT"
