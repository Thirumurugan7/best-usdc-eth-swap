set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

ENV_FILE="${ENV_FILE:-.env}"
[ -f "$ENV_FILE" ] || { echo "Missing $ENV_FILE. Run: cp .env.example .env" >&2; exit 1; }
set -a
. "$ENV_FILE"
set +a

for name in RPC_URL ADMIN_ADDRESS ADMIN_SIGNER AGENT_ADDRESS AGENT_SIGNER VAULT_SALT; do
  [ -n "${!name:-}" ] || { echo "Set $name in $ENV_FILE" >&2; exit 1; }
done
for tool in chainwall cast jq; do
  command -v "$tool" >/dev/null || { echo "Install $tool first" >&2; exit 1; }
done

export ETH_RPC_URL="$RPC_URL" CHAINWALL_RPC_URL="$RPC_URL"
[ "$(cast chain-id)" = 42161 ] || { echo "RPC_URL is not Arbitrum One" >&2; exit 1; }

VAULT_FILE="${VAULT_FILE:-.vault}"
BUILD_DIR="${BUILD_DIR:-build}"
GROUP=$(chainwall id agents)
POLICY=$(chainwall id agent-swap)
INTERACTION=$(chainwall id agent-best-swap)

USDC=0xaf88d065e77c8cC2239327C5EDb3A432268e5831
WETH=0x82aF49447D8a07e3bd95BD0d56f35241523fBab1
ETH_USD_FEED=0x639Fe6ab55C921f74e7fac1ee960C0B6293ba612

# ADMIN_SIGNER and AGENT_SIGNER hold several flags, so they stay unquoted.
admin() { chainwall "$@" $ADMIN_SIGNER; }
registry_read() {
  local sig=$1; shift
  cast call "$REGISTRY" "$sig" "$@"
}
REGISTRY=$(chainwall config show | sed -n 's/^"instance" = "\(0x[0-9a-fA-F]*\)"$/\1/p' | head -1)
[ -n "$REGISTRY" ] || { echo "The active Chainwall profile has no instance. See README step 1." >&2; exit 1; }

load_vault() {
  [ -s "$VAULT_FILE" ] || { echo "No vault yet. Run scripts/1-setup.sh" >&2; exit 1; }
  VAULT=$(cat "$VAULT_FILE")
}
