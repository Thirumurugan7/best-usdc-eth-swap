# shellcheck shell=bash
# Read-only checks on who can do what. Source after common.sh.
#
# Stage "before": whatever already exists must be safe to reuse. Missing items are fine.
# Stage "after":  everything must exist and match exactly.

PROBLEMS=0
problem() { echo "PROBLEM: $*" >&2; PROBLEMS=$((PROBLEMS + 1)); }
stop_on_problems() {
  [ "$PROBLEMS" -eq 0 ] || { echo "$PROBLEMS problem(s) found. $1" >&2; exit 1; }
}

lower() { tr '[:upper:]' '[:lower:]'; }
words() { { grep -oiwE "0x[0-9a-f]{$1}" || true; } | lower; } # 40 for addresses, 64 for hashes

# True if the call succeeds, false if the contract reverts. Anything else, such as an RPC error, stops the script.
exists() {
  local output
  if output=$(registry_read "$@" 2>&1); then return 0; fi
  case "$output" in *"execution reverted"*) return 1 ;; esac
  echo "Registry read failed: $output" >&2
  exit 1
}

OTHER_CAPABILITIES="cap.registry.contract.write cap.directory.manage cap.directory.user.write
cap.directory.group.write cap.directory.policy.write cap.registry.manage cap.registry.org.write
cap.registry.token.write cap.registry.interaction.write cap.registry.metadata.write cap.registry.auth.write
cap.registry.account.write cap.registry.policy_state.run cap.registry.index.maintain
cap.registry.capability.write cap.registry.timelock.write cap.registry.pause cap.registry.timelock.cancel
cap.registry.interaction.cancel cap.interact.operation.cancel cap.registry.admin.grant cap.registry.admin.revoke"

check_instance() {
  local value role
  value=$(registry_read 'paused()(bool)')
  [ "$value" = false ] || problem "the instance is paused"
  value=$(registry_read 'instanceHasAcceptedInitialTerms()(bool)')
  [ "$value" = true ] || problem "the instance terms are not accepted"
  role=$(registry_read 'ADMIN_ROLE()(bytes32)')
  value=$(registry_read 'hasRole(bytes32,address)(bool)' "$role" "$ADMIN_ADDRESS")
  [ "$value" = true ] || problem "ADMIN_ADDRESS does not hold ADMIN_ROLE"
}

# The group must hold exactly one member, and the policy must be one approval from exactly that group.
check_role() { # stage name group policy member
  local stage=$1 name=$2 group=$3 policy=$4 member found=false item value criteria
  member=$(lower <<<"$5")
  value=$(registry_read 'getGroupMembers(bytes32)(address[])' "$group")
  for item in $(words 40 <<<"$value"); do
    if [ "$item" = "$member" ]; then found=true; else problem "the $name group has another member: $item"; fi
  done
  [ "$stage" = before ] || [ "$found" = true ] || problem "$5 is not in the $name group"

  value=$(registry_read 'policyExists(bytes32)(bool)' "$policy")
  if [ "$value" = true ]; then
    criteria=$(registry_read 'getPolicyCriteria(bytes32)(bytes32[],uint256[])' "$policy")
    [ "$(words 64 <<<"$criteria")" = "$group" ] && [ "$(sed -n 2p <<<"$criteria")" = "[1]" ] \
      || problem "the $name policy is not one approval from the $name group: $(tr '\n' ' ' <<<"$criteria")"
    value=$(registry_read 'getPolicyProgram(bytes32)(bytes,uint32,bytes32,uint64)' "$policy")
    [ "$name" = agent ] || [ "$(sed -n 1p <<<"$value")" = 0x ] \
      || echo "Note: the $name policy has a policy program. Review: chainwall policies program inspect $policy"
  elif [ "$stage" = after ]; then
    problem "the $name policy does not exist"
  fi

  if [ "$stage" = after ]; then
    value=$(registry_read 'getCapabilityGroups(bytes32)(bytes32[])' "$EXECUTE")
    words 64 <<<"$value" | grep -qx "$group" || problem "the $name group lacks the execute capability"
  fi
}

