# The Python pieces: raw source APIs + curation pipeline, the department MCP servers, and the engine setup.
FROM python:3.12-slim
RUN pip install --no-cache-dir "psycopg[binary]==3.2.*"
WORKDIR /repo
COPY data/ /repo/data/
COPY deploy/setup/ /repo/deploy/setup/
ENV PYTHONUNBUFFERED=1
