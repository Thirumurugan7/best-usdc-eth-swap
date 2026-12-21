#!/usr/bin/env bash
# Read-only: checks permissions, catalog, vault and both published scripts. Needs no signer.
. "$(dirname "$0")/common.sh"
. scripts/verify.sh
load_vault
check_permissions after
check_published
note_other_interactions
stop_on_problems "Do not fund or use this vault until they are fixed."
echo "All checks passed for vault $VAULT"