# The agent may execute interactions under its own policy and nothing else.
check_agent() {
  local agent value name id role start keys policy group
  agent=$(lower <<<"$AGENT_ADDRESS")
  [ "$agent" != "$(lower <<<"$ADMIN_ADDRESS")" ] || problem "ADMIN_ADDRESS and AGENT_ADDRESS are the same"

  for name in owner pendingOwner; do
    value=$(registry_read "$name()(address)")
    [ "$(lower <<<"$value")" != "$agent" ] || problem "the agent is the instance $name"
  done
  for name in ADMIN_ROLE UPGRADER_ROLE DEFAULT_ADMIN_ROLE; do
    role=$(registry_read "$name()(bytes32)")
    value=$(registry_read 'hasRole(bytes32,address)(bool)' "$role" "$AGENT_ADDRESS")
    [ "$value" = false ] || problem "the agent holds $name"
  done
  for name in $OTHER_CAPABILITIES; do
    id=$(cast keccak "$name")
    value=$(registry_read 'hasCapability(bytes32,address)(bool)' "$id" "$AGENT_ADDRESS")
    [ "$value" = false ] || problem "the agent holds $name"
    value=$(registry_read 'getCapabilityGroups(bytes32)(bytes32[])' "$id")
    ! words 64 <<<"$value" | grep -qx "$GROUP" || problem "the agent group holds $name"
  done

  # A policy is not tied to a vault, so any other policy the agent can satisfy widens its reach.
  start=0
  while :; do
    value=$(registry_read 'getPolicyKeysPage(uint256,uint256)(bytes32[])' "$start" 100)
    keys=$(words 64 <<<"$value")
    [ -n "$keys" ] || break
    for policy in $keys; do
      [ "$policy" != "$POLICY" ] || continue
      value=$(registry_read 'getPolicyCriteria(bytes32)(bytes32[],uint256[])' "$policy")
      for group in $(words 64 <<<"$value"); do
        if [ "$group" = "$GROUP" ]; then
          problem "the agent group also counts toward policy $policy"
        else
          value=$(registry_read 'isGroupMemberByHash(bytes32,address)(bool)' "$group" "$AGENT_ADDRESS")
          [ "$value" = false ] || problem "the agent counts toward policy $policy through group $group"
        fi
      done
    done
    start=$((start + 100))
  done
}

check_catalog() { # stage
  local stage=$1 org id address value agent
  agent=$(lower <<<"$AGENT_ADDRESS")
  while read -r org id address; do
    # getOrg returns empty data for a missing org; isOrgSuspended reverts.
    if exists 'isOrgSuspended(string)(bool)' "$org"; then
      value=$(registry_read 'getOrg(string)(string,bool,address)' "$org")
      [ "$(words 40 <<<"$value")" != "$agent" ] || problem "the agent owns the $org catalog org"
      value=$(registry_read 'getOrgMembers(string,uint256,uint256)(address[])' "$org" 0 1000)
      ! words 40 <<<"$value" | grep -qx "$agent" || problem "the agent is a member of the $org catalog org"
      value=$(registry_read 'isOrgSuspended(string)(bool)' "$org")
      [ "$value" = false ] || problem "the $org catalog org is suspended"
    elif [ "$stage" = after ]; then
      problem "the $org catalog org does not exist"
    fi
    value=$(registry_read 'contractExists(string,string)(bool)' "$org" "$id")
    if [ "$value" = true ]; then
      value=$(registry_read 'getAddress(string,string)(address)' "$org" "$id")
      [ "$(lower <<<"$value")" = "$(lower <<<"$address")" ] \
        || problem "$org/$id points to $value, expected $address"
      value=$(registry_read 'getContractFlags(string,string)(uint256)' "$org" "$id")
      [ "$value" = 0 ] || problem "$org/$id is inactive"
    elif [ "$stage" = after ]; then
      problem "$org/$id is not in the catalog"
    fi
  done <<<"$CATALOG"
  # Price reads stop while the Arbitrum sequencer is down, and for an hour after it returns.
  value=$(registry_read 'getOracleEnvironment()(bool,bool,address,uint64)')
  if [ "$(sed -n 1p <<<"$value")" = true ] || [ "$stage" = after ]; then
    [ "$(sed -n 2p <<<"$value")" = true ] && [ "$(words 40 <<<"$value")" = "$(lower <<<"$SEQUENCER_FEED")" ] \
      || problem "the instance does not use the Arbitrum sequencer uptime feed"
  fi
  check_feed "$stage" usdc circle usdc "$USDC_USD_FEED"
  check_feed "$stage" weth weth weth "$ETH_USD_FEED"
}

