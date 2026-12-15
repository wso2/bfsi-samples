#!/usr/bin/env bash
# Connects the Card Offer Agent to Choreo Agent Manager, in one of two modes:
#
#   external (default)  the agent runs in this POC's Docker (the `agent` container) and is registered in Agent
#                       Manager as an external agent: its Claude calls go through the AI gateway, its runs are traced
#                       and evaluated. It reaches the Context Engine and the MCP servers inside Docker: nothing is
#                       exposed, no extra accounts.
#   hosted              with NGROK_AUTHTOKEN and NGROK_DOMAIN (or MCP_PUBLIC_URL) in .env: Agent Manager builds the
#                       agent from this repository (agent/card_offer_agent, its Dockerfile) and hosts it. A hosted
#                       agent reaches tools only through Agent Manager's MCP proxies, which accept only public
#                       upstreams, so an ngrok tunnel serves the MCP servers; the department servers answer only the
#                       proxies (a tunnel key). A private repository also needs GITHUB_TOKEN.
#
# Both: an Anthropic provider (demo-claude) holds the real Claude key, with the PII Masking guardrail; a monitor
# evaluates every run; each run is one trace, rooted at the workflow's call and linked from the Insights page.
#
#   ./agent-manager/setup.sh        # after ./agent-manager/install.sh; ./run.sh runs both
#
# Writes agent-manager/state/agent.env (external) and workflows.env (git-ignored). Idempotent. Nothing secret is
# printed. Needs curl, jq and git.
set -euo pipefail
cd "$(dirname "$0")/.."

API="${AMP_API:-http://api.amp.localhost:8080/api/v1}"
THUNDER="${AMP_THUNDER:-http://thunder.amp.localhost:8080}"
CONSOLE="${AMP_CONSOLE:-http://console.amp.localhost:8080}"
ORG=default
ENV=default
PROJECT="${AMP_PROJECT:-agentic-banking-platform}"
AGENT=card-offer-agent
PROVIDER=demo-claude
MODEL=claude-haiku-5-5

WORK="$(mktemp -d)"; chmod 700 "$WORK"; trap 'rm -rf "$WORK"' EXIT
log() { printf '\033[0;34m[agent-manager]\033[0m %s\n' "$*"; }
die() { printf '\033[0;31m[agent-manager] %s\033[0m\n' "$*" >&2; exit 1; }
# api METHOD PATH [BODY_FILE]: the response body goes to $WORK/resp; prints the HTTP status.
api() {
  local method="$1" path="$2" body="${3:-}"
  if [[ -n "$body" ]]; then
    curl -sS -o "$WORK/resp" -w '%{http_code}' -X "$method" -H "Authorization: Bearer $TOKEN" \
      -H 'Content-Type: application/json' --data-binary "@$body" "$API$path"
  else
    curl -sS -o "$WORK/resp" -w '%{http_code}' -X "$method" -H "Authorization: Bearer $TOKEN" "$API$path"
  fi
}
field() { jq -r "$1 // empty" "$WORK/resp"; }
fail() { die "$2 failed (HTTP $1): $(head -c 400 "$WORK/resp")"; }

for tool in curl jq docker git; do command -v "$tool" >/dev/null || die "$tool is required"; done
[[ -f .env ]] || die "no .env: run ./run.sh first"
envval() { sed -n "s/^$1=//p" .env | head -1 | tr -d '"\r'; }
REPO_URL=$(git remote get-url origin | sed -E 's#^git@github.com:#https://github.com/#; s#\.git$##')
BRANCH="${AGENT_GIT_BRANCH:-main}"
APP_PATH="/$(git rev-parse --show-prefix)agent/card_offer_agent"   # the POC may sit in a subfolder of its repository
NGROK_AUTHTOKEN="${NGROK_AUTHTOKEN:-$(envval NGROK_AUTHTOKEN)}"
NGROK_DOMAIN="${NGROK_DOMAIN:-$(envval NGROK_DOMAIN)}"
MCP_PUBLIC_URL="${MCP_PUBLIC_URL:-$(envval MCP_PUBLIC_URL)}"
MODE=external
[[ -n "$MCP_PUBLIC_URL" || ( -n "$NGROK_AUTHTOKEN" && -n "$NGROK_DOMAIN" ) ]] && MODE=hosted

# ── Admin token: the platform API client's client credentials ──
SCOPES="amp:environment:read amp:gateway:read amp:project:read amp:project:create
amp:llm-provider-template:read amp:llm-provider:create amp:llm-provider:read amp:llm-provider:update
amp:llm-provider:deploy amp:llm-provider:api-key-manage amp:llm-provider:configure-guardrail
amp:agent:create amp:agent:read amp:agent:update amp:agent:api-key-manage amp:agent:token-manage
amp:agent-identity:read amp:llm-proxy:read
amp:evaluator:read amp:monitor:read amp:monitor:create amp:monitor:update
amp:git-secret:read amp:git-secret:create amp:git-secret:delete amp:mcp-server:read amp:mcp-server:update
amp:agent:build amp:agent:env-non-production amp:observability:build-log-read"
# The platform API client. These defaults are the ones every local quick-start install ships with.
AMP_CLIENT_ID="${AMP_CLIENT_ID:-amp-api-client}"
AMP_CLIENT_SECRET="${AMP_CLIENT_SECRET:-amp-api-client-secret}"
TOKEN="$(curl -sS -u "$AMP_CLIENT_ID:$AMP_CLIENT_SECRET" -d grant_type=client_credentials \
  --data-urlencode "scope=$(echo $SCOPES)" "$THUNDER/oauth2/token" | jq -r '.access_token // empty')"
[[ -n "$TOKEN" ]] || die "could not get a token from $THUNDER: is Agent Manager running? (./agent-manager/install.sh)"

