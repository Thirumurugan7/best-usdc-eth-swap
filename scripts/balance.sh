#!/usr/bin/env bash
# Read-only: the vault's USDC and ETH.
. "$(dirname "$0")/common.sh"
load_vault
UNITS=$(cast call "$USDC" 'balanceOf(address)(uint256)' "$VAULT" --json | jq -r '.[0]')
echo "Vault holds $(cast format-units "$UNITS" 6) USDC and $(cast from-wei "$(cast balance "$VAULT")") ETH"
