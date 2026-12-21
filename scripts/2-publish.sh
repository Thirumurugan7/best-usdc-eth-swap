#!/usr/bin/env bash
# Admin: publish the guard, the swap and the withdrawal for this vault.
. "$(dirname "$0")/common.sh"
. scripts/verify.sh
load_vault
check_permissions after
stop_on_problems "Nothing was published."

NO_LINKS="$BUILD_DIR/no-links.json"
mkdir -p "$BUILD_DIR"
echo '[]' > "$NO_LINKS"

publish() { # id source abi-flags...
  local id=$1 source=$2 action=add file
  if is_published "$@"; then echo "Already published: $source"; return; fi
  file=$(render "$source")
  shift 2
  if exists 'getInteractionBundle(bytes32)((bytes32,bytes,uint256,(bytes32,bytes)[]))' "$id"; then action=update; fi
  admin interactions "$action" "$file" --id "$id" --flags 0 --linked-file "$NO_LINKS" "$@"
}
# The guard goes first, so the swap is never usable without its limits.
if is_guard_published; then
  echo "Already published: $GUARD_SOURCE"
else
  admin policies program publish "$POLICY" "$(render "$GUARD_SOURCE")" --max-steps 100000
  is_guard_published || { echo "The guard is not active. If the instance has timelocks, run: chainwall timelock pending" >&2; exit 1; }
fi
publish "$INTERACTION" "$SWAP_SOURCE" "${SWAP_ABIS[@]}"
publish "$WITHDRAWAL" "$WITHDRAW_SOURCE" "${WITHDRAW_ABIS[@]}"

check_published
note_other_interactions
stop_on_problems "If the instance has timelocks, run: chainwall timelock pending"
echo "All three scripts are published. The agent can swap up to $DAILY_USDC USDC a day, at most $MAX_LOSS_BPS bps below Chainlink."
