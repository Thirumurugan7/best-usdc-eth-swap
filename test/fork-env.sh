# shellcheck shell=bash
# Starts a local fork of Arbitrum One with a fresh Chainwall instance and fork-only keys.
# Source it from the repo root. Everything is deleted on exit.
: "${FORK_RPC_URL:?Set FORK_RPC_URL to an Arbitrum One RPC endpoint}"
PORT=${PORT:-8599}
TMP=$(mktemp -d)
ANVIL=
cleanup() {
  [ -z "$ANVIL" ] || kill -9 "$ANVIL" 2>/dev/null || true
  rm -rf "$TMP"
}
trap cleanup EXIT

export ETH_RPC_URL="http://127.0.0.1:$PORT" ETH_RPC_TIMEOUT=900
! cast chain-id >/dev/null 2>&1 || { echo "Port $PORT is in use. Set PORT to another one." >&2; exit 1; }
anvil --fork-url "$FORK_RPC_URL" --chain-id 42161 --port "$PORT" --auto-impersonate --silent \
  --timeout 60000 --retries 10 > "$TMP/anvil.log" 2>&1 &
ANVIL=$!
disown $ANVIL
for _ in $(seq 60); do cast chain-id >/dev/null 2>&1 && break; sleep 1; done
cast chain-id >/dev/null || { cat "$TMP/anvil.log" >&2; exit 1; }
# WOOFi quotes expire after 2 minutes. Holding the clock at the fork block keeps them live.
[ -z "${HOLD_CLOCK:-}" ] || cast rpc anvil_setBlockTimestampInterval 0 >/dev/null

# Fresh fork-only keys, deleted on exit.
echo fork-only > "$TMP/password"
for key in admin agent; do cast wallet new "$TMP" "$key" --unsafe-password fork-only >/dev/null; done
ADMIN=$(cast wallet address --keystore "$TMP/admin" --password-file "$TMP/password")
AGENT=$(cast wallet address --keystore "$TMP/agent" --password-file "$TMP/password")
USDC=0xaf88d065e77c8cC2239327C5EDb3A432268e5831
HOLDER=0x724dc807b04555b71ed48a6896b6F41593b8C637 # Aave USDC market, source of the fork's test USDC
RECIPIENT=0x00000000000000000000000000000000c0FFeE22
for a in "$ADMIN" "$AGENT" $HOLDER; do cast rpc anvil_setBalance "$a" 0x8ac7230489e80000 >/dev/null; done

export CHAINWALL_CONFIG_DIR="$TMP/chainwall" CHAINWALL_RPC_URL="$ETH_RPC_URL"
SIGNER="--keystore $TMP/admin --password-file $TMP/password"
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
LABEL=usdc-eth-swap
DAILY_USDC=${DAILY_USDC:-5000}
MAX_LOSS_BPS=100
ENV
export ENV_FILE="$TMP/env" VAULT_FILE="$TMP/vault" BUILD_DIR="$TMP/build"

fund_vault() { # usdc-units
  cast send --unlocked --from $HOLDER $USDC 'transfer(address,uint256)' "$(cat "$VAULT_FILE")" "$1" >/dev/null
}
# From here on the fork mines by itself, so its clock does not fall behind during slow reads.
start_clock() { [ -n "${HOLD_CLOCK:-}" ] || cast rpc evm_setIntervalMining 3 >/dev/null; }