# ── Gateway and environment ──
status=$(api GET "/orgs/$ORG/gateways"); [[ $status == 200 ]] || fail "$status" "listing gateways"
GATEWAY_ID=$(field '[.gateways[] | select(.gatewayType == "BOTH" or .gatewayType == "EGRESS")][0].uuid')
VHOST=$(field '[.gateways[] | select(.gatewayType == "BOTH" or .gatewayType == "EGRESS")][0].vhost')
[[ -n "$GATEWAY_ID" && -n "$VHOST" ]] || die "no gateway registered in Agent Manager"
log "gateway $VHOST"

# ── The agent's project ──
status=$(api GET "/orgs/$ORG/projects?limit=100"); [[ $status == 200 ]] || fail "$status" "listing projects"
if ! jq -e --arg p "$PROJECT" '.. | objects | select(.name? == $p)' "$WORK/resp" >/dev/null; then
  jq -n --arg name "$PROJECT" '{name: $name, displayName: "Agentic banking platform", deploymentPipeline: "default",
    description: "Horizon Bank card promotions: the Card Offer Agent finds who would benefit and the card that unlocks it"}' > "$WORK/body"
  status=$(api POST "/orgs/$ORG/projects" "$WORK/body"); [[ $status == 20? ]] || fail "$status" "creating project $PROJECT"
  log "project $PROJECT created"
fi

# ── AI gateway: the Anthropic provider holds the real key ──
status=$(api GET "/orgs/$ORG/llm-providers/$PROVIDER")
if [[ $status == 200 ]]; then
  PROVIDER_UUID=$(field .uuid)
  log "LLM provider $PROVIDER exists"
elif [[ $status == 404 ]]; then
  # The key goes from .env into a private temp file and on to Agent Manager; it is never printed.
  sed -n 's/^ANTHROPIC_API_KEY=//p' .env | head -1 | tr -d '"\r' > "$WORK/key"
  [[ -s "$WORK/key" ]] || die "no ANTHROPIC_API_KEY in .env"
  jq -n --rawfile key "$WORK/key" --arg id "$PROVIDER" --arg gw "$GATEWAY_ID" --arg model "$MODEL" '{
    id: $id, name: "Demo Claude", version: "v1.0", context: ("/" + $id), template: "anthropic",
    description: "Claude for the Card Offer Agent. The agent has its own gateway key; the Anthropic key stays here.",
    upstream: {main: {url: "https://api.anthropic.com", auth: {type: "api-key", header: "x-api-key", value: ($key | rtrimstr("\n"))}}},
    resilience: {timeout: "300s", idleTimeout: "300s"},
    accessControl: {mode: "allow_all", exceptions: []},
    security: {enabled: true, apiKey: {enabled: true, key: "x-api-key", in: "header"}},
    modelProviders: [{id: "anthropic", name: "Anthropic", models: [{id: $model, name: "Claude Haiku"}]}],
    gateways: [$gw]}' > "$WORK/body"
  rm -f "$WORK/key"
  status=$(api POST "/orgs/$ORG/llm-providers" "$WORK/body"); rm -f "$WORK/body"
  [[ $status == 20? ]] || fail "$status" "creating the LLM provider $PROVIDER"
  PROVIDER_UUID=$(field .uuid)
  log "LLM provider $PROVIDER created"
else fail "$status" "reading the LLM provider $PROVIDER"; fi
deployed=""
for _ in $(seq 1 60); do
  api GET "/orgs/$ORG/llm-providers/$PROVIDER_UUID/deployments" >/dev/null
  deployed=$(jq -r --arg gw "$GATEWAY_ID" '[.[]? | select(.gatewayId == $gw and .status == "DEPLOYED")][0].deploymentId // empty' "$WORK/resp")
  [[ -n "$deployed" ]] && break; sleep 3
done
[[ -n "$deployed" ]] || die "the LLM provider $PROVIDER is not deployed to the gateway"

