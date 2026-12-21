# shellcheck shell=bash
# Sends a transaction with the agent's key even when the chain is going to refuse it, so the
# refusal is a real reverted transaction. Source after scripts/common.sh. Local forks only.
cast rpc anvil_nodeInfo >/dev/null 2>&1 || { echo "This runs on a local fork only." >&2; exit 1; }

send_anyway() { # contract signature args...
  local output status reason
  if output=$(cast call --from "$AGENT_ADDRESS" "$@" 2>&1); then reason=accepted; else reason=$(explain "$output"); fi
  output=$(cast send --json --gas-limit 25000000 $AGENT_SIGNER "$@" 2>/dev/null || true)
  status=$(jq -r '.status // .data.status // empty' <<<"$output" 2>/dev/null || true)
  case "$status" in
    0x1) echo "ACCEPTED in $(jq -r '.transactionHash // .data.transactionHash' <<<"$output")"; return 0 ;;
    0x0) echo "REVERTED in $(jq -r '.transactionHash // .data.transactionHash' <<<"$output")"; echo "  $reason"; return 1 ;;
    *) echo "No receipt: $output" >&2; exit 1 ;;
  esac
}
execute_anyway() { # policy interaction args native
  local deadline
  cast rpc evm_mine >/dev/null
  deadline=$(($(cast block latest -f timestamp) + 300))
  send_anyway "$INTERACT" "$EXECUTE_SIGNATURE" \
    "$VAULT" "$1" "$2" "$3" 100000 "$4" "$deadline" "$AGENT_ADDRESS" 0x
}
