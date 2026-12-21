# shellcheck shell=bash
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

ENV_FILE="${ENV_FILE:-./.env}"
[ -f "$ENV_FILE" ] || { echo "Missing $ENV_FILE. Run: cp .env.example .env" >&2; exit 1; }
set -a
. "$ENV_FILE"
set +a

for name in RPC_URL ADMIN_ADDRESS ADMIN_SIGNER AGENT_ADDRESS AGENT_SIGNER LABEL DAILY_USDC MAX_LOSS_BPS; do
  [ -n "${!name:-}" ] || { echo "Set $name in $ENV_FILE" >&2; exit 1; }
done
[[ "$LABEL" =~ ^[a-z0-9-]+$ ]] || { echo "LABEL may hold lowercase letters, digits and hyphens" >&2; exit 1; }
[[ "$DAILY_USDC" =~ ^[1-9][0-9]*$ ]] || { echo "DAILY_USDC must be a whole number of USDC" >&2; exit 1; }
[[ "$MAX_LOSS_BPS" =~ ^[1-9][0-9]{0,2}$ ]] || { echo "MAX_LOSS_BPS must be from 1 to 999" >&2; exit 1; }
for tool in chainwall cast jq bc; do
  command -v "$tool" >/dev/null || { echo "Install $tool first" >&2; exit 1; }
done

export ETH_RPC_URL="$RPC_URL" CHAINWALL_RPC_URL="$RPC_URL"
[ "$(cast chain-id)" = 42161 ] || { echo "RPC_URL is not Arbitrum One" >&2; exit 1; }

VAULT_FILE="${VAULT_FILE:-.vault}"
BUILD_DIR="${BUILD_DIR:-build}"
VAULT_SALT="$LABEL vault"
GROUP=$(chainwall id "$LABEL-agents")
POLICY=$(chainwall id "$LABEL-agent-policy")
INTERACTION=$(chainwall id "$LABEL-swap")
ADMIN_GROUP=$(chainwall id "$LABEL-admins")
ADMIN_POLICY=$(chainwall id "$LABEL-admin-policy")
WITHDRAWAL=$(chainwall id "$LABEL-withdraw")
EXECUTE=$(cast keccak cap.registry.interaction.execute)

USDC=0xaf88d065e77c8cC2239327C5EDb3A432268e5831
WETH=0x82aF49447D8a07e3bd95BD0d56f35241523fBab1
ETH_USD_FEED=0x639Fe6ab55C921f74e7fac1ee960C0B6293ba612
USDC_USD_FEED=0x50834F3163758fcC1Df9973b6e91f0F0F0434aD3
SEQUENCER_FEED=0xFdB631F5EE196F0ed6FAa767959853A9F217697D
DAILY_UNITS=$(cast parse-units "$DAILY_USDC" 6)
METER=$(cast keccak "$LABEL daily usdc")

# org id address
CATALOG="circle usdc $USDC
weth weth $WETH
uniswap view-quoter 0x5e55c9e631fae526cd4b0526c4818d6e0a9ef0e3
uniswap usdc-weth-500 0xC6962004f452bE9203591991D15f6b388e09E8D0
uniswap swap-router 0xE592427A0AEce92De3Edee1F18E0157C05861564
sushi usdc-weth-500 0xf3Eb87C1F6020982173C908E7eB31aA66c1f0296
sushi swap-router 0x8A21F6768C1f8075791D08546Dadf6daA0bE820c
woofi pool 0x5520385bFcf07Ec87C4c53A7d8d65595Dff69FA4
woofi oracle 0xf9b0c8Ee13AE2fC0665764ecbdB417685dEa8081"

SWAP_SOURCE=lambdascript/best-usdc-eth-swap.ls
SWAP_ABIS=(--abi circle/usdc=abi/erc20.json --abi weth/weth=abi/erc20.json
  --abi uniswap/view-quoter=abi/quoter.json --abi uniswap/swap-router=abi/router.json
  --abi sushi/swap-router=abi/router.json --abi woofi/pool=abi/woofi-pool.json --abi woofi/oracle=abi/woofi-oracle.json)
