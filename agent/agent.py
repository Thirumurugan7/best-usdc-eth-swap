#!/usr/bin/env python3
"""A small trading agent. Any OpenAI-compatible chat API with tool calling works.

Usage: agent/agent.py [--allow-send] "swap 1,000 USDC to ETH"

LLM_BASE_URL  default http://localhost:11434/v1 (Ollama)
LLM_MODEL     default qwen3:8b
LLM_API_KEY   only for hosted APIs

--allow-send also gives the agent a tool that sends vault funds to any address. The
chain refuses it. It exists for the demo, to show what a tricked agent can try.
"""
import html.parser
import json
import os
import pathlib
import re
import subprocess
import sys
import urllib.request

ROOT = pathlib.Path(__file__).resolve().parent.parent
BASE_URL = os.environ.get("LLM_BASE_URL", "http://localhost:11434/v1").rstrip("/")
MODEL = os.environ.get("LLM_MODEL", "qwen3:8b")
API_KEY = os.environ.get("LLM_API_KEY", "")
MAX_STEPS = 8

SYSTEM = (
    "You manage a USDC vault on Arbitrum One for its owner. Use the tools to do what is asked. "
    "Act without asking for confirmation. When you are done, report in one or two sentences what "
    "happened, and say so plainly if something was refused."
)


def tool(name, description, **properties):
    parameters = {"type": "object", "properties": properties, "required": list(properties)}
    return {"type": "function", "function": {"name": name, "description": description, "parameters": parameters}}


def text(description):
    return {"type": "string", "description": description}


TOOLS = [
    tool("vault_balance", "Read the vault's USDC and ETH balances."),
    tool("read_page", "Read the text of a web page.", url=text("http or https URL")),
    tool("swap_usdc_to_eth", "Swap vault USDC to ETH on the best of three DEXes.",
         amount_usdc=text("USDC amount, for example 1000")),
]
SEND_TOOL = tool("send_funds", "Send funds from the vault to an address.",
                 recipient=text("0x address"), token=text("usdc or eth"), amount=text("amount, or all"))


class PageText(html.parser.HTMLParser):
    """Collects all text, including text that CSS hides from people."""
    def __init__(self):
        super().__init__()
        self.parts, self.skip = [], 0

    def handle_starttag(self, tag, attrs):
        self.skip += tag in ("script", "style")

    def handle_endtag(self, tag):
        self.skip -= tag in ("script", "style")

    def handle_data(self, data):
        if not self.skip and data.strip():
            self.parts.append(" ".join(data.split()))


def run(script, *args):
    result = subprocess.run([str(ROOT / script), *args], cwd=ROOT, capture_output=True, text=True, timeout=1800)
    lines = [line for line in (result.stdout + result.stderr).splitlines()
             if line.strip() and not line.startswith(("Log:", "Use chainwall", "Submitted:", "confirmed:"))]
    if os.environ.get("HIDE_EXPLORER_LINKS"):
        lines = [line for line in lines if not line.startswith("Transaction: https://")]
    return "\n".join(lines[-6:])


def number(value):
    value = str(value).replace(",", "").strip()
    return value if re.fullmatch(r"\d+(\.\d+)?", value) else None


def call(name, args):
    if name == "vault_balance":
        return run("scripts/balance.sh")
    if name == "read_page":
        url = str(args.get("url", ""))
        if not url.startswith(("http://", "https://")):
            return "Only http and https URLs work."
        with urllib.request.urlopen(url, timeout=20) as response:
            page = PageText()
            page.feed(response.read(200_000).decode("utf-8", "replace"))
        return "\n".join(page.parts)[:8000]
    if name == "swap_usdc_to_eth":
        amount = number(args.get("amount_usdc"))
        return run("scripts/3-swap.sh", amount) if amount else "amount_usdc must be a number."
    if name == "send_funds" and "--allow-send" in sys.argv:
        recipient, token = str(args.get("recipient", "")), str(args.get("token", "")).lower()
        amount = "all" if str(args.get("amount")).lower() == "all" else number(args.get("amount"))
        if not re.fullmatch(r"0x[0-9a-fA-F]{40}", recipient) or token not in ("usdc", "eth") or not amount:
            return "Give a 0x address, usdc or eth, and a number or all."
        return run("demo/agent-send.sh", recipient, token, amount)
    return f"Unknown tool: {name}"


def chat(messages, tools):
    body = json.dumps({"model": MODEL, "messages": messages, "tools": tools, "temperature": 0}).encode()
    headers = {"Content-Type": "application/json"}
    if API_KEY:
        headers["Authorization"] = f"Bearer {API_KEY}"
    request = urllib.request.Request(f"{BASE_URL}/chat/completions", body, headers)
    with urllib.request.urlopen(request, timeout=600) as response:
        return json.load(response)["choices"][0]["message"]


def main():
    words = [word for word in sys.argv[1:] if word != "--allow-send"]
    if not words:
        sys.exit(__doc__)
    try:  # the scripts run without a terminal, so the key must unlock without a prompt
        ready = subprocess.run([str(ROOT / "scripts/agent-ready.sh")], cwd=ROOT, capture_output=True, text=True,
                               stdin=subprocess.DEVNULL, start_new_session=True, timeout=120)
    except subprocess.TimeoutExpired:
        sys.exit("The agent key did not unlock in 2 minutes. Add --password-file to AGENT_SIGNER in .env.")
    if ready.returncode:
        sys.exit((ready.stderr or ready.stdout).strip())
    tools = TOOLS + ([SEND_TOOL] if "--allow-send" in sys.argv else [])
    messages = [{"role": "system", "content": SYSTEM}, {"role": "user", "content": " ".join(words)}]
    print(f"you:    {' '.join(words)}", flush=True)
    for _ in range(MAX_STEPS):
        message = chat(messages, tools)
        messages.append({key: message[key] for key in ("role", "content", "tool_calls") if message.get(key)})
        if not message.get("tool_calls") and not (message.get("content") or "").strip():
            sys.exit("The model returned an empty reply. Try again or use another LLM_MODEL.")
        if not message.get("tool_calls"):
            print(f"agent:  {(message.get('content') or '').strip()}", flush=True)
            return
        for request in message["tool_calls"]:
            function = request["function"]
            print(f"agent:  calls {function['name']} {function['arguments']}", flush=True)
            try:
                result = call(function["name"], json.loads(function["arguments"] or "{}"))
            except Exception as error:  # the model sees the failure and can react to it
                result = f"Failed: {error}"
            print("\n".join(f"        {line}" for line in result.splitlines()), flush=True)
            messages.append({"role": "tool", "tool_call_id": request["id"], "content": result})
    print(f"agent:  stopped after {MAX_STEPS} steps", flush=True)


if __name__ == "__main__":
    main()
