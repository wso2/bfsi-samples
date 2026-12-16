#!/usr/bin/env bash
# Stops the POC and keeps its data.
cd "$(dirname "$0")" && ./icp/start.sh stop && docker compose --profile tunnel stop
