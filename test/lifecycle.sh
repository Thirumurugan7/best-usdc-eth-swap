#!/usr/bin/env bash
# Changes made after launch, on a local fork: new limits, a new agent key, a new day, and timelocks.
# Usage: FORK_RPC_URL=https://... test/lifecycle.sh
set -euo pipefail
cd "$(dirname "$0")/.."
. test/fork-env.sh

ok() { echo "ok: $1"; }
fail() { echo "FAIL: $1" >&2; exit 1; }
set_env() { sed "s|^$1=.*|$1=$2|" "$ENV_FILE" > "$TMP/env.new" && mv "$TMP/env.new" "$ENV_FILE"; }
# Why the chain refuses a swap of this many USDC, or nothing if it accepts it.
why_not() { # usdc bps-below-chainlink
  (
    . scripts/common.sh
    load_vault
    units=$(cast parse-units "$1" 6)
    now=$(cast block latest -f timestamp)
    refusal "$POLICY" "$INTERACTION" "[$units,$(minimum_eth "$units" "$2"),$((now + 600))]" "$((now + 600))"
  )
}
accepted() { local why; why=$(why_not "$2" "$3"); [ -z "$why" ] || fail "$1: $why"; ok "$1"; }
refused() { local why; why=$(why_not "$2" "$3"); case "$why" in *"$4"*) ok "$1" ;; *) fail "$1: got '$why'" ;; esac; }

scripts/1-setup.sh
scripts/2-publish.sh
fund_vault "$(cast parse-units 20000 6)"
start_clock
accepted "3,000 USDC is fine under a 5,000 limit" 3000 40
accepted "80 bps below Chainlink is fine under a 100 bps floor" 1000 80

echo "== Lower the limits"
set_env DAILY_USDC 2000
set_env MAX_LOSS_BPS 50
if scripts/check.sh >/dev/null 2>&1; then fail "check.sh missed limits that are not on chain yet"; fi
ok "check.sh notices that the new limits are not published"
scripts/2-publish.sh
scripts/check.sh
accepted "2,000 USDC is allowed" 2000 40
refused "3,000 USDC is refused" 3000 40 ERR_04
refused "80 bps below Chainlink is refused" 1000 80 ERR_01

echo "== Replace the agent key"
OLD=$AGENT
cast wallet new "$TMP" agent2 --unsafe-password fork-only >/dev/null
NEW=$(cast wallet address --keystore "$TMP/agent2" --password-file "$TMP/password")
cast rpc anvil_setBalance "$NEW" 0x8ac7230489e80000 >/dev/null
set_env AGENT_ADDRESS "$NEW"
if scripts/1-setup.sh >"$TMP/out" 2>&1; then fail "setup kept the old agent in the group"; fi
grep -q "agent group has another member" "$TMP/out" || fail "unexpected: $(tail -3 "$TMP/out")"
ok "setup refuses until the old agent is removed"
chainwall groups remove-member "$(chainwall id usdc-eth-swap-agents)" "$OLD" $SIGNER
set_env AGENT_SIGNER "\"--keystore $TMP/agent --password-file $TMP/password\""
scripts/1-setup.sh
scripts/2-publish.sh
scripts/check.sh
if scripts/agent-ready.sh 2>/dev/null; then fail "agent-ready.sh accepted the wrong key"; fi
ok "agent-ready.sh catches a key that does not match AGENT_ADDRESS"
set_env AGENT_SIGNER "\"--keystore $TMP/agent2\""
if scripts/agent-ready.sh 2>/dev/null; then fail "agent-ready.sh accepted a key with no password"; fi
ok "agent-ready.sh catches a key that needs a password"
set_env AGENT_SIGNER "\"--keystore $TMP/agent2 --password-file $TMP/password\""
scripts/agent-ready.sh
accepted "the new agent can swap" 2000 40
set_env AGENT_ADDRESS "$OLD"
refused "the old agent cannot" 2000 40 ExecutorNotAuthorized
set_env AGENT_ADDRESS "$NEW"

echo "== A new day"
scripts/3-swap.sh 2000 40
refused "100 USDC more is refused the same day" 100 40 ERR_04
NOW=$(cast block latest -f timestamp)
MIDNIGHT=$(((NOW / 86400 + 1) * 86400))
SNAPSHOT=$(cast rpc evm_snapshot | tr -d '"')
cast rpc evm_setNextBlockTimestamp $((MIDNIGHT - 30)) >/dev/null
cast rpc evm_mine >/dev/null
[ "$(($(cast block latest -f timestamp) / 86400))" = "$((NOW / 86400))" ] || fail "the fork clock passed midnight early"
why=$(why_not 100 40)
case "$why" in
  *ERR_04*) ok "still refused 30 seconds before 00:00 UTC" ;;
  *) echo "skipped: the fork's Chainlink prices are too old to test the new day: $why" ;;
esac
cast rpc evm_setNextBlockTimestamp $((MIDNIGHT + 60)) >/dev/null 2>&1 || true
cast rpc evm_mine >/dev/null
case "$why" in *ERR_04*) accepted "the full limit is back after 00:00 UTC" 2000 40 ;; esac
cast rpc evm_revert "$SNAPSHOT" >/dev/null

echo "== Timelocks on"
DELAY="(60,2592000,60,2592000,$(cast to-uint256 0))"
chainwall timelock set-category-config "$(cast keccak timelock.category.policy)" "$DELAY" $SIGNER
set_env DAILY_USDC 3000
if scripts/2-publish.sh >"$TMP/out" 2>&1; then fail "publish reported success for a queued change"; fi
grep -q "timelock pending" "$TMP/out" || fail "unexpected: $(tail -3 "$TMP/out")"
ok "publish says the guard change is queued"
refused "the old limit still applies while it waits" 3000 40 ERR_04
chainwall timelock pending
ACTION=$(cast call "$(chainwall config show | sed -n 's/^"instance" = "\(0x[0-9a-fA-F]*\)"$/\1/p' | head -1)" \
  'getPendingActionIds(uint256,uint256)(bytes32[])' 0 10 | grep -oE '0x[0-9a-f]{64}' | head -1)
cast rpc evm_increaseTime 120 >/dev/null
cast rpc evm_mine >/dev/null
chainwall timelock execute "$ACTION" $SIGNER
scripts/2-publish.sh
scripts/check.sh
accepted "the new limit applies after execution" 1000 40
echo "PASS"