# A token without a price feed is fine before setup, which adds it. A different feed never is.
check_feed() { # stage name org id feed
  local value feed
  value=$(registry_read 'getToken(string,string)((string,string,string,uint8,address,uint8))' "$3" "$4")
  feed=$(words 40 <<<"$value")
  if [ "$feed" = "$(lower <<<"$5")" ]; then
    value=$(registry_read 'getFeedMaxAge(address)(uint64)' "$5")
    [ "$1" = before ] || [ "$value" != 0 ] || problem "the $2 price feed has no maximum age, so price reads fail"
    return 0
  fi
  if [ "$1" = after ] || [ "$feed" != "$(cast address-zero)" ]; then
    problem "$2 uses price feed $feed, expected $5"
  fi
}

check_permissions() { # stage
  check_instance
  check_role "$1" agent "$GROUP" "$POLICY" "$AGENT_ADDRESS"
  check_role "$1" admin "$ADMIN_GROUP" "$ADMIN_POLICY" "$ADMIN_ADDRESS"
  check_agent
  check_catalog "$1"
}

# True if the published interaction is exactly this repo's script, active, pinned and without links.
is_published() { # id source abi-flags...
  local id=$1 file expected bundle
  file=$(render "$2")
  shift 2
  exists 'getInteractionBundle(bytes32)((bytes32,bytes,uint256,(bytes32,bytes)[]))' "$id" || return 1
  bundle=$(registry_read 'getInteractionBundle(bytes32)((bytes32,bytes,uint256,(bytes32,bytes)[]))' "$id") || exit 1
  expected=$(chainwall compile "$file" --json "$@" | jq -er .bytecode) || exit 1
  [ "$bundle" = "($id, $expected, 0, [])" ]
}

# The guard is the policy program that limits the agent.
is_guard_published() {
  local file expected value
  file=$(render "$GUARD_SOURCE")
  value=$(registry_read 'getPolicyProgram(bytes32)(bytes,uint32,bytes32,uint64)' "$POLICY") || exit 1
  expected=$(chainwall policies program compile "$file" --json | jq -er .bytecode) || exit 1
  [ "$(sed -n 1p <<<"$value")" = "$expected" ] && [[ "$(sed -n 2p <<<"$value")" =~ ^100000( |$) ]]
}

check_published() {
  is_guard_published || problem "the agent policy does not enforce $GUARD_SOURCE with DAILY_USDC=$DAILY_USDC and MAX_LOSS_BPS=$MAX_LOSS_BPS"
  is_published "$INTERACTION" "$SWAP_SOURCE" "${SWAP_ABIS[@]}" \
    || problem "the published swap does not match $SWAP_SOURCE"
  is_published "$WITHDRAWAL" "$WITHDRAW_SOURCE" "${WITHDRAW_ABIS[@]}" \
    || problem "the published withdrawal does not match $WITHDRAW_SOURCE"
}

note_other_interactions() {
  local value count
  value=$(registry_read 'getInteractionKeysPage(uint256,uint256)(bytes32[])' 0 1000)
  count=$(words 64 <<<"$value" | grep -cvx -e "$INTERACTION" -e "$WITHDRAWAL" || true)
  [ "$count" -eq 0 ] || echo "Note: $count other interaction(s) on this instance. Each must check \$subjectVault and \$subjectPolicy, or it can run against this vault."
}