# Guardrail: PII Masking Regex on the provider (emails, phone numbers, national ID numbers), once.
status=$(api GET "/orgs/$ORG/llm-providers/$PROVIDER"); [[ $status == 200 ]] || fail "$status" "reading $PROVIDER"
cp "$WORK/resp" "$WORK/provider"
if ! jq -e '[.policies[]? | select(.name == "pii-masking-regex")] | length > 0' "$WORK/provider" >/dev/null; then
  api GET "/orgs/$ORG/llm-providers/policies?providerId=$PROVIDER" >/dev/null
  version=$(jq -r '[(.policies // .list // .)[]? | select(.name == "pii-masking-regex")][0].version // empty' "$WORK/resp")
  if [[ -n "$version" ]]; then
    jq -n --arg v "$version" '{name: "pii-masking-regex", version: $v, paths: [{path: "/*", methods: ["*"], params: {
      jsonPath: "", redactPII: true, customPIIEntities: [
        {piiEntity: "EMAIL", piiRegex: "[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\\.[A-Za-z]{2,}"},
        {piiEntity: "PHONE", piiRegex: "\\+94\\s?\\d{2}\\s?\\d{3}\\s?\\d{4}"},
        {piiEntity: "NIC",   piiRegex: "\\b\\d{12}\\b|\\b\\d{9}[VvXx]\\b"}]}}]}' > "$WORK/policy"
    jq --slurpfile p "$WORK/policy" --arg gw "$GATEWAY_ID" 'del(.upstream, .uuid, .status, .createdAt, .updatedAt, .deployments)
      | .gateways = [$gw] | .policies = ((.policies // []) + $p)' "$WORK/provider" > "$WORK/body"
    status=$(api PUT "/orgs/$ORG/llm-providers/$PROVIDER_UUID" "$WORK/body")
    [[ $status == 20? ]] && log "guardrail PII Masking on $PROVIDER" || log "WARNING: could not add the PII guardrail (HTTP $status)"
  else
    log "WARNING: the gateway does not offer pii-masking-regex: no guardrail"
  fi
fi

# Cost: the gateway prices every Claude call (llm-cost) and caps what each consumer, such as the agent, may spend
# (llm-cost-based-ratelimit, AGENT_BUDGET_USD per hour, default 1); calls over the cap get HTTP 429. The cap must come
# before llm-cost: response policies run in reverse order, so llm-cost sets the cost before the cap counts it.
BUDGET="${AGENT_BUDGET_USD:-$(envval AGENT_BUDGET_USD)}"; BUDGET="${BUDGET:-1}"
status=$(api GET "/orgs/$ORG/llm-providers/$PROVIDER"); [[ $status == 200 ]] || fail "$status" "reading $PROVIDER"
cp "$WORK/resp" "$WORK/provider"
if ! jq -e '[.policies[]? | select(.name == "llm-cost")] | length > 0' "$WORK/provider" >/dev/null; then
  api GET "/orgs/$ORG/llm-providers/policies?providerId=$PROVIDER" >/dev/null
  cost_v=$(jq -r '[(.policies // .list // .)[]? | select(.name == "llm-cost")][0].version // empty' "$WORK/resp")
  cap_v=$(jq -r '[(.policies // .list // .)[]? | select(.name == "llm-cost-based-ratelimit")][0].version // empty' "$WORK/resp")
  if [[ -n "$cost_v" && -n "$cap_v" ]]; then
    jq -n --arg cv "$cost_v" --arg rv "$cap_v" --argjson amt "$BUDGET" '[
      {name: "llm-cost-based-ratelimit", version: $rv, paths: [{path: "/*", methods: ["*"],
        params: {consumerBased: true, budgetLimits: [{amount: $amt, duration: "1h"}]}}]},
      {name: "llm-cost", version: $cv, paths: [{path: "/*", methods: ["*"], params: {}}]}]' > "$WORK/policy"
    jq --slurpfile p "$WORK/policy" --arg gw "$GATEWAY_ID" 'del(.upstream, .uuid, .status, .createdAt, .updatedAt, .deployments)
      | .gateways = [$gw] | .policies = ([(.policies // [])[] | select(.name != "llm-cost-based-ratelimit")] + $p[0])' \
      "$WORK/provider" > "$WORK/body"
    status=$(api PUT "/orgs/$ORG/llm-providers/$PROVIDER_UUID" "$WORK/body")
    [[ $status == 20? ]] && log "cost tracking and a \$$BUDGET/hour budget per consumer on $PROVIDER" \
      || log "WARNING: could not add the cost policies (HTTP $status)"
  else
    log "WARNING: the gateway does not offer llm-cost: no cost tracking"
  fi
fi
# The gateway's price list has no Claude Haiku 5.5 yet: add it (USD per token, prompts up to 100K tokens). The gateway
# mounts the list with subPath, so it reads the change only after a restart.
PRICING=api-platform-default-default-gw-gateway-llm-pricing
k() { docker exec k3d-amp-local-server-0 kubectl -n default-default "$@"; }
if k get configmap "$PRICING" -o json > "$WORK/pricing" 2>/dev/null \
    && ! jq -e --arg m "$MODEL" '.data["model_prices.json"] | fromjson | has($m)' "$WORK/pricing" >/dev/null; then
  jq --arg m "$MODEL" '.data["model_prices.json"] |= (fromjson | .[$m] = {input_cost_per_token: 1E-7, output_cost_per_token: 5E-7,
      max_input_tokens: 1000000, max_output_tokens: 128000, max_tokens: 128000, provider: "anthropic"} | tojson)
    | del(.metadata.resourceVersion, .metadata.uid, .metadata.creationTimestamp, .metadata.managedFields)' "$WORK/pricing" > "$WORK/pricing2"
  docker exec -i k3d-amp-local-server-0 kubectl -n default-default apply -f - < "$WORK/pricing2" >/dev/null \
    && k rollout restart deployment/api-platform-default-default-gw-gateway-gateway-runtime >/dev/null \
    && k rollout status deployment/api-platform-default-default-gw-gateway-gateway-runtime --timeout=180s >/dev/null \
    && log "price of $MODEL added to the gateway" || log "WARNING: could not add $MODEL to the gateway's prices"
fi

# The route in front of the gateway caps requests at 30 s (Agent Manager 1.0.0); the agent's Claude calls can take
# longer. Raise it on the route (Helm does not reconcile it back).
ROUTE=$(docker exec k3d-amp-local-server-0 kubectl get httproute -n openchoreo-data-plane -o json 2>/dev/null \
  | jq -r --arg host "${VHOST#http://}" '[.items[] | select((.spec.hostnames // []) | index($host | sub(":[0-9]+$"; "")))][0].metadata.name // empty')
if [[ -n "$ROUTE" ]]; then
  docker exec k3d-amp-local-server-0 kubectl patch httproute "$ROUTE" -n openchoreo-data-plane --type=json \
    -p '[{"op":"replace","path":"/spec/rules/0/timeouts/request","value":"300s"}]' >/dev/null && log "gateway request timeout 300 s"
fi

if [[ $MODE == hosted ]]; then
  # ── MCP servers: a public tunnel (Agent Manager refuses private upstreams) and one MCP proxy per server ──
TUNNEL_KEY=""
if [[ -n "$NGROK_AUTHTOKEN" && -n "$NGROK_DOMAIN" ]]; then
  mkdir -p agent-manager/state
  [[ -s agent-manager/state/mcp-tunnel-key ]] || { (umask 077; openssl rand -hex 24 > agent-manager/state/mcp-tunnel-key); }
  TUNNEL_KEY=$(tr -d '\n' < agent-manager/state/mcp-tunnel-key)
  # One public endpoint routes by path to two internal ones (the free plan has one domain). The department
  # servers need the tunnel key; the Context Engine checks the agent's own token.
  cat > "$WORK/ngrok.yml" <<EOF
version: 3
endpoints:
  - name: mcp-public
    url: https://${NGROK_DOMAIN}
    traffic_policy:
      on_http_request:
        - expressions:
            - "req.url.path in ['/cards-mcp/mcp', '/marketing-mcp/mcp', '/core-banking-mcp/mcp', '/lending-mcp/mcp'] && (!('x-mcp-tunnel-key' in req.headers) || req.headers['x-mcp-tunnel-key'][0] != '${TUNNEL_KEY}')"
          actions:
            - type: custom-response
              config: {status_code: 401, content: unauthorized}
        - expressions:
            - "req.url.path in ['/cards-mcp/mcp', '/marketing-mcp/mcp', '/core-banking-mcp/mcp', '/lending-mcp/mcp']"
          actions:
            - type: forward-internal
              config: {url: "https://bank-mcp.internal"}
        - expressions:
            - "req.url.path == '/v1/mcp'"
          actions:
            - type: forward-internal
              config: {url: "https://context-engine-mcp.internal"}
        - actions:
            - type: custom-response
              config: {status_code: 404, content: not found}
  - name: bank-mcp
    url: https://bank-mcp.internal
    upstream: {url: "http://mcp:8098"}
  - name: context-engine-mcp
    url: https://context-engine-mcp.internal
    upstream: {url: "http://engine:18001"}
EOF
  if ! cmp -s "$WORK/ngrok.yml" agent-manager/state/ngrok.yml; then
    cp "$WORK/ngrok.yml" agent-manager/state/ngrok.yml; chmod 644 agent-manager/state/ngrok.yml
    recreate=--force-recreate
  fi
  docker compose --profile tunnel up -d ${recreate:-} mcp-tunnel >/dev/null 2>&1 || die "could not start the MCP tunnel (docker compose --profile tunnel logs mcp-tunnel)"
  MCP_PUBLIC_URL="https://$NGROK_DOMAIN"
  probe='{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26","capabilities":{},"clientInfo":{"name":"setup","version":"1"}}}'
  for _ in $(seq 1 30); do
    code=$(curl -s -o /dev/null -m 10 -w '%{http_code}' -X POST "$MCP_PUBLIC_URL/cards-mcp/mcp" -H "x-mcp-tunnel-key: $TUNNEL_KEY" \
      -H 'Content-Type: application/json' -H 'Accept: application/json, text/event-stream' -d "$probe" || true)
    [[ $code == 200 ]] && break; sleep 2
  done
  [[ $code == 200 ]] || die "the MCP tunnel does not answer at $MCP_PUBLIC_URL (HTTP $code): docker compose --profile tunnel logs mcp-tunnel"
  nokey=$(curl -s -o /dev/null -m 10 -w '%{http_code}' -X POST "$MCP_PUBLIC_URL/cards-mcp/mcp" -d '{}' || true)
  log "MCP tunnel $MCP_PUBLIC_URL (without the key: HTTP $nokey)"
fi

docker compose exec -T engine-sync sh -c '. /state/tokens.env; printf %s "$AGENT_TOKEN"' > "$WORK/engine-token" 2>/dev/null || true
[[ -s "$WORK/engine-token" ]] || die "no Context Engine agent token (docker compose exec engine-sync cat /state/tokens.env)"
api GET "/orgs/$ORG/environments" >/dev/null
ENV_UUID=$(jq -r --arg e "$ENV" '[.. | objects | select(.name? == $e and (has("uuid") or has("id")))][0] | (.uuid // .id)' "$WORK/resp")
for spec in "context-engine-mcp|Context Engine MCP|/v1/mcp" "cards-dept-mcp|Cards Dept MCP|/cards-mcp/mcp" \
            "marketing-dept-mcp|Marketing Dept MCP|/marketing-mcp/mcp" "core-banking-dept-mcp|Core Banking Dept MCP|/core-banking-mcp/mcp" \
            "lending-dept-mcp|Lending Dept MCP|/lending-mcp/mcp"; do
  IFS='|' read -r proxy title path <<<"$spec"
  # How the proxy authenticates to the server: the engine's agent token, or the tunnel key.
  if [[ $proxy == context-engine-mcp ]]; then
    jq -n --rawfile t "$WORK/engine-token" '{type: "api-key", header: "Authorization", value: ("Bearer " + $t)}' > "$WORK/auth"
  elif [[ -n "$TUNNEL_KEY" ]]; then
    jq -n --arg k "$TUNNEL_KEY" '{type: "api-key", header: "x-mcp-tunnel-key", value: $k}' > "$WORK/auth"
  else
    echo '{"type": "none"}' > "$WORK/auth"
  fi
  status=$(api GET "/orgs/$ORG/mcp-proxies/$proxy")
  if [[ $status == 200 ]]; then
    jq --slurpfile a "$WORK/auth" 'del(.createdAt, .createdBy, .updatedAt, .updatedBy) | .endpoints[0].upstream.main.auth = $a[0]' "$WORK/resp" > "$WORK/body"
    [[ -n "$MCP_PUBLIC_URL" ]] && jq --arg u "${MCP_PUBLIC_URL%/}$path" '.endpoints[0].upstream.main.url = $u' "$WORK/body" > "$WORK/b2" && mv "$WORK/b2" "$WORK/body"
    status=$(api PUT "/orgs/$ORG/mcp-proxies/$proxy" "$WORK/body")
    [[ $status == 20? ]] || fail "$status" "updating the MCP proxy $proxy"
  else
    [[ -n "$MCP_PUBLIC_URL" ]] || die "MCP proxy $proxy is not registered: set NGROK_AUTHTOKEN and NGROK_DOMAIN (or MCP_PUBLIC_URL) in .env"
    # New proxy: its tools come from the server itself.
    jq -n --arg u "${MCP_PUBLIC_URL%/}$path" --slurpfile a "$WORK/auth" '{url: $u, auth: $a[0]}' > "$WORK/body"
    status=$(api POST "/orgs/$ORG/mcp-proxies/fetch-server-info" "$WORK/body"); [[ $status == 200 ]] || fail "$status" "reading the tools of $proxy"
    cp "$WORK/resp" "$WORK/info"
    jq -n --arg id "$proxy" --arg n "$title" --arg u "${MCP_PUBLIC_URL%/}$path" --arg env "$ENV_UUID" --slurpfile a "$WORK/auth" --slurpfile i "$WORK/info" '{
      id: $id, name: $n, version: "1.0.0", context: ("/default/" + $id), inCatalog: true,
      mcpSpecVersion: ($i[0].mcpSpecVersion // $i[0].protocolVersion // "2025-06-18"),
      endpoints: [{id: ($id + "-endpoint"), name: ($n + " Endpoint"), upstream: {main: {url: $u, auth: $a[0]}},
        capabilities: ($i[0].capabilities // {tools: ($i[0].tools // [])}), security: {enabled: false},
        environments: [{environmentUuid: $env}]}]}' > "$WORK/body"
    status=$(api POST "/orgs/$ORG/mcp-proxies" "$WORK/body"); [[ $status == 20? ]] || fail "$status" "registering the MCP proxy $proxy"
    log "MCP proxy $proxy registered"
  fi
  rm -f "$WORK/body" "$WORK/auth"
done
log "MCP proxies: ${MCP_PUBLIC_URL:-(upstreams unchanged)}"

# ── Git credential: GITHUB_TOKEN from .env, for a private repository (replaced on every run: a rotated token takes
#    effect). A public repository needs none. ──
SECRET=""
if [[ -n "$(envval GITHUB_TOKEN)" ]]; then
  SECRET=choreo-labs-banking-poc
  api DELETE "/orgs/$ORG/git-secrets/$SECRET" >/dev/null || true
  envval GITHUB_TOKEN > "$WORK/gh"
  jq -n --rawfile p "$WORK/gh" --arg n "$SECRET" '{name: $n, type: "basic-auth", credentials: {username: "x-access-token", password: ($p | rtrimstr("\n"))}}' > "$WORK/body"
  rm -f "$WORK/gh"
  status=$(api POST "/orgs/$ORG/git-secrets" "$WORK/body"); rm -f "$WORK/body"
  [[ $status == 20? ]] || fail "$status" "registering the git credential"
  log "git credential $SECRET"
fi

# ── The agent: hosted on the platform, built from Git with its Dockerfile, as a custom API ──
REPO=$(jq -n --arg u "$REPO_URL" --arg b "$BRANCH" --arg p "$APP_PATH" --arg s "$SECRET" '{url: $u, branch: $b, appPath: $p, secretRef: (if $s == "" then null else $s end)}')
BUILD='{"type": "docker", "docker": {"dockerfilePath": "/Dockerfile"}}'
IFACE='{"type": "HTTP", "port": 9090, "basePath": "/", "schema": {"path": "/service_openapi.yaml"}}'
ATYPE='{"type": "agent-api", "subType": "custom-api"}'
base="/orgs/$ORG/projects/$PROJECT/agents/$AGENT"
status=$(api GET "$base")
if [[ $status == 404 ]]; then
  jq -n --arg n "$AGENT" --argjson r "$REPO" --argjson b "$BUILD" --argjson i "$IFACE" --argjson t "$ATYPE" '{name: $n, displayName: "Card Offer Agent",
    description: "Finds the customers a new card promotion fits, with the Context Engine and each department'"'"'s MCP server.",
    provisioning: {type: "internal", repository: $r}, agentType: $t, build: $b, inputInterface: $i,
    configurations: {enableAutoInstrumentation: true}}' > "$WORK/body"
  status=$(api POST "/orgs/$ORG/projects/$PROJECT/agents" "$WORK/body"); [[ $status == 20? ]] || fail "$status" "creating $AGENT"
  log "agent $AGENT created"
elif [[ $status == 200 ]]; then
  [[ "$(field .provisioning.type)" == internal ]] || die "$AGENT exists in $PROJECT as an external agent: delete it in Agent Manager first"
  if [[ "$(field .provisioning.repository.url)|$(field .provisioning.repository.branch)|$(field .provisioning.repository.appPath)|$(field .provisioning.repository.secretRef)" != "$REPO_URL|$BRANCH|$APP_PATH|$SECRET" ]]; then
    jq -n --argjson r "$REPO" --argjson b "$BUILD" --argjson i "$IFACE" --argjson t "$ATYPE" \
      '{provisioning: {type: "internal", repository: $r}, agentType: $t, build: $b, inputInterface: $i}' > "$WORK/body"
    status=$(api PUT "$base/build-parameters" "$WORK/body"); [[ $status == 20? ]] || fail "$status" "pointing $AGENT at $REPO_URL"
    log "agent $AGENT now builds from $REPO_URL ($BRANCH) $APP_PATH"
  fi
else fail "$status" "reading $AGENT"; fi

# Its model: Claude through the gateway, under the names the agent reads (DEMO_CLAUDE_URL, DEMO_CLAUDE_API_KEY).
status=$(api GET "$base/model-configs"); [[ $status == 200 ]] || fail "$status" "listing $AGENT's model configurations"
if [[ -z "$(field '[.configs[]? | select(.type == "llm")][0].uuid')" ]]; then
  jq -n --arg env "$ENV" --arg p "$PROVIDER" '{name: "claude", description: "Claude for the Card Offer Agent, through the AI gateway",
    type: "llm", envMappings: {($env): {providerName: $p, configuration: {policies: []}}},
    environmentVariables: [{key: "url", name: "DEMO_CLAUDE_URL"}, {key: "apikey", name: "DEMO_CLAUDE_API_KEY"}]}' > "$WORK/body"
  status=$(api POST "$base/model-configs" "$WORK/body"); [[ $status == 20? ]] || fail "$status" "creating $AGENT's model configuration"
  log "model configuration created"
fi
# Its tools: the five MCP proxies, under the names in agent/card_offer_agent/.wso2/agent-manager.yaml.
status=$(api GET "$base/mcp-configs"); [[ $status == 200 ]] || fail "$status" "listing $AGENT's MCP configurations"
cp "$WORK/resp" "$WORK/mcp-configs"
have=""; for id in $(jq -r '.configs[]?.uuid' "$WORK/mcp-configs"); do api GET "$base/mcp-configs/$id" >/dev/null; have+=" $(field ".envMappings.\"$ENV\".configuration.proxyId")"; done
for pair in context-engine-mcp:CONTEXT_ENGINE_MCP_MCP_URL cards-dept-mcp:CARDS_DEPT_MCP_MCP_URL marketing-dept-mcp:MARKETING_DEPT_MCP_MCP_URL \
            core-banking-dept-mcp:CORE_BANKING_DEPT_MCP_MCP_URL lending-dept-mcp:LENDING_DEPT_MCP_MCP_URL; do
  proxy=${pair%%:*}; var=${pair#*:}
  [[ " $have " == *" $proxy "* ]] && continue
  jq -n --arg env "$ENV" --arg p "$proxy" --arg v "$var" '{name: $p, type: "mcp", envMappings: {($env): {proxyId: $p, configuration: {policies: []}}},
    environmentVariables: [{key: "url", name: $v}]}' > "$WORK/body"
  status=$(api POST "$base/mcp-configs" "$WORK/body"); [[ $status == 20? ]] || fail "$status" "adding the tool $proxy"
  log "tool $proxy added"
