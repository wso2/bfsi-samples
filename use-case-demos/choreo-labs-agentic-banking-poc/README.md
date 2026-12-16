# Production Readiness for Agentic Banking

AI agents are becoming increasingly capable, but bringing them into enterprise environments requires much more than building an intelligent agent. In banking, agents must operate across departmental boundaries, reason over enterprise data without exposing sensitive customer information, and interact with existing systems while keeping humans in control of critical decisions.

This requires an underlying platform that brings together enterprise context, integration, orchestration, security, and governance.

This proof of concept demonstrates how the Choreo Labs platform brings these capabilities together to build, deploy, and govern AI agents in an enterprise banking environment. It showcases an end-to-end implementation, running locally on your laptop, where an AI agent operates across multiple banking departments, executes durable business workflows, and makes customer-facing recommendations with human oversight.

![The Choreo Labs platform: Agent Builder, Agent Manager, AI Gateway, Agent ID, Context Engine and durable workflows](docs/images/platform.jpg)

| What a bank needs before an agent goes live | How this POC addresses it |
|---|---|
| Agent governance | Choreo Agent Manager gives every agent its own identity and API key, guardrails and a lifecycle. |
| End-to-end observability | Every agent run is traced and evaluated, with its tokens and cost. |
| Controlled model and tool access | The AI gateway carries every Claude call the agent makes, with guardrails and a spending cap per agent. |
| Access to the bank's context across departments | Choreo Context Engine connects curated departmental data and documents into one knowledge graph, alongside read-only departmental MCP servers. |
| Work that waits for customers and people | Durable workflows wait days for a customer's reply, survive restarts, record every step and include human approval steps. |
| Existing systems preserved, not replaced | Choreo Integrator wraps the bank's existing systems with secure APIs. |

The agent itself is built in Choreo Agent Builder, visually or in code: one artifact either way.

## Why It's Hard, and How We Tackle It

The data and the logic live in core banking, card and CRM systems built over decades, and none of them were built for AI. AI pilots sit beside the business, not inside it. And when Risk asks who approved this and where the customer data went, the pilot stops.

![Data and logic locked in the core, AI pilots beside the business, and Risk unable to sign it off](docs/images/why-its-hard.jpg)

The answer: wrap, don't replace. Choreo Integrator connects the existing systems through secure APIs and runs durable workflows. Context Intelligence gives agents the bank's context: the Context Engine turns each department's data into one knowledge graph, and each department's MCP server answers exact questions over its own data. The Choreo Agent Platform builds the agents in Agent Builder, then runs and governs them in Agent Manager. The core stays exactly as it is.

