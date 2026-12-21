#!/usr/bin/env bash
# Read-only: checks that the agent key unlocks without a prompt and matches AGENT_ADDRESS.
. "$(dirname "$0")/common.sh"
load_vault
SIGNER_ADDRESS=$(cast wallet address $AGENT_SIGNER 2>/dev/null </dev/null) || {
  echo "The agent key needs a password. Add --password-file /path/to/file to AGENT_SIGNER in $ENV_FILE." >&2; exit 1; }
[ "$(cast to-check-sum-address "$SIGNER_ADDRESS")" = "$(cast to-check-sum-address "$AGENT_ADDRESS")" ] || {
  echo "AGENT_SIGNER unlocks $SIGNER_ADDRESS, but AGENT_ADDRESS is $AGENT_ADDRESS" >&2; exit 1; }
