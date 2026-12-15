#!/bin/sh
# The Card Offer Agent's start in this POC's Docker: the Context Engine token from the engine setup, then, when
# ./agent-manager/setup.sh has connected it, Agent Manager's settings (its gateway URL and key for Claude, its
# tracing endpoint and key).
until [ -f /state/tokens.env ]; do sleep 2; done
. /state/tokens.env
export CONTEXT_ENGINE_MCP_TOKEN="$AGENT_TOKEN"
if [ -f /amp/agent.env ]; then
  set -a; . /amp/agent.env; set +a
  echo "Agent Manager: Claude through $DEMO_CLAUDE_URL, traces to $AMP_OTEL_ENDPOINT"
fi
# The default HTTP listener waits up to 300 s for a run (Ballerina's default answers 408 after 60 s).
printf '[ballerina.http.defaultListenerConfig]\ntimeout = 300.0\n' > /tmp/app.toml
if [ -n "${AMP_OTEL_ENDPOINT:-}" ]; then
  printf '\n[ballerina.observe]\ntracingEnabled = true\ntracingProvider = "amp"\n\n[ballerinax.amp]\notelEndpoint = "%s"\napiKey = "%s"\nserviceName = "card-offer-agent"\n' \
    "$AMP_OTEL_ENDPOINT" "$AMP_AGENT_API_KEY" >> /tmp/app.toml
fi
export BAL_CONFIG_FILES=/tmp/app.toml
exec java -jar /app/app.jar
