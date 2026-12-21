# best-usdc-eth-swap

An AI agent that trades from a Chainwall vault on Arbitrum One, built to stay safe when the agent is tricked or its private key leaks.

The agent swaps USDC to ETH. Its EOA signs and pays gas, but the funds sit in the vault, and three Lambdascripts on chain decide what that key can do:

| Lambdascript | Role |
| --- | --- |
| [`best-usdc-eth-swap.ls`](lambdascript/best-usdc-eth-swap.ls) | The swap. Quotes Uniswap V3, SushiSwap V3 and WOOFi, uses the best one and keeps the ETH in the vault |
| [`agent-guard.ls`](lambdascript/agent-guard.ls) | The limits. Runs before every agent call: this swap only, 5,000 USDC a day, at most 1% below Chainlink |
| [`vault-withdraw.ls`](lambdascript/vault-withdraw.ls) | Withdrawals. Admin only |

## See it attacked

```sh
ollama pull qwen3:8b
FORK_RPC_URL=https://your-arbitrum-rpc demo/run.sh
```

This runs on a local fork of Arbitrum One with a real model and real pools. A web page tricks the agent into sending the funds away, then its private key leaks. [`DEMO.md`](DEMO.md) walks through each part.

## Requirements

- [Chainwall CLI](https://github.com/okcontract/chainwall-cli-arbitrum) 0.4.0
- [Foundry](https://getfoundry.sh) (`cast` and `anvil`)
- `jq`, `bc` and Python 3
- For the agent: [Ollama](https://ollama.com), or any OpenAI-compatible API with tool calling
- An Arbitrum One RPC endpoint

## Run the tests on a fork

This deploys a Chainwall instance on a local fork of Arbitrum One, runs the scripts below against the real pools, and checks that 22 bad calls and bad configurations are refused. It does not need a model. It spends nothing and uses its own temporary Chainwall profile.

```sh
FORK_RPC_URL=https://your-arbitrum-rpc test/fork.sh
```

Two more tests cover each DEX winning in turn, and changes after launch: new limits, a replaced agent key, the daily reset and timelocks.

```sh
FORK_RPC_URL=https://your-arbitrum-rpc test/routes.sh
FORK_RPC_URL=https://your-arbitrum-rpc test/lifecycle.sh
```

Each prints `PASS` at the end. Allow a few minutes for 1,000 USDC, because the fork downloads pool state as it goes. A larger amount, for example `test/fork.sh 100000`, reads far more state and can take 20 minutes.

## Run it on Arbitrum One

Follow [`MAINNET.md`](MAINNET.md). It covers the keys, the instance, a small first swap and how to stop the agent.

| Script | Signer | What it does |
| --- | --- | --- |
| `scripts/1-setup.sh` | admin | Permissions, catalog, price feeds and the vault |
| `scripts/2-publish.sh` | admin | Publishes the three Lambdascripts |
| `scripts/check.sh` | none | Checks permissions, catalog, limits and published bytecode |
| `scripts/balance.sh` | none | Shows the vault balance |
| `scripts/3-swap.sh 1000 [BPS]` | agent | Swaps 1,000 USDC, 50 bps slippage by default |
| `scripts/4-withdraw.sh TO eth\|usdc AMOUNT\|all` | admin | Withdraws from the vault |

The swap script sets the minimum ETH out from the Chainlink ETH/USD price, counting 1 USDC as 1 USD. The quote expires after 5 minutes.

## What the permission check covers

Setup reuses a group or policy only if it grants exactly what this setup needs. `scripts/check.sh` applies the same rules at any time:

- The agent group holds only the agent, and the admin group holds only the admin.
- Each policy needs one approval from its own group. No other policy accepts the agent.
- The agent has no admin role and no capability besides execute. It does not own or belong to a catalog org used here.
- Every catalog entry is active and points to the expected address.
- The guard on the agent policy matches this repo and the limits in `.env`.
- Both published scripts match this repo, with no flags and no linked scripts.

## How the guard works

`agent-guard.ls` is a policy program. Chainwall runs it before every call made under the agent policy, and a revert stops the call.

1. It accepts only the published swap, for this vault, with no native value.
2. It prices the USDC and ETH with the Chainlink feeds in the Registry. A price older than 25 hours is refused, and so is any price while the Arbitrum sequencer is down.
3. It requires the swap's minimum ETH out to be at most `MAX_LOSS_BPS` below that price. The swap then reverts unless the vault receives at least that minimum.
4. It adds the amount to a daily meter in the Registry and refuses anything over `DAILY_USDC`.

Only the admin can change or remove it. To change a limit, edit `.env` and run `scripts/2-publish.sh` again.

## How the swap works

| Argument | Meaning |
| --- | --- |
| `$arg0` | USDC in, 6 decimals |
| `$arg1` | Minimum ETH out, in wei |
| `$arg2` | Quote expiry, Unix seconds |

1. It checks the policy, the vault, the arguments and the expiry.
2. It reads a quote from each DEX and keeps the highest. WOOFi refuses to quote when its price is over 2 minutes old, so the script checks that first and skips WOOFi if needed. The DEX is packed into the low bits of that number (`4 * quote + id`), so the script carries one value on the VM stack.
3. It reverts if the best quote is below `$arg1`.
4. It swaps on that DEX and checks that the vault received at least the quoted amount.
5. It unwraps the WETH to ETH.

Any failed check reverts the whole transaction.

## Fork results

`test/routes.sh` swaps 1,000 USDC with the guard on and checks that the vault receives exactly the winning quote. On 20 December 2026 it gave:

| Situation | Winner | ETH received | Gas |
| --- | --- | --- | --- |
| Market prices | WOOFi | 0.648381 | 3.6M |
| WOOFi's price is stale | Uniswap V3 | 0.648069 | 3.5M |
| Only SushiSwap has liquidity | SushiSwap V3 | 0.647365 | 8.3M |
| No DEX has a fair price | none | refused | |

For the last two rows, the catalog entries of the other pools were pointed at an almost empty pool on the fork, which also raises the gas.

## Limits

- **A leaked agent key can still swap within the limits.** With the defaults, bad prices cost at most about 50 USDC a day against Chainlink. The thief can also turn up to 5,000 USDC a day into ETH and take the ETH in the agent's own wallet. Remove the agent as soon as you notice.
- **The day starts at 00:00 UTC.** The meter resets then, so one daily limit can be used just before midnight and another just after.
- **The admin key has no such limits.** It can withdraw everything and change the rules.
- **Other interactions:** the agent can run only the swap, but other users of the same instance could run other interactions against this vault. Each of those must check `$subjectPolicy` and `$subjectVault`. `scripts/check.sh` counts them, but it does not review them.
- **Quotes can block a swap:** if a Uniswap or SushiSwap quote reverts, the whole swap reverts. WOOFi also refuses trades above its own size limits.
- **WOOFi was hacked in March 2024**, when an attacker manipulated its WOO price on Arbitrum. The script uses its current pool, sends USDC only within a swap, and reverts unless the vault gets at least the quote and the minimum. If you do not want it, remove the WOOFi parts from the script and the catalog.
- **Pools:** the script checks one fixed pool per DEX: the 0.05% pools on Uniswap and SushiSwap, and WOOFi's single pool.
- **Quoter:** Lambdascript reads are view-only, so the V3 quotes come from Uniswap's [view-only quoter](https://github.com/Uniswap/view-quoter-v3). Its README says it is not audited.
- **Vault type:** these scripts create and use an OKAccount. A Safe needs the `--via safe` or `--via module` route, which is untested here.
