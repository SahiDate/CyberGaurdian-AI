#!/bin/sh
set -eu

# =============================================================================
# CyberGuardian Ollama Startup & Model Bootstrap Script
# =============================================================================
# Starts `ollama serve`, waits for readiness, and idempotently registers your
# custom GGUF models (and/or optional stock models) onto the persistent volume.
#
# Environment variables (set in Railway -> Ollama service -> Variables):
#   GENERAL_MODEL_NAME   (default: cyberguardian-ai:latest)
#   GENERAL_GGUF_URL     (direct HTTPS URL to CyberSecurity-Qwen3-Q4_K_M.gguf)
#   PHISHING_MODEL_NAME  (default: cyberguardian-phishing:latest)
#   PHISHING_GGUF_URL    (direct HTTPS URL to CyberSecurity-Qwen3-Phishing-Q4_K_M.gguf)
#   HF_TOKEN             (optional Bearer token for private Hugging Face repos)
#   CLEANUP_RAW_GGUF     (default: true — removes raw GGUF after `ollama create`
#                         because Ollama stores its own copy in /root/.ollama/models)
#   OLLAMA_MODELS_TO_PULL (optional space-separated stock models, e.g. "qwen2.5:3b")
#   OLLAMA_WARMUP_MODEL  (optional model name to preload after startup)
# =============================================================================

OLLAMA_DATA_DIR="/root/.ollama"
GGUF_DIR="${OLLAMA_DATA_DIR}/custom_ggufs"
GENERAL_MODEL_NAME="${GENERAL_MODEL_NAME:-cyberguardian-ai:latest}"
PHISHING_MODEL_NAME="${PHISHING_MODEL_NAME:-cyberguardian-phishing:latest}"
CLEANUP_RAW_GGUF="${CLEANUP_RAW_GGUF:-true}"
LOCAL_API="http://127.0.0.1:11434"

mkdir -p "${OLLAMA_DATA_DIR}/models" "${GGUF_DIR}"

echo "[ollama-init] Starting Ollama server on ${OLLAMA_HOST:-[::]:11434}..."
ollama serve &
OLLAMA_PID=$!

# Forward Railway stop signals cleanly so Ollama shuts down gracefully
cleanup() {
    echo "[ollama-init] Received shutdown signal; stopping Ollama (PID ${OLLAMA_PID})..."
    kill -TERM "${OLLAMA_PID}" 2>/dev/null || true
    wait "${OLLAMA_PID}" 2>/dev/null || true
}
trap cleanup TERM INT

# Wait for Ollama API readiness (max 60s)
echo "[ollama-init] Waiting for Ollama API to become ready..."
READY=0
i=1
while [ "$i" -le 30 ]; do
    if curl -fsS "${LOCAL_API}/api/tags" >/dev/null 2>&1; then
        READY=1
        break
    fi
    if ! kill -0 "${OLLAMA_PID}" 2>/dev/null; then
        echo "[ollama-init] ERROR: Ollama process exited prematurely." >&2
        exit 1
    fi
    sleep 2
    i=$((i + 1))
done

if [ "${READY}" -ne 1 ]; then
    echo "[ollama-init] ERROR: Ollama API did not become ready within 60s." >&2
    exit 1
fi
echo "[ollama-init] Ollama API is ready."

# Check whether a model already exists in Ollama (matches exact or base name)
model_exists() {
    target="$1"
    base="${target%%:*}"
    installed="$(ollama list 2>/dev/null | awk 'NR>1 {print $1}')"
    printf '%s\n' "${installed}" | grep -Fqx "${target}" && return 0
    printf '%s\n' "${installed}" | grep -Fqx "${base}:latest" && return 0
    printf '%s\n' "${installed}" | grep -Fqx "${base}" && return 0
    return 1
}