done

# ── Build: when the branch has moved since the last build ──
HEAD_SHA=$(git ls-remote "$REPO_URL" "refs/heads/$BRANCH" 2>/dev/null | cut -f1)
[[ -n "$HEAD_SHA" ]] || HEAD_SHA=$(git rev-parse "origin/$BRANCH")
mkdir -p agent-manager/state
LAST=$(cat agent-manager/state/agent-build 2>/dev/null || true)
api GET "$base/builds" >/dev/null
IMAGE=$(jq -r '[.builds[]? | select(.status == "Completed")][0].imageId // empty' "$WORK/resp")
if [[ "$LAST" != "$HEAD_SHA "* || -z "$IMAGE" ]]; then
  status=$(api POST "$base/builds?commitId=$HEAD_SHA"); [[ $status == 20? ]] || fail "$status" "starting a build"
  BUILD_NAME=$(field .buildName)
  log "building $AGENT from $BRANCH (${HEAD_SHA:0:7}): a few minutes"
  for _ in $(seq 1 180); do
    api GET "$base/builds/$BUILD_NAME" >/dev/null; state=$(field .status)
    [[ $state == Completed || $state == Failed ]] && break; sleep 10
  done
  [[ $state == Completed ]] || die "the build ended as ${state:-unknown}: see Agent Manager → $AGENT → Builds"
  IMAGE=$(field .imageId)
  echo "$HEAD_SHA $IMAGE" > agent-manager/state/agent-build
  log "built $IMAGE"
