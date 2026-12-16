#!/usr/bin/env bash
# Starts the ICP console against this POC: its workflows (Workflows, Human Tasks) and its Context Engine.
#   ./icp/start.sh          (run.sh does this)       ./icp/start.sh stop
#
# Two processes on this machine, logs in icp/state/:
#   mock backend   https://localhost:9446   icp/mock-server.mjs: sign-in, org and projects, and a proxy to the
#                                           engine (with the engine's admin token) and the workflows' management API
#   console        https://localhost:3000   the console's dev server: github.com/wso2/integration-control-plane,
#                                           fetched into icp/console at ICP_CONSOLE_REF (or your checkout: ICP_CONSOLE_DIR)
set -euo pipefail
cd "$(dirname "$0")/.."
say() { printf '\033[0;34m[icp]\033[0m %s\n' "$*"; }
STATE="$(pwd)/icp/state"
mkdir -p "$STATE"
REPO=https://github.com/wso2/integration-control-plane.git
REF="${ICP_CONSOLE_REF:-edb35686b2ebdb5312eb9c9e3b11ef88e389f451}"   # branch context-engine-ui, tested with this POC
CONSOLE="${ICP_CONSOLE_DIR:-$(pwd)/icp/console}/ipaas"

stop_pid() { local f="$STATE/$1.pid"; [[ -f $f ]] && kill "$(cat "$f")" 2>/dev/null || true; rm -f "$f"; }
stop_port() { local p; p=$(lsof -nP -tiTCP:"$1" -sTCP:LISTEN 2>/dev/null || true); [[ -n $p ]] && kill $p 2>/dev/null || true; }
if [[ ${1:-} == stop ]]; then stop_pid mock; stop_pid console; stop_port 9446; stop_port 3000; say "stopped"; exit 0; fi

command -v node >/dev/null || { say "Node.js is required for the ICP console: skipping it."; exit 0; }
if [[ -z ${ICP_CONSOLE_DIR:-} && $(git -C icp/console rev-parse HEAD 2>/dev/null) != "$REF" ]]; then
  say "Fetching the ICP console from GitHub (only its ipaas folder)"
  rm -rf icp/console && git init -q icp/console
  git -C icp/console remote add origin "$REPO"
  git -C icp/console sparse-checkout set ipaas
  git -C icp/console fetch -q --depth 1 --filter=blob:none origin "$REF"
  git -C icp/console checkout -q FETCH_HEAD
  # Local demo: the sign-in backend signs workflow calls with a role, so the console can show run details and tasks.
  sed -i.bak 's/^export const CALLS_CARRY_ROLES = false;/export const CALLS_CARRY_ROLES = true;/' \
    "$CONSOLE/src/components/Workflows/connection/workflowCredential.ts" && rm -f "$CONSOLE"/src/components/Workflows/connection/*.bak
fi
[[ -d $CONSOLE ]] || { say "No ICP console at $CONSOLE: skipping it."; exit 0; }

# A self-signed certificate for the mock backend (the console is on https, so its backend must be too).
if [[ ! -f $STATE/cert.pem ]]; then
  openssl req -x509 -newkey rsa:2048 -nodes -keyout "$STATE/key.pem" -out "$STATE/cert.pem" -days 825 \
    -subj "/CN=localhost" -addext "subjectAltName=DNS:localhost,IP:127.0.0.1" 2>/dev/null
fi

# The engine's admin token, read from the running stack; given to the mock only through its environment.
token=$(docker compose exec -T engine-sync sh -c '. /state/tokens.env && printf %s "$ADMIN_TOKEN"' 2>/dev/null || true)
[[ -n $token ]] || say "WARNING: no engine token yet; the console's Context Engine pages will be empty"

# Restart the mock each time, so it always has this stack's token.
stop_pid mock; stop_port 9446
ENGINE_TOKEN="$token" ENGINE_URL=http://127.0.0.1:8000 WORKFLOW_URL=http://127.0.0.1:8234/workflow \
  nohup node icp/mock-server.mjs > "$STATE/mock.log" 2>&1 &
echo $! > "$STATE/mock.pid"

cp icp/console-config.json "$CONSOLE/public/config.json"
if ! lsof -nP -iTCP:3000 -sTCP:LISTEN >/dev/null 2>&1; then
  if [[ ! -x $CONSOLE/node_modules/.bin/vite ]]; then
    say "Installing the console's packages (first time)"
    (cd "$CONSOLE" && { command -v pnpm >/dev/null && pnpm install --frozen-lockfile || npx -y pnpm@10.6.5 install --frozen-lockfile; }) > "$STATE/install.log" 2>&1 \
      || { say "Installing the console's packages failed: see icp/state/install.log"; exit 0; }
  fi
  (cd "$CONSOLE" && exec nohup node_modules/.bin/vite > "$STATE/console.log" 2>&1) &
  echo $! > "$STATE/console.pid"
fi

for _ in $(seq 1 60); do
  curl -sk -o /dev/null https://localhost:9446/orgs/1.0.0/orgs && curl -sk -o /dev/null https://localhost:3000/ && break; sleep 1
done
say "ICP console https://localhost:3000 (backend https://localhost:9446). Logs: icp/state/"
