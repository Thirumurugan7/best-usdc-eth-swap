# best-usdc-eth-swap

A Lambdascript for an agent that swaps USDC to ETH on Arbitrum One. One transaction quotes Uniswap V3, SushiSwap V3 and LFJ on chain, swaps on the one that pays the most, and leaves native ETH in the vault.

The USDC sits in a Chainwall vault. The agent's EOA signs the swap and pays the gas, and it never holds the funds.

The script is [`lambdascript/best-usdc-eth-swap.ls`](lambdascript/best-usdc-eth-swap.ls).

## Requirements

- [Chainwall CLI](https://github.com/okcontract/chainwall-cli-arbitrum) 0.4.0
- [Foundry](https://getfoundry.sh) (`cast` and `anvil`)
- `jq` and `bc`
- An Arbitrum One RPC endpoint

## Try it on a fork

This deploys a Chainwall instance on a local fork of Arbitrum One, runs the three scripts below and swaps 1,000 USDC against the real pools. It spends nothing and uses its own temporary Chainwall profile.

```sh
FORK_RPC_URL=https://your-arbitrum-rpc test/fork.sh
```

It prints `PASS` at the end. The first swap can take a few minutes, because the fork downloads pool state as it goes.

## Run it on Arbitrum One

### 1. Select your Chainwall instance

If you already have an instance, select its profile and go to step 2:

```sh
chainwall profile use YOUR_PROFILE
```

Otherwise import an admin key, deploy an instance, then read and accept the terms:

```sh
cast wallet import admin --interactive
chainwall profile create agent-swap
chainwall profile use agent-swap
chainwall config set chain 42161
chainwall config set rpc_url https://your-arbitrum-rpc
chainwall deploy --owner YOUR_ADMIN_ADDRESS --salt "agent swap" --no-auth-accounts --account admin
chainwall terms document --out terms.md
chainwall terms accept-terms --document-file terms.md --account admin
```

If the terms download fails, add `--ipfs-gateway https://gateway.pinata.cloud/ipfs` to that command.

### 2. Add the agent key

```sh
cast wallet import agent --interactive
cast wallet address --account agent
```

Send the agent address a little ETH on Arbitrum One for gas.

### 3. Fill in `.env`

```sh
cp .env.example .env
```

Set `RPC_URL`, `ADMIN_ADDRESS` and `AGENT_ADDRESS`. The signer lines already match the key names used above. For an agent that runs unattended, add `--password-file /path/to/file` to `AGENT_SIGNER`.

### 4. Set up permissions, catalog and vault

```sh
scripts/1-setup.sh
```

This adds the agent to a group with a one-approval policy, registers the tokens, pools and routers, and creates the vault. It prints the vault address. Running it again skips whatever already exists.

### 5. Publish the script

```sh
scripts/2-publish.sh
```

If your instance has timelocks on, steps 4 and 5 can queue actions. Approve and execute those before you continue.

### 6. Fund the vault and swap

Send USDC (`0xaf88d065e77c8cC2239327C5EDb3A432268e5831`) to the vault address, then:

```sh
scripts/3-swap.sh 1000      # 1,000 USDC, 0.5% slippage
scripts/3-swap.sh 1000 100  # 1,000 USDC, 1% slippage
```

The script sets the minimum ETH out from the Chainlink ETH/USD price, counting 1 USDC as 1 USD. The quote expires after 5 minutes.

## How the Lambdascript works

| Argument | Meaning |
| --- | --- |
| `$arg0` | USDC in, 6 decimals |
| `$arg1` | Minimum ETH out, in wei |
| `$arg2` | Quote expiry, Unix seconds |

1. It checks the policy, the vault, the arguments and the expiry.
2. It reads a quote from each DEX and keeps the highest. The DEX is packed into the low bits of that number (`4 * quote + id`), so the script carries one value on the VM stack.
3. It reverts if the best quote is below `$arg1`.
4. It swaps on that DEX and checks that the vault received at least the quoted amount.
5. It unwraps the WETH to ETH.

Any failed check reverts the whole transaction.

## Fork results

Each run swapped 1,000 USDC on an Arbitrum One fork on 17 December 2026.

| Best quote | ETH received | Gas |
| --- | --- | --- |
| Uniswap V3 | 0.719498 | 4.8M |
| SushiSwap V3 | 0.719117 | 7.2M |
| LFJ | 0.414609 | 16.8M |

Uniswap won at market prices. For the other two rows, the catalog entries of the better-priced pools were pointed at a thin pool on the fork. `test/fork.sh` runs the market price case.

## Limits

- **Agent key:** whoever holds it chooses the amount and the minimum ETH out. The ETH always stays in the vault, but a bad minimum allows a bad price. Add a policy program with a USDC budget and a price floor before funding the vault with real size.
- **Pools:** the script checks one fixed pool per DEX: the 0.05% pools on Uniswap and SushiSwap, and the 10 bin step pool on LFJ. The LFJ pool is thin.
- **Quoter:** Lambdascript reads are view-only, so the V3 quotes come from Uniswap's [view-only quoter](https://github.com/Uniswap/view-quoter-v3). Its README says it is not audited.
- **Vault type:** these scripts create and use an OKAccount. A Safe needs the `--via safe` or `--via module` route, which is untested here.