WITHDRAW_SOURCE=lambdascript/vault-withdraw.ls
WITHDRAW_ABIS=(--abi circle/usdc=abi/erc20.json)
GUARD_SOURCE=lambdascript/agent-guard.ls

# ADMIN_SIGNER and AGENT_SIGNER hold several flags, so they stay unquoted.
admin() { chainwall "$@" $ADMIN_SIGNER; }
registry_read() {
  local sig=$1; shift
  cast call "$REGISTRY" "$sig" "$@"
}
REGISTRY=$(chainwall config show | sed -n 's/^"instance" = "\(0x[0-9a-fA-F]*\)"$/\1/p' | head -1)
[ -n "$REGISTRY" ] || { echo "The active Chainwall profile has no instance. See MAINNET.md step 3." >&2; exit 1; }

INTERACT=$(chainwall config show | sed -n 's/^"interact" = "\(0x[0-9a-fA-F]*\)"$/\1/p' | head -1)

# Least ETH for a USDC amount at the Chainlink price, less some basis points. Counts 1 USDC as 1 USD.
minimum_eth() { # usdc-units bps
  local round price updated now
  round=$(cast call "$ETH_USD_FEED" 'latestRoundData()(uint80,int256,uint256,uint256,uint80)' --json)
  price=$(jq -er '.[1]' <<<"$round")
  updated=$(jq -er '.[3]' <<<"$round")
  now=$(cast block latest -f timestamp)
  [ "$((now - updated))" -le 86400 ] || { echo "Chainlink price is more than a day old" >&2; return 1; }
  echo "$1 * 10^20 * (10000 - $2) / ($price * 10000)" | BC_LINE_LENGTH=0 bc
}

EXECUTE_SIGNATURE='directExecuteFromAccount(address,bytes32,bytes32,uint256[],uint256,uint256,uint256,address,bytes)(uint256)'
# Prints why the chain would refuse this agent call, or nothing if it would accept it.
refusal() { # policy interaction args deadline
  local output
  if output=$(cast call "$INTERACT" --from "$AGENT_ADDRESS" "$EXECUTE_SIGNATURE" \
    "$VAULT" "$1" "$2" "$3" 100000 0 "$4" "$AGENT_ADDRESS" 0x 2>&1); then return 0; fi
  explain "$output"
}
explain() {
  case "$1" in
    *4552525f3031*) echo "ERR_01: a \$require in the Lambdascript failed" ;;
    *4552525f3034*) echo "ERR_04: a call made by the Lambdascript failed, such as the daily USDC meter refusing the amount" ;;
    *"$(cast sig 'PolicyCallerCannotSatisfy()' | cut -c3-)"*) echo "PolicyCallerCannotSatisfy: the agent is not in that policy's group" ;;
    *"$(cast sig 'ExecutorNotAuthorized()' | cut -c3-)"*) echo "ExecutorNotAuthorized: no execute capability" ;;
    *AccessControlUnauthorizedAccount*) echo "AccessControlUnauthorizedAccount: the agent is not an admin" ;;
    *) grep -m1 -i 'error' <<<"$1" | cut -c1-300 ;;
  esac
}

load_vault() {
  local allowed
  [ -s "$VAULT_FILE" ] || { echo "No vault yet. Run scripts/1-setup.sh" >&2; exit 1; }
  VAULT=$(cat "$VAULT_FILE")
  allowed=$(registry_read 'isAccountAllowed(address)(bool)' "$VAULT")
  [ "$allowed" = true ] || { echo "$VAULT does not belong to the active Chainwall profile" >&2; exit 1; }
}

# Writes the source for this vault to BUILD_DIR and prints the path.
render() {
  local out
  mkdir -p "$BUILD_DIR"
  out="$BUILD_DIR/$(basename "$1")"
  sed "s/{{policyId}}/$POLICY/; s/{{adminPolicyId}}/$ADMIN_POLICY/; s/{{vault}}/$VAULT/
    s/{{interactionId}}/$INTERACTION/; s/{{registry}}/$REGISTRY/; s/{{meterId}}/$METER/
    s/{{dailyUsdc}}/$DAILY_UNITS/; s/{{keepBps}}/$((10000 - MAX_LOSS_BPS))/" "$1" > "$out"
  echo "$out"
}
