#!/usr/bin/env bash
# Stops the POC and deletes its data (databases, engine index, tokens). ./run.sh starts again from scratch.
cd "$(dirname "$0")" && docker compose down -v --remove-orphans
