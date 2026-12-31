# =============================================================================
# CyberGuardian — Dedicated Ollama AI Runtime for Railway
# =============================================================================
# IMPORTANT: Build with repository root as the Docker build context so the
# Modelfiles in ai_model/CustomModel/ can be copied in (GGUF weights stay
# excluded via .dockerignore and are fetched at startup into a Railway Volume).
# =============================================================================
FROM ollama/ollama:latest

# curl + ca-certificates for downloading custom GGUF weights from HF / R2 / S3
RUN apt-get update && apt-get install -y --no-install-recommends \
    curl \
    ca-certificates \
    && rm -rf /var/lib/apt/lists/*

# Copy custom Modelfiles (small text definitions; GGUF weights are fetched at runtime)
COPY ai_model/CustomModel/Modelfile /models/Modelfile
COPY ai_model/CustomModel/Modelfile-Phishing /models/Modelfile-Phishing

# Copy idempotent startup & model-bootstrap script
COPY ollama/start.sh /start.sh
RUN chmod +x /start.sh

# Railway Private Networking uses IPv6 (dual-stack on newer clusters).
# [::]:11434 binds both IPv6 and IPv4-mapped addresses inside Linux containers.
ENV OLLAMA_HOST=[::]:11434 \
    OLLAMA_MODELS=/root/.ollama/models \
    OLLAMA_NUM_PARALLEL=1 \
    OLLAMA_MAX_LOADED_MODELS=1 \
    OLLAMA_KEEP_ALIVE=5m

EXPOSE 11434

ENTRYPOINT ["/start.sh"]
