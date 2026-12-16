#!/usr/bin/env bash
# Starts the whole POC with Docker and prints where to go.   ./run.sh
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p agent-manager/state icp/state   # local state, never committed
say() { printf '\033[0;34m[poc]\033[0m %s\n' "$*"; }
die() { printf '\033[0;31m[poc] %s\033[0m\n' "$*" >&2; exit 1; }

command -v docker >/dev/null || die "Docker is required: https://docs.docker.com/get-docker/"
docker info >/dev/null 2>&1 || die "Docker isn't running. Start Docker Desktop (or colima start) and try again."
# The Context Engine comes from a private repository, pinned to the commit this POC was tested with.
ENGINE_REPO=https://github.com/wso2-enterprise/integration-context-engine.git
ENGINE_COMMIT=df14d6f9e5af05343c7bda1a066e6a5333f30c83
if [ ! -f context-engine/engine/Dockerfile ]; then
  say "Fetching the Context Engine (needs access to wso2-enterprise/integration-context-engine)"
  rm -rf context-engine
  git clone -q --filter=blob:none "$ENGINE_REPO" context-engine && git -C context-engine checkout -q "$ENGINE_COMMIT" \
    || die "Couldn't fetch the Context Engine. It's a private repository: ask for access to wso2-enterprise/integration-context-engine."
fi
[ -f .env ] || { cp .env.example .env; die "Created .env. Put your Anthropic API key in it (ANTHROPIC_API_KEY=...) and run ./run.sh again."; }
grep -qE '^ANTHROPIC_API_KEY=.+' .env || die "Set ANTHROPIC_API_KEY in .env first."
# Every `docker compose` command (run, stop, reset, logs) includes the Agent Manager wiring.
grep -q '^COMPOSE_FILE=' .env || printf '\nCOMPOSE_FILE=docker-compose.yml:agent-manager/docker-compose.agent-manager.yml\n' >> .env

# Where you open the POC's pages: this machine (the default), or its address on your network.
BASE_URI=$(grep -E '^BASE_URI=' .env | tail -1 | cut -d= -f2- | tr -d '"' || true)
BASE_URI=${BASE_URI:-http://127.0.0.1}; BASE_URI=${BASE_URI%/}
case "$(printf '%s' "$BASE_URI" | sed -E 's#^[a-z]+://##; s#[:/].*##')" in
  127.*|localhost) bind=127.0.0.1 ;;
  *) bind=0.0.0.0 ;;               # reachable from other devices: the pages listen on every interface
esac
# Every docker compose command (stop, reset, logs) binds the ports the same way.
grep -q '^BIND_ADDR=' .env && sed -i.bak "s/^BIND_ADDR=.*/BIND_ADDR=$bind/" .env && rm -f .env.bak || printf 'BIND_ADDR=%s\n' "$bind" >> .env

# Agent Manager installs in the background while the POC builds and the Context Engine indexes: nothing in the POC
# needs it until setup.sh, which then restarts the agent and the workflows with its settings.
say "Starting Choreo Agent Manager in the background (installs it the first time: 15-20 minutes; log: agent-manager/state/install.log)"
./agent-manager/install.sh > agent-manager/state/install.log 2>&1 &
amp_pid=$!

say "Building and starting (the first build takes 5-15 minutes)"
docker compose up -d --build

say "Waiting for the bank's web pages"
for i in $(seq 1 180); do curl -sf -o /dev/null http://127.0.0.1:9090/ && break; sleep 5; done
curl -sf -o /dev/null http://127.0.0.1:9090/ || die "The workflows didn't come up. See: docker compose logs workflows"

say "Connecting the bank's data sources to the Context Engine"
for i in $(seq 1 120); do docker compose exec -T engine-sync test -f /state/ready 2>/dev/null && break; sleep 5; done

say "Starting the ICP console (Workflows, Human Tasks, Context Engine)"
./icp/start.sh

# The engine indexes in the background; a promotion published before the queue is empty waits behind it.
pending() { docker compose exec -T engine-db psql -U context_engine -d context_engine_control -tAc \
  "select count(*) from jobs where state in ('accepted','queued','running','retry_wait')" 2>/dev/null | tr -d '[:space:]'; }
# Agent Manager's latest step from its install log (colours stripped).
amp_step() { sed 's/\x1b\[[0-9;]*m//g' agent-manager/state/install.log 2>/dev/null | grep -E '✓|ℹ|Installing|Waiting|Pulled' | tail -1 | cut -c1-90; }

say "Waiting for Agent Manager to finish installing (status every 30 s)"
while kill -0 "$amp_pid" 2>/dev/null; do
  n=$(pending)
  case "$n" in 0) idx="indexed" ;; "") idx="starting" ;; *) idx="$n jobs left" ;; esac
  printf '    Agent Manager: %s  ·  Context Engine: %s\n' "$(amp_step)" "$idx"
  for _ in $(seq 1 30); do kill -0 "$amp_pid" 2>/dev/null || break; sleep 1; done
done
wait "$amp_pid" || { tail -20 agent-manager/state/install.log >&2; die "Agent Manager didn't install. Full log: agent-manager/state/install.log"; }

say "Registering the Card Offer Agent with Agent Manager (gateway, guardrail, traces, evaluations)"
./agent-manager/setup.sh

say "Waiting for the Context Engine to index the bank's data (first run: a few minutes)"
idle=0
for i in $(seq 1 720); do                       # up to an hour
  n=$(pending); [ -z "$n" ] && n="?"
  if [ "$n" = "0" ]; then idle=$((idle + 1)); [ $idle -ge 3 ] && break; else idle=0; fi
  [ $((i % 12)) -eq 1 ] && [ "$n" != "0" ] && echo "    $n indexing jobs left"
  sleep 5
done
[ "$(pending)" = "0" ] || echo "    Still indexing. Wait for it before publishing a promotion: docker compose logs -f engine"

cat <<MSG

  Ready.
    Promotions             $BASE_URI:9090/marketing     (Card Centre › Promotions: publish here)
    Insights               $BASE_URI:9090/insights
    Card Centre            $BASE_URI:9090/cards
    Customer app (Kavin)   $BASE_URI:9090/app
    Durable workflows      $BASE_URI:8233              (Temporal UI)
    Agent Manager          http://console.amp.localhost:8080  (admin / admin)
    ICP console            https://localhost:3000             (accept the certificate here and at https://localhost:9446)

  Walkthrough: README.md, "Try It".   Logs: docker compose logs -f workflows engine
  Stop: ./stop.sh      Start over with fresh data: ./reset.sh
MSG
