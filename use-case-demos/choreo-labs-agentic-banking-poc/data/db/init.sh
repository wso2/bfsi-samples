#!/bin/bash
# Runs once, when the database container starts with an empty data directory (docker-entrypoint-initdb.d):
# the vault and department databases, the agent's read-only role, and the views the department MCP servers query.
set -euo pipefail
psql -v ON_ERROR_STOP=1 --username "$POSTGRES_USER" --dbname postgres \
  -v writer_pw="$CURATION_WRITER_PASSWORD" -v engine_pw="$CONTEXT_ENGINE_PASSWORD" \
  -f /curated/schema.sql
psql -v ON_ERROR_STOP=1 --username "$POSTGRES_USER" --dbname postgres -v agent_pw="$AGENT_DB_PASSWORD" \
  -f /curated/card_offer_agent_role.sql
psql -v ON_ERROR_STOP=1 --username "$POSTGRES_USER" --dbname postgres -f /curated/mcp_views.sql
