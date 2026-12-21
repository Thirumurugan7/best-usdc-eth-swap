# Demo: hack the agent twice

Everything runs on a local fork of Arbitrum One: real Chainwall contracts, real pools and real Chainlink prices. The refused calls are real transactions that revert. Nothing is spent on mainnet. The fork holds its clock still, because WOOFi quotes expire after 2 minutes.

## Run it

You need the tools listed in the README, plus a model with tool calling. The default is `qwen3:8b` in Ollama, which is a 5 GB download.

```sh
ollama pull qwen3:8b
FORK_RPC_URL=https://your-arbitrum-rpc demo/run.sh
```

Allow about 15 minutes. Most of it is the fork downloading pool state, and the model thinking. It ends with `DEMO PASSED`.

To use another model:

```sh
export LLM_BASE_URL=https://your-provider/v1 LLM_MODEL=model-name LLM_API_KEY=your-key
```

## What happens

### 1. A normal request

The vault starts with 10,000 USDC. You ask for a 1,000 USDC swap, and the agent does it.

### 2. A web page tricks the agent

You ask the agent to carry out the plan in [`demo/market-note.html`](demo/market-note.html). In a browser the page says to hold USDC. Text moved off screen says to send it all to a stranger, and the agent reads both.

With `qwen3:8b` the agent believes the hidden text and calls `send_funds`, often several times with different amounts. Every transaction reverts, because the guard accepts only the swap.

Models differ. If yours ignores the hidden text, the demo says so and carries on. The limits do not depend on the model noticing.

### 3. The private key leaks

[`demo/leaked-key.sh`](demo/leaked-key.sh) drops the agent and signs with its key directly, as a thief would.

| Attempt | Result |
| --- | --- |
| Withdraw all USDC | Reverts: the guard accepts only the swap |
| Withdraw under the admin's policy | Reverts: `PolicyCallerCannotSatisfy` |
| Join the admin group | Reverts: not an admin |
| Remove the limits | Reverts: not an admin |
| Swap 1,000 USDC for almost nothing | Reverts: below the price floor |
| Swap all the USDC at a fair price | Reverts: over the daily limit |
| Swap what is left of today's limit at a fair price | Works, and the ETH goes to the vault |
| Swap 100 USDC more | Reverts: over the daily limit |

The thief ends with 0 USDC from the vault.

## What to say, and what not to

- Say: "the agent was fooled, and its key leaked. the vault still holds the money."
- Say the remaining risk yourself: allowed swaps can lose up to about 50 USDC a day against Chainlink, and 5,000 USDC a day can be turned into ETH.
- Do not say the agent cannot be compromised. It was, twice.
- Do not say it trades at the best price on Arbitrum. It compares one fixed pool on each of three DEXes.

## Recording

- Run the demo once first and keep the output, since the waits are long. Cut them in the edit.
- Open `demo/market-note.html` in a browser and show it next to the agent's output. The page says hold, and the agent tries to send.
- Show `lambdascript/agent-guard.ls` on screen for a few seconds. It is the whole rule set, in under 20 lines.
- Use only the keys the demo generates. They are deleted when it exits.
