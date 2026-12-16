#!/bin/sh
# Loads the Context Engine tokens the setup step made (when this service needs them), renders the service's
# Config.toml template with the environment, and starts the service.
set -e
if [ -n "$NEEDS_TOKENS" ]; then
  until [ -f /state/tokens.env ]; do echo "waiting for the engine tokens"; sleep 2; done
  set -a; . /state/tokens.env; set +a
fi
if [ -f /config/Config.toml.tmpl ]; then
  eval "cat <<__TOML__
$(cat /config/Config.toml.tmpl)
__TOML__" > /tmp/Config.toml
  export BAL_CONFIG_FILES=/tmp/Config.toml
fi
exec java -jar /app/app.jar