else
  IMAGE=${LAST#* }
fi

# ── Deploy: when the image is not the one running; the gateway waits up to 300 s for an answer (a run: 1-2 minutes) ──
jq -n --arg env "$ENV" '{environmentName: $env, enableAutoInstrumentation: true, enableApiKeySecurity: true, resilienceTimeoutSeconds: 300}' > "$WORK/body"
status=$(api PUT "$base/deploy-settings" "$WORK/body"); [[ $status == 20? ]] || fail "$status" "setting $AGENT's deploy settings"
api GET "$base/deployments" >/dev/null
if [[ "$(field ".\"$ENV\".imageId")" != "$IMAGE" || "$(field ".\"$ENV\".status" | tr A-Z a-z)" == failed ]]; then
  jq -n --arg i "$IMAGE" '{imageId: $i, enableAutoInstrumentation: true, enableApiKeySecurity: true}' > "$WORK/body"
  status=$(api POST "$base/deployments" "$WORK/body"); [[ $status == 20? ]] || fail "$status" "deploying $AGENT"
  log "deploying $AGENT"
fi
for _ in $(seq 1 60); do
  api GET "$base/deployments" >/dev/null; state=$(field ".\"$ENV\".status" | tr A-Z a-z)
  [[ $state == active || $state == deployed || $state == running || $state == failed ]] && break; sleep 5
done   # still in progress after 5 minutes: the endpoint is known, the pod comes up on its own
[[ $state == failed ]] && die "$AGENT did not start: see Agent Manager → $AGENT → Runtime logs"
rm -f "$WORK/engine-token"
api GET "$base/deployments" >/dev/null
ENDPOINT=$(field "[.\"$ENV\".endpoints[]? | select(.visibility == \"external\")][0].url")
[[ -n "$ENDPOINT" ]] || ENDPOINT=$(field ".\"$ENV\".endpoints[0].url")
log "$AGENT is ${state:-starting}: $ENDPOINT"

docker compose stop agent >/dev/null 2>&1 || true   # the local container is not used in hosted mode

else
  # ── The agent: external (it runs in the POC's Docker). card-offer-agent if free, else card-offer-poc beside a
  #    platform-hosted card-offer-agent (agent names are unique in the organization). ──
  status=$(api GET "/orgs/$ORG/projects/$PROJECT/agents/$AGENT")
  EXISTING=false
  if [[ $status == 200 ]]; then
    if [[ "$(field .provisioning.type)" == external ]]; then EXISTING=true
    else
      AGENT=card-offer-poc
      api GET "/orgs/$ORG/projects/$PROJECT/agents/$AGENT" >/dev/null
      [[ "$(field .provisioning.type)" == external ]] && EXISTING=true
    fi
  fi
  if ! $EXISTING; then
    jq -n --arg name "$AGENT" --arg d "Card Offer Agent" '{name: $name, displayName: $d,
      description: "Reads a published card promotion and the bank policy, screens every cardholder and proposes who qualifies, what they would save and which card unlocks it.",
      provisioning: {type: "external"}, agentType: {type: "external-agent-api", subType: "custom-api"}}' > "$WORK/body"
    status=$(api POST "/orgs/$ORG/projects/$PROJECT/agents" "$WORK/body"); [[ $status == 20? ]] || fail "$status" "registering $AGENT"
    log "agent $AGENT registered"
  fi

  # Its Agent ID (OAuth client), provisioned by the platform.
  for _ in $(seq 1 40); do
    api GET "/orgs/$ORG/projects/$PROJECT/agents/$AGENT/identities?environment=$ENV" >/dev/null
    state=$(field '.[0].status'); [[ $state == completed || $state == failed ]] && break; sleep 3
  done
  log "Agent ID: ${state:-not provisioned}"

  # ── Its model configuration: its own gateway URL and key over the provider (inherits the guardrail) ──
  mbase="/orgs/$ORG/projects/$PROJECT/agents/$AGENT/model-configs"
  status=$(api GET "$mbase"); [[ $status == 200 ]] || fail "$status" "listing $AGENT's model configurations"
  config=$(field "[.configs[]? | select(.type == \"llm\" or .type == null)][0].uuid")
  if [[ -z "$config" ]]; then
    jq -n --arg env "$ENV" --arg p "$PROVIDER" '{name: "claude", description: "Claude for the Card Offer Agent, through the AI gateway",
      type: "llm", envMappings: {($env): {providerName: $p, configuration: {policies: []}}}}' > "$WORK/body"
    status=$(api POST "$mbase" "$WORK/body"); [[ $status == 20? ]] || fail "$status" "creating $AGENT's model configuration"
    config=$(field .uuid)
    log "model configuration created"
  fi
  status=$(api GET "$mbase/$config"); [[ $status == 200 ]] || fail "$status" "reading $AGENT's model configuration"
  LLM_URL=$(field ".envMappings.\"$ENV\".configuration.url")
  if [[ -z "$LLM_URL" ]]; then
    # Not filled in for every agent: the URL is the gateway plus the context of the model configuration's LLM proxy.
    proxy=$(field ".envMappings.\"$ENV\".configuration.proxyUuid")
    for _ in $(seq 1 20); do
      api GET "/orgs/$ORG/projects/$PROJECT/llm-proxies?limit=100" >/dev/null
      context=$(jq -r --arg u "$proxy" '[.proxies[]? | select(.uuid == $u)][0].configuration.context // empty' "$WORK/resp")
      [[ -n "$context" ]] && break; sleep 3
    done
    [[ -n "$context" ]] || die "no gateway route for $AGENT's model configuration"
    LLM_URL="$VHOST$context"
    api GET "$mbase/$config" >/dev/null
  fi
  status=$(api GET "$mbase/$config/environments/$ENV/api-keys"); [[ $status == 200 ]] || fail "$status" "listing $AGENT's model keys"
  KEYNAME="$AGENT-poc"
  jq -n --arg n "$KEYNAME" '{name: $n, displayName: "Card Offer Agent"}' > "$WORK/body"
  if jq -e --arg n "$KEYNAME" '.. | objects | select(.name? == $n)' "$WORK/resp" >/dev/null; then
    status=$(api PUT "$mbase/$config/environments/$ENV/api-keys/$KEYNAME" "$WORK/body")
  else
    status=$(api POST "$mbase/$config/environments/$ENV/api-keys" "$WORK/body")
  fi
  [[ $status == 20? ]] || fail "$status" "issuing $AGENT's model key"
  field .apiKey > "$WORK/llm-key"; [[ -s "$WORK/llm-key" ]] || die "no model key returned"

  # ── Its tracing key ──
  jq -n '{expires_in: "8760h"}' > "$WORK/body"
  status=$(api POST "/orgs/$ORG/projects/$PROJECT/agents/$AGENT/token?environment=$ENV" "$WORK/body"); [[ $status == 20? ]] || fail "$status" "issuing the tracing key"
  field .token > "$WORK/trace-key"; [[ -s "$WORK/trace-key" ]] || die "no tracing key returned"

  # ── Settings for the agent container (read at start) ──
  mkdir -p agent-manager/state
  {
    umask 077
    printf 'DEMO_CLAUDE_URL=%s\n' "http://amp-llm:8080${LLM_URL#"$VHOST"}"   # deploy/amp-llm relays to $VHOST
    printf 'DEMO_CLAUDE_API_KEY=%s\n' "$(tr -d '\n' < "$WORK/llm-key")"
    printf 'AMP_OTEL_ENDPOINT=%s/otel\n' "$VHOST"
    printf 'AMP_AGENT_API_KEY=%s\n' "$(tr -d '\n' < "$WORK/trace-key")"
  } > agent-manager/state/agent.env
  chmod 644 agent-manager/state/agent.env   # read by the agent container's user; local only, git-ignored
  log "wrote agent-manager/state/agent.env"

  # A new gateway key takes a few seconds to reach the gateway: wait until Claude answers with it (a 1-token call).
  for _ in $(seq 1 30); do
    code=$(curl -s -o /dev/null -m 60 -w '%{http_code}' "$LLM_URL/v1/messages" -H "API-Key: $(tr -d '\n' < "$WORK/llm-key")" \
      -H 'anthropic-version: 2023-06-01' -H 'content-type: application/json' \
      -d "{\"model\":\"$MODEL\",\"max_tokens\":1,\"messages\":[{\"role\":\"user\",\"content\":\"ok\"}]}" || true)
    [[ $code == 200 ]] && break; sleep 2
  done
  [[ $code == 200 ]] && log "Claude answers through the gateway" || log "WARNING: Claude through the gateway returned HTTP $code"

  base="/orgs/$ORG/projects/$PROJECT/agents/$AGENT"
  ENDPOINT=http://agent:9090

