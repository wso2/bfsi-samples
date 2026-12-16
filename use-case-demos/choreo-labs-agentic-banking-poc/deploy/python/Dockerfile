# The Python pieces: raw source APIs + curation pipeline, the department MCP servers, and the engine setup.
FROM python:3.12-slim
# Slow networks: a long read timeout and retries (pip's default 15 s times out on a slow download).
RUN pip install --no-cache-dir --default-timeout=300 --retries 10 "psycopg[binary]==3.2.*"
WORKDIR /repo
COPY data/ /repo/data/
COPY deploy/setup/ /repo/deploy/setup/
ENV PYTHONUNBUFFERED=1
