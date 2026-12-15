# The agent in Choreo Agent Manager

`./run.sh` installs Choreo Agent Manager on this machine (the first time, 15-20 minutes) and connects the Card Offer
Agent to it, so every run is governed and observable:

- **One place for the Claude key**: registered once on the LLM provider `demo-claude`; the agent reaches Claude
  through the AI gateway with a platform-issued key, so no Anthropic key is in its settings.
- **Guardrails** on the model connection: PII Masking Regex (email, phone, ID numbers).
- **Traces**: every run, from the workflow's call down to each model and tool call. The Insights page links each
  promotion run to its trace (Agent run → Trace).
- **Cost**: the gateway prices every Claude call and caps each consumer's spending (`AGENT_BUDGET_USD` per hour in
  `.env`, default 1; calls over it get HTTP 429). Each run's tokens and cost are on its trace (the Tokens column,
  and `gen_ai.usage.cost_usd` on the run's span) and on the Insights page (Agent run → Model cost).
- **Evaluations**: monitor "Card offer runs" with Step Success Rate, Iteration Efficiency and Latency Performance.

Console: http://console.amp.localhost:8080 (admin / admin) → project `agentic-banking-platform` → the agent.

## Two ways to run the agent

Start with external: `./run.sh` needs only your Anthropic key. To run the agent on the platform later, add the hosted
settings below to `.env` and run `./run.sh` again.

| | External (default) | Hosted on the platform (optional) |
|---|---|---|
| Where the agent runs | The `agent` container in this POC's Docker | Agent Manager builds it from this repository (`agent/card_offer_agent`, its `Dockerfile`) and runs it |
| Its tools | The Context Engine and the department MCP servers, inside Docker | Through MCP proxies registered in Agent Manager |
| Exposed to the internet | Nothing | The MCP servers, through your ngrok tunnel (the department servers answer only the proxies) |
| In `.env` | Nothing more | `NGROK_AUTHTOKEN`, `NGROK_DOMAIN`; `GITHUB_TOKEN` while this repository is private |
| In Agent Manager | `card-offer-poc` (or `card-offer-agent`), an external agent | `card-offer-agent`, built from Git |

Hosted needs a tunnel because a hosted agent may reach private addresses only through Agent Manager's gateway, and
Agent Manager 1.0.0 accepts only public MCP upstreams. Its development branch adds MCP proxies for MCP servers
deployed in the platform itself; when a release has them, hosted can work without a tunnel.

For hosted:

| Setting | Why |
|---|---|
| `NGROK_AUTHTOKEN`, `NGROK_DOMAIN` | Your authtoken and free static domain from https://dashboard.ngrok.com. `setup.sh` runs the tunnel (the `mcp-tunnel` container): `/v1/mcp` goes to the Context Engine (which checks the agent's token); the department servers answer only requests carrying a random tunnel key that `setup.sh` sets on their proxies. ngrok's free plan allows one agent at a time. |
| `GITHUB_TOKEN` | While this repository is private: Agent Manager clones it to build the agent. A fine-grained token for this repository only, with Contents: Read-only. |

Agent Manager builds what is on GitHub: push agent changes to `main` first. `setup.sh` builds again only when `main`
has moved since the last build.

## How it is wired

| File | Does |
|---|---|
| `install.sh` | Installs Agent Manager 1.0.0 (k3d cluster `amp-local`, in the same Docker) with its quick-start image, or starts the existing cluster. |
| `setup.sh` | Through the Agent Manager API: the project, the LLM provider (your `.env` Anthropic key), the PII guardrail, the agent (external, or hosted with its MCP proxies and tunnel), the monitor, and the workflow's settings. Safe to run again. |
| `state/` | Git-ignored: the agent's and the workflow's keys, the tunnel's routing and key, the last build, and the cluster's node IP. |
| `docker-compose.agent-manager.yml` | Opens the engine and MCP ports to Agent Manager, points the workflow at the agent, and defines the tunnel. `.env` sets `COMPOSE_FILE` so every `docker compose` command includes it. |
| `../deploy/amp-llm/` | Relays the external agent's Claude calls to the gateway (the gateway reads the key from an `API-Key` header; the Anthropic connector sends `x-api-key`). |

Agent Manager needs memory: give Docker at least 14 GB (Colima: `colima start --memory 14`).