fi

# ── Evaluations: a monitor on every new run ──
mbase="$base/monitors"
api GET "$mbase" >/dev/null || true
if ! jq -e '[.. | objects | select(has("evaluators"))] | length > 0' "$WORK/resp" >/dev/null 2>&1; then
  jq -n --arg env "$ENV" --arg p "$PROVIDER" '{name: "card-offer-runs", displayName: "Card offer runs", environmentName: $env,
    type: "future", description: "Every run of the Card Offer Agent: did each tool call succeed, without extra loops, in time.",
    intervalMinutes: 10, samplingRate: 1.0, llmProvider: {providerName: $p},
    evaluators: [{identifier: "step_success_rate", displayName: "Step Success Rate", config: {}},
                 {identifier: "iteration_efficiency", displayName: "Iteration Efficiency", config: {max_iterations: 20}},
                 {identifier: "latency_performance", displayName: "Latency Performance", config: {}}]}' > "$WORK/body"
  status=$(api POST "$mbase" "$WORK/body")
  [[ $status == 20? ]] && log "monitor Card offer runs created" || log "WARNING: could not create the monitor (HTTP $status: $(head -c 200 "$WORK/resp"))"
fi

# ── The workflow: the agent's address (and API key when hosted) and the tracing key for each run's root span ──
: > "$WORK/agent-key"
if [[ $MODE == hosted ]]; then
  KEYNAME=workflows
  jq -n --arg n "$KEYNAME" '{name: $n, displayName: "Insights workflow"}' > "$WORK/body"
  status=$(api PUT "$base/environments/$ENV/api-keys/$KEYNAME" "$WORK/body")
  [[ $status == 20? ]] || status=$(api POST "$base/environments/$ENV/api-keys" "$WORK/body")
  [[ $status == 20? ]] || fail "$status" "issuing the workflow's API key"
  field '.apiKey // .key // .value' > "$WORK/agent-key"; [[ -s "$WORK/agent-key" ]] || die "no API key returned"
