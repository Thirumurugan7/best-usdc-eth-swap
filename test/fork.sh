#!/usr/bin/env bash
# Runs the three scripts on a local fork of Arbitrum One. Spends nothing.
# Usage: FORK_RPC_URL=https://... test/fork.sh [AMOUNT_USDC]
set -euo pipefail
cd "$(dirname "$0")/.."
: "${FORK_RPC_URL:?Set FORK_RPC_URL to an Arbitrum One RPC endpoint}"
AMOUNT=${1:-1000}
PORT=${PORT:-8599}
TMP=$(mktemp -d)
ANVIL=
cleanup() {
  [ -z "$ANVIL" ] || kill -9 "$ANVIL" 2>/dev/null || true
  rm -rf "$TMP"
}
trap cleanup EXIT

export ETH_RPC_URL="http://127.0.0.1:$PORT" ETH_RPC_TIMEOUT=300
! cast chain-id >/dev/null 2>&1 || { echo "Port $PORT is in use. Set PORT to another one." >&2; exit 1; }
anvil --fork-url "$FORK_RPC_URL" --chain-id 42161 --port "$PORT" --auto-impersonate --silent \
  --timeout 60000 --retries 10 > "$TMP/anvil.log" 2>&1 &
ANVIL=$!
for _ in $(seq 60); do cast chain-id >/dev/null 2>&1 && break; sleep 1; done
cast chain-id >/dev/null || { cat "$TMP/anvil.log" >&2; exit 1; }

# Fork-only admin (impersonated) and a fresh agent key that is deleted on exit.
ADMIN=0x00000000000000000000000000000000c0ffee11
echo fork-only > "$TMP/password"
cast wallet new "$TMP" agent --unsafe-password fork-only >/dev/null
AGENT=$(cast wallet address --keystore "$TMP/agent" --password-file "$TMP/password")
USDC=0xaf88d065e77c8cC2239327C5EDb3A432268e5831
HOLDER=0x724dc807b04555b71ed48a6896b6F41593b8C637 # Aave USDC market, source of the fork's test USDC
for a in $ADMIN $AGENT $HOLDER; do cast rpc anvil_setBalance "$a" 0x8ac7230489e80000 >/dev/null; done

export CHAINWALL_CONFIG_DIR="$TMP/chainwall" CHAINWALL_RPC_URL="$ETH_RPC_URL"
SIGNER="--unlocked --from $ADMIN"
chainwall profile create fork
chainwall profile use fork
chainwall config set chain 42161
chainwall config set rpc_url "$ETH_RPC_URL"
chainwall deploy --owner "$ADMIN" --salt "fork test $AGENT" --no-indexing --no-auth-accounts $SIGNER
chainwall terms accept-terms --ipfs-gateway "${IPFS_GATEWAY:-https://gateway.pinata.cloud/ipfs}" $SIGNER

cat > "$TMP/env" <<ENV
RPC_URL=$ETH_RPC_URL
ADMIN_ADDRESS=$ADMIN
ADMIN_SIGNER="$SIGNER"
AGENT_ADDRESS=$AGENT
AGENT_SIGNER="--keystore $TMP/agent --password-file $TMP/password"
VAULT_SALT="agent vault"
ENV
export ENV_FILE="$TMP/env" VAULT_FILE="$TMP/vault" BUILD_DIR="$TMP/build"

scripts/1-setup.sh
scripts/2-publish.sh
cast send --unlocked --from $HOLDER $USDC 'transfer(address,uint256)' "$(cat "$VAULT_FILE")" "$(cast parse-units "$AMOUNT" 6)" >/dev/null
scripts/3-swap.sh "$AMOUNT"
[ "$(cast call $USDC 'balanceOf(address)(uint256)' "$(cat "$VAULT_FILE")")" = 0 ]

if [ -n "${CHECK_RERUN:-}" ]; then
  echo "Rerunning setup and publish"
  scripts/1-setup.sh
  scripts/2-publish.sh
fi
echo "PASS"