![Wrap, don't replace: Context Intelligence and Choreo Integrator wrap the existing systems; the Choreo Agent Platform calls in](docs/images/wrap-dont-replace.jpg)

What sets Choreo Labs apart:

![Integration first, durable workflows, governed agents, low-code or code, run anywhere](docs/images/what-sets-choreo-labs-apart.jpg)

## The Example: Card Promotions

Card promotions provide a practical example of how these capabilities work together.

<p align="center">
  <img src="docs/images/use-case-card-promotions.jpg" width="480" alt="The right shopper, the wrong card: Kavin shops at FreshLane every Saturday on a Nova Gold card and never hears about the Platinum-only offer">
</p>

Today a co-funded offer, such as 20% off at FreshLane every Saturday for Nova Platinum and Nova Infinite cards, goes to everyone who already holds those cards, whether they shop there or not. The customers who shop there every week on another card never hear about it.

A bank publishes a card promotion, and an AI agent identifies every cardholder who could benefit from the offer but cannot access it with their current card. The agent offers each eligible customer a free card upgrade and subsequently confirms the savings on an actual purchase. The entire solution operates on the bank's existing systems without replacing them.

- **Choreo Integrator** runs two durable workflows: one *insights* workflow per promotion and one *card upgrade* workflow per customer (offer → customer reply → bank approval → upgrade → saving confirmed).
- **Card Offer Agent** (built using Choreo Agent Builder) reads the promotion and the bank's policies, screens every cardholder, and identifies eligible customers, their potential savings, and the card upgrades that would make them eligible. Every proposal is validated through code.
- **Choreo Context Engine** connects curated data and documents from different departments into a unified knowledge graph that the agent can query through MCP.
- **Department MCP servers** (Cards, Marketing, Core Banking, and Lending) provide accurate, read-only answers based on each department's data.
- **Choreo Agent Manager** governs the agent. All Claude API calls go through its AI gateway, which applies PII guardrails, while every execution is traced and evaluated.
- **ICP console** provides visibility into the workflows, their human tasks, and the Context Engine. The `./run.sh` script fetches the console from [wso2/integration-control-plane](https://github.com/wso2/integration-control-plane) (using a pinned commit of its `context-engine-ui` branch, under `icp/console`) and starts it at https://localhost:3000 with a local sign-in backend (`icp/`). Node.js is required. To use your own checkout instead, set `ICP_CONSOLE_DIR=<path>`. Accept the self-signed certificates at https://localhost:3000 and https://localhost:9446, then click any sign-in button.

In this POC, the agent runs locally in Docker. The `./run.sh` script requires only an Anthropic API key to get started. Alternatively, you can configure Choreo Agent Manager to build and host the agent by adding a GitHub token and an ngrok tunnel configuration to `.env` (see [agent-manager/README.md](agent-manager/README.md)).

All data is synthetic, and all brands used in the POC are fictional. See [DATA.md](DATA.md).

## Quick Start

**Prerequisites:** Docker with 14 GB of memory (Docker Desktop or `colima start --memory 14`), Git, Node.js, and an Anthropic API key.

```bash
git clone https://github.com/wso2/bfsi-samples.git
cd bfsi-samples/use-case-demos/choreo-labs-agentic-banking-poc
./run.sh            # On the first run, creates .env. Add your ANTHROPIC_API_KEY and run it again.
```

The initial run installs Choreo Agent Manager in its own local cluster (approximately 15–20 minutes) in the background, while it builds all components and the Context Engine indexes the bank's data. The first run takes about 20–25 minutes on a fast network; it downloads several GB of images, so a slow network takes longer.

The `run.sh` script prints the relevant URLs once indexing is complete, allowing you to publish a promotion and start the workflow immediately. Subsequent runs take only a few minutes.

> **Note:** The first `./run.sh` fetches the Context Engine from `wso2-enterprise/integration-context-engine`, a private repository, at a pinned commit. You need access to that repository.

## Where Each UI Is

| UI | URL |
|---|---|
| Customer app (Kavin) | http://127.0.0.1:9090/app |
| Card Centre › Promotions | http://127.0.0.1:9090/marketing |
| Card Centre | http://127.0.0.1:9090/cards |
| Insights | http://127.0.0.1:9090/insights |
| Core Banking dashboard | http://127.0.0.1:9090/core |
| Lending dashboard | http://127.0.0.1:9090/lending |
| Durable workflows (Temporal UI) | http://127.0.0.1:8233 |
| Choreo Agent Manager (admin / admin) | http://console.amp.localhost:8080 → project `agentic-banking-platform` → Card Offer Agent |
| ICP console: workflows, human tasks, Context Engine | https://localhost:3000 (accept the certificates here and at https://localhost:9446) |

The URLs use `BASE_URI` from `.env`, which defaults to `http://127.0.0.1` (this machine only). To open the bank pages, the Temporal UI and the source-data API from another device on your network, set `BASE_URI` to this machine's address (for example `http://192.168.1.20`) and run `./run.sh` again. Those pages then listen on every interface with no sign-in, so do this only on a network you trust. Agent Manager and the ICP console stay on this machine.

`./stop.sh` stops all services while preserving the data. `./reset.sh` deletes all data, allowing the next `./run.sh` execution to start with a clean environment.

## Try It (Approximately 10 Minutes)

**Run the use case**

1. **Publish the promotion:** [Card Centre › Promotions › New promotion](http://127.0.0.1:9090/marketing). Select the FreshLane Market draft (20% off on Saturdays, only for Nova Platinum and Nova Infinite cards) and click **Publish**.

   <img src="docs/images/try-it/1-publish-promotion.jpg" width="720" alt="New promotion: the FreshLane Market draft">

2. **Watch the agent work:** [Insights](http://127.0.0.1:9090/insights). The promotion starts the insights workflow, which waits for the Context Engine to index it; the Card Offer Agent then screens every cardholder (1–2 minutes) and shortlists who can't get the offer with their card, what they'd save, and the card that fixes it.

   <img src="docs/images/try-it/2-insights-shortlist.jpg" width="720" alt="Insights: the agent shortlists the customers">

3. **Kavin gets the offer:** [Customer app](http://127.0.0.1:9090/app). Kavin accepts the free upgrade.

   <img src="docs/images/try-it/3-customer-offer.jpg" width="360" alt="Customer app: Kavin sees the offer">

4. **The bank approves:** [Card Centre › Approvals](http://127.0.0.1:9090/cards). Approve Kavin's upgrade; his card becomes Nova Platinum.

   <img src="docs/images/try-it/4-approve-upgrade.jpg" width="720" alt="Card Centre: approve the upgrade">

5. **The saving is confirmed:** back in the [customer app](http://127.0.0.1:9090/app), make a Saturday purchase at FreshLane. The workflow confirms the saving.

   <img src="docs/images/try-it/5-saving-confirmed.jpg" width="360" alt="Customer app: card upgraded, saving confirmed">

**See how the platform ran it**

6. **Every run is traced:** [Agent Manager › Traces](http://console.amp.localhost:8080/org/default/project/agentic-banking-platform/agents/card-offer-agent/environment/default/observability/traces) (admin / admin). Open the run: every model call and tool call is a span (the Context Engine and department MCP queries) with its inputs, outputs and timing. If the run isn't listed, widen the time range.

   <img src="docs/images/try-it/6-agent-manager-trace.jpg" width="720" alt="Agent Manager: the run trace">

7. **What each run cost:** on the same trace, the root span's *Attributes* carry the run's input and output tokens, model calls and cost in US dollars (`gen_ai.usage.*`); each model call's span shows its own tokens. The total is also on the [Insights](http://127.0.0.1:9090/insights) page as *Model cost* and *Tokens*. The AI gateway caps what the agent may spend per hour (`AGENT_BUDGET_USD` in `.env`).

   <img src="docs/images/try-it/7-run-cost.jpg" width="720" alt="Agent Manager: the run cost on the trace">

8. **Evaluators score each run:** [Agent Manager › Monitors](http://console.amp.localhost:8080/org/default/project/agentic-banking-platform/agents/card-offer-agent/environment/default/evaluation/monitor). The scores per run; the evaluators themselves are in the [evaluator catalog](http://console.amp.localhost:8080/org/default/evaluators).

   <img src="docs/images/try-it/8-evaluations.jpg" width="720" alt="Agent Manager: evaluations">

9. **Governance:** the agent's [identity](http://console.amp.localhost:8080/org/default/project/agentic-banking-platform/agents/card-offer-agent/agent-id), its [model and tools](http://console.amp.localhost:8080/org/default/project/agentic-banking-platform/agents/card-offer-agent/configure), and the AI gateway's [LLM provider](http://console.amp.localhost:8080/org/default/llm-providers) with its PII guardrail (*Demo Claude* › Guardrails).
10. **The bank's context:** [Context Engine › Graph](https://localhost:3000/organizations/dev-org/context-engines/local-engine/graph) to search one customer in the knowledge graph, [Playground](https://localhost:3000/organizations/dev-org/context-engines/local-engine/playground) to ask in plain words or get facts with evidence, and the [engine's sources](https://localhost:3000/organizations/dev-org/context-engines/local-engine) (each department's data).

   <img src="docs/images/try-it/9-context-engine-graph.jpg" width="720" alt="Context Engine: one customer in the knowledge graph">

   <img src="docs/images/try-it/10-context-engine-playground.jpg" width="720" alt="Context Engine: facts with evidence">

11. **The durable workflows:** [ICP › Workflows](https://localhost:3000/organizations/dev-org/projects/banking-demos/components/insight-workflows/workflows) lists the insights workflow and each customer's card upgrade workflow; open one to follow it step by step. [Human Tasks](https://localhost:3000/organizations/dev-org/projects/banking-demos/components/insight-workflows/human-tasks) shows the approvals. Every step is also in the [Temporal UI](http://127.0.0.1:8233).

   <img src="docs/images/try-it/11-icp-insights-workflow.jpg" width="360" alt="ICP: the insights workflow">


## What Runs

| Service | Description |
|---|---|
| `agent`, `amp-llm` | The Card Offer Agent (`agent/card_offer_agent`, an Agent Builder project) and its connection to Claude through Agent Manager's AI gateway. |
| `workflows` | The insights and card upgrade workflows, along with the bank's web applications (`:9090`). |
| `engine`, `engine-db`, `engine-sync`, `cdc-*` | The Choreo Context Engine (built from `context-engine/`), its database, the source configuration, and one change-feed connector per department. |
| `mcp` | The department MCP servers, which expose the curated data. |
| `pipeline`, `curated-db` | Raw source APIs, the raw-to-curated data pipeline, and the curated department databases. |
| `bank` | The mock bank's systems. |
| `temporal` | The Temporal development server, which runs the durable workflows. |

## Repository Structure

```text
agent/card_offer_agent/   The Card Offer Agent (Ballerina, Agent Builder)
workflows/                The two workflows, their services, and the web pages (Ballerina)
bank/                     The mock bank (Ballerina) and its population generator
data/                     Raw source generator, curation pipeline, database schema, MCP servers, and engine documents
context-engine/           Choreo Context Engine (fetched by run.sh at a pinned commit; not committed)
deploy/                   Container images, configuration templates, and engine setup scripts
agent-manager/            Agent deployment through Choreo Agent Manager (traces, guardrails, evaluations)
```

## Known Limitations

This is a demo, not a production deployment. It runs on your machine with no sign-in.

- **No authentication on the demo pages and their API.** Approvals and customer replies take their role and user from the request, so anyone who can reach port 9090 can act as the card officer or as any customer. The staff pages also turn pseudonyms back into names (`/api/customers/names`) so people can follow the story. Keep `BASE_URI` on `127.0.0.1`, or open it only on a network you trust.
- **The department MCP servers** accept unauthenticated requests inside the Docker network. The Context Engine checks the agent's token. The agent's Agent Manager identity (OAuth2 client) isn't used for its tool calls yet.
- **Some state lives in the `workflows` service's memory:** the Insights case list, the campaign rows and the token map that turns pseudonyms back into customers. The workflows themselves are durable in Temporal, but after a restart of the `workflows` container, workflows still running can't resolve their customer tokens. Publish the promotion again after a restart.
- **Hosted mode:** when Agent Manager hosts the agent, its gateway can close a request after about 30 seconds, while a promotion run takes about a minute. The default local mode calls the agent directly and isn't affected.