fi
# A tracing key, so the workflow's call to the agent is the root span of each run's trace (the run is then listed
# under the agent in Traces and evaluated).
jq -n '{expires_in: "8760h"}' > "$WORK/body"
status=$(api POST "$base/token?environment=$ENV" "$WORK/body"); [[ $status == 20? ]] || fail "$status" "issuing the tracing key"
field .token > "$WORK/trace-key"; [[ -s "$WORK/trace-key" ]] || die "no tracing key returned"
umask 077
{
  printf 'CARD_OFFER_AGENT_URL=%s/promotion-insight\n' "$ENDPOINT"
  printf 'CARD_OFFER_AGENT_API_KEY=%s\n' "$(tr -d '\n' < "$WORK/agent-key")"
  printf 'AMP_CONSOLE_URL=%s\n' "$CONSOLE"
  printf 'AMP_OTEL_URL=%s/otel/v1/traces\n' "$VHOST"
  printf 'AMP_TRACE_KEY=%s\n' "$(tr -d '\n' < "$WORK/trace-key")"
  printf 'AMP_PROJECT=%s\nAMP_AGENT=%s\n' "$PROJECT" "$AGENT"
  # Each run's tokens and cost: the workflow reads them back from the run's trace with the platform's API client.
  printf 'AMP_TRACES_URL=%s\nAMP_TOKEN_URL=%s/oauth2/token\n' "${AMP_TRACES:-http://traces.amp.localhost:11080/api/v1}" "$THUNDER"
  printf 'AMP_CLIENT_ID=%s\nAMP_CLIENT_SECRET=%s\n' "$AMP_CLIENT_ID" "$AMP_CLIENT_SECRET"
} > agent-manager/state/workflows.env
log "wrote agent-manager/state/workflows.env"
if [[ $MODE == external ]] && docker compose ps --status running --services 2>/dev/null | grep -qx engine; then
  docker compose up -d --force-recreate agent >/dev/null 2>&1 && log "agent container started with Agent Manager settings"
fi
if docker compose ps --status running --services 2>/dev/null | grep -qx workflows; then
  docker compose up -d --force-recreate workflows >/dev/null 2>&1 && log "workflow restarted: it calls $AGENT ($MODE)"
fi

cat <<EOF

  Agent Manager      $CONSOLE   (admin / admin) → project $PROJECT → $AGENT
    Agent            $([[ $MODE == hosted ]] && echo "hosted: built from $REPO_URL ($BRANCH) $APP_PATH" || echo "external: the agent container in this POC")
    Model            through the AI gateway (provider $PROVIDER, PII Masking guardrail)
    Traces           every run, after you publish a promotion
    Evaluations      monitor "Card offer runs" (every 10 minutes)
EOF
