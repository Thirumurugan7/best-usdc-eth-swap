# Deploy on Arbitrum One

You act as two people here: the **admin**, who owns the Chainwall instance, and the **agent**, whose EOA signs swaps. Use two different keys.

| Wallet | Pays for | Gas on a fork | At 0.02 gwei |
| --- | --- | --- | --- |
| Admin | deploying the instance | 45.5M | 0.00091 ETH |
| Admin | setup and publishing | 9.0M | 0.00018 ETH |
| Agent | one 1,000 USDC swap | 3.6M | 0.00007 ETH |

Fund the admin with 0.01 ETH and the agent with 0.002 ETH on Arbitrum One. That leaves room for a higher gas price and the L1 data cost, which a fork does not charge.

## 1. Pass the fork tests

```sh
FORK_RPC_URL=https://your-arbitrum-rpc test/fork.sh
FORK_RPC_URL=https://your-arbitrum-rpc test/routes.sh
FORK_RPC_URL=https://your-arbitrum-rpc test/lifecycle.sh
```

Continue only if all three print `PASS`.

## 2. Import both keys

```sh
cast wallet import admin --interactive
cast wallet import agent --interactive
cast wallet address --account admin
cast wallet address --account agent
```

Send ETH to both addresses.

## 3. Deploy a Chainwall instance

Use a new instance for this vault. On a shared one, every other interaction that skips a vault check can run against your vault.

```sh
chainwall profile create agent-swap
chainwall profile use agent-swap
chainwall config set chain 42161
chainwall config set rpc_url https://your-arbitrum-rpc

chainwall deploy --owner YOUR_ADMIN_ADDRESS --salt "agent swap" --no-auth-accounts --account admin --dry-run
chainwall deploy --owner YOUR_ADMIN_ADDRESS --salt "agent swap" --no-auth-accounts --account admin
```

The deployment sends three transactions. If it stops partway, do not start again: it prints the Registry address and the `--stage` command that resumes it.

Read the terms, then accept them:

```sh
chainwall terms document --out terms.md
chainwall terms accept-terms --document-file terms.md --account admin
```

If the download fails, add `--ipfs-gateway https://gateway.pinata.cloud/ipfs` to the first command.

To use an instance you already have, run `chainwall profile use YOUR_PROFILE` instead of this step. `ADMIN_ADDRESS` must hold `ADMIN_ROLE` on it.

## 4. Fill in `.env`

```sh
cp .env.example .env
```

Set `RPC_URL`, `ADMIN_ADDRESS` and `AGENT_ADDRESS`. Review the two limits: `DAILY_USDC` is how much the agent can swap per UTC day, and `MAX_LOSS_BPS` is how far below Chainlink a swap may land. Keep `LABEL` unless you run a second agent on the same instance.

## 5. Set up permissions, catalog, price feeds and vault

```sh
scripts/1-setup.sh
```

It first checks any group, policy or catalog entry that already exists. If one gives someone extra access, it stops before sending a transaction and names the problem. At the end it checks the whole result again and prints the vault address.

## 6. Publish the limits and the scripts

```sh
scripts/2-publish.sh
```

It publishes the guard first, so the swap never exists without its limits. It then reads the published bytecode back from the Registry and compares it with this repo.

## 7. Check everything

```sh
scripts/check.sh
```

Do not fund the vault unless this prints `All checks passed`. It is read-only, so run it again whenever the instance changes.

If your instance has timelocks, steps 5 and 6 stop with items missing. Run `chainwall timelock pending`, approve and execute those actions, then rerun the step.

## 8. Make a small swap and withdraw it

Send 100 USDC to the vault address. It must be native USDC on Arbitrum One: `0xaf88d065e77c8cC2239327C5EDb3A432268e5831`.

```sh
scripts/3-swap.sh 100
scripts/4-withdraw.sh YOUR_ADMIN_ADDRESS eth all
```

Check both transactions on Arbiscan before you send more.

## 9. Hand it to the agent

```sh
ollama pull qwen3:8b
agent/agent.py "Swap 100 USDC to ETH."
```

For a hosted model, set `LLM_BASE_URL`, `LLM_MODEL` and `LLM_API_KEY`. Do not use `--allow-send` here. It exists for the demo.

The agent cannot type a password. Before this step, set `AGENT_SIGNER` in `.env` to `"--account agent --password-file /path/to/file"`, and make that file readable only by the agent's user with `chmod 600`.

## 10. Before larger amounts

Keep the vault close to a few days of `DAILY_USDC`. The instance's timelock delays all start at zero, so an admin change applies at once. Set delays before other people rely on this vault.

The admin key can change every rule here and withdraw everything, so keep it off the machine that runs the agent.

## Stop the agent

```sh
chainwall groups remove-member "$(chainwall id usdc-eth-swap-agents)" AGENT_ADDRESS --account admin
```

Swaps fail as soon as this confirms, unless group changes are timelocked. If you changed `LABEL`, replace `usdc-eth-swap` with it. The admin can still withdraw.

To replace the agent key, run that command for the old address, set the new `AGENT_ADDRESS` in `.env`, then repeat steps 5 to 7.