# Download a GGUF file with retry and optional Hugging Face Bearer auth
download_gguf() {
    url="$1"
    dest="$2"

    if [ -s "${dest}" ]; then
        echo "[ollama-init] Reusing cached download: ${dest}"
        return 0
    fi

    echo "[ollama-init] Downloading GGUF to ${dest}..."
    if [ -n "${HF_TOKEN:-}" ]; then
        curl -fL --retry 3 --retry-delay 5 \
            -H "Authorization: Bearer ${HF_TOKEN}" \
            -o "${dest}.part" "${url}"
    else
        curl -fL --retry 3 --retry-delay 5 \
            -o "${dest}.part" "${url}"
    fi

    if [ ! -s "${dest}.part" ]; then
        echo "[ollama-init] ERROR: Downloaded file is empty for ${url}" >&2
        rm -f "${dest}.part"
        return 1
    fi

    mv "${dest}.part" "${dest}"
    echo "[ollama-init] Download complete: ${dest}"
}

# Create a custom Ollama model from a Modelfile + downloaded GGUF URL
register_custom_model() {
    model_name="$1"
    gguf_url="$2"
    modelfile_src="$3"
    gguf_filename="$4"

    if model_exists "${model_name}"; then
        echo "[ollama-init] Model '${model_name}' already registered — skipping download."
        return 0
    fi

    if [ -z "${gguf_url}" ]; then
        echo "[ollama-init] WARN: '${model_name}' not found and no GGUF URL provided — skipping."
        return 0
    fi

    gguf_path="${GGUF_DIR}/${gguf_filename}"
    tmp_modelfile="/tmp/Modelfile.$(echo "${model_name}" | tr ':/' '__')"

    download_gguf "${gguf_url}" "${gguf_path}"

    # Strip CRLF line endings and rewrite relative `FROM ./file.gguf` to the downloaded GGUF path
    tr -d '\r' < "${modelfile_src}" | sed "s|^FROM .*|FROM ${gguf_path}|" > "${tmp_modelfile}"

    echo "[ollama-init] Creating Ollama model '${model_name}' from ${modelfile_src}..."
    ollama create "${model_name}" -f "${tmp_modelfile}"
    rm -f "${tmp_modelfile}"

    if [ "${CLEANUP_RAW_GGUF}" = "true" ]; then
        echo "[ollama-init] Removing raw GGUF to save volume space: ${gguf_path}"
        rm -f "${gguf_path}"
    fi

    echo "[ollama-init] Model '${model_name}' is ready."
}

# Register custom CyberGuardian GGUF models (skipped automatically once persisted)
register_custom_model \
    "${GENERAL_MODEL_NAME}" \
    "${GENERAL_GGUF_URL:-}" \
    "/models/Modelfile" \
    "CyberSecurity-Qwen3-Q4_K_M.gguf"

register_custom_model \
    "${PHISHING_MODEL_NAME}" \
    "${PHISHING_GGUF_URL:-}" \
    "/models/Modelfile-Phishing" \
    "CyberSecurity-Qwen3-Phishing-Q4_K_M.gguf"

# Optional: pull any standard Ollama Hub models (e.g. OLLAMA_MODELS_TO_PULL="qwen2.5:3b")
if [ -n "${OLLAMA_MODELS_TO_PULL:-}" ]; then
    for stock_model in ${OLLAMA_MODELS_TO_PULL}; do
        if model_exists "${stock_model}"; then
            echo "[ollama-init] Stock model '${stock_model}' already present — skipping."
        else
            echo "[ollama-init] Pulling stock model '${stock_model}'..."
            ollama pull "${stock_model}"
        fi
    done
fi

# Optional: warm up one model in memory (only recommended when RAM >= 8 GB)
if [ -n "${OLLAMA_WARMUP_MODEL:-}" ] && model_exists "${OLLAMA_WARMUP_MODEL}"; then
    echo "[ollama-init] Warming up '${OLLAMA_WARMUP_MODEL}'..."
    curl -fsS "${LOCAL_API}/api/generate" \
        -H "Content-Type: application/json" \
        -d "{\"model\":\"${OLLAMA_WARMUP_MODEL}\",\"prompt\":\"\",\"keep_alive\":\"${OLLAMA_KEEP_ALIVE:-5m}\"}" \
        >/dev/null || true
fi

echo "[ollama-init] Installed models:"
ollama list || true

# Keep PID 1 alive as long as Ollama is running
wait "${OLLAMA_PID}"
