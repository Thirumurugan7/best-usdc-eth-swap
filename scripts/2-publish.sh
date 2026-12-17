#!/usr/bin/env bash
# Admin: compile the Lambdascript for this vault and publish it to the Registry.
. "$(dirname "$0")/common.sh"
load_vault

mkdir -p "$BUILD_DIR"
OUT="$BUILD_DIR/agent-best-swap.ls"
sed "s/{{policyId}}/$POLICY/; s/{{vault}}/$VAULT/" lambdascript/best-usdc-eth-swap.ls > "$OUT"

ACTION=add
SCRIPT=$(registry_read 'getInteractionScript(bytes32)(bytes)' "$INTERACTION" 2>/dev/null || true)
[ -z "$SCRIPT" ] || [ "$SCRIPT" = 0x ] || ACTION=update

admin interactions "$ACTION" "$OUT" --id "$INTERACTION" \
  --abi circle/usdc=abi/erc20.json \
  --abi weth/weth=abi/erc20.json \
  --abi uniswap/view-quoter=abi/quoter.json \
  --abi uniswap/swap-router=abi/router.json \
  --abi sushi/swap-router=abi/router.json \
  --abi lfj/weth-usdc-10=abi/lbpair.json
