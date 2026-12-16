# The Context Engine, built from the pinned checkout (context-engine/engine), plus fastembed so embeddings run
# locally: Claude is the language model, and Anthropic has no embeddings API.
FROM engine-base
USER root
COPY --from=ghcr.io/astral-sh/uv:0.9.26 /uv /usr/local/bin/uv
RUN UV_HTTP_TIMEOUT=300 UV_HTTP_RETRIES=10 uv pip install --python /app/.venv/bin/python --no-cache fastembed && rm /usr/local/bin/uv
USER 65534:65534
