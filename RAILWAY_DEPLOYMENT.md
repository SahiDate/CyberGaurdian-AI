# Deploying CyberGuardian on Railway (Frontend + Backend + Ollama AI Agents)

This guide sets up CyberGuardian on Railway using a **3-service architecture** over Railway Private Networking so your React frontend, Django API, LangGraph agents, and custom fine-tuned Ollama models deploy cleanly without bloating rebuilds or exceeding Docker context limits.

## Recommended Architecture

```mermaid
flowchart LR
    U[User Browser] -->|HTTPS| W["cyberguardian-web<br/>(Dockerfile: React + Django + Gunicorn)"]
    W -->|DATABASE_URL<br/>Private Network| DB[(Railway PostgreSQL)]
    W -->|http://ollama.railway.internal:11434<br/>Private Network| O["ollama<br/>(ollama/Dockerfile)"]
    O --- V[("Persistent Volume<br/>/root/.ollama (15–20 GB)")]
    O -. First boot only .-> HF["Object Storage / Hugging Face<br/>(2× Q4_K_M GGUF, ~4.76 GB)"]
```

### Why 3 services (and NOT one container)?

1. **Fast web deploys:** Frontend and backend rebuilds stay small (~1–2 min) because `.gguf` weights live on the Ollama service's persistent volume.
2. **Independent scaling & safety:** Gunicorn handles HTTP traffic while Ollama handles heavy CPU/RAM inference without competing for resources.
3. **Private-only AI endpoint:** Ollama has **no public domain** — only `cyberguardian-web` reaches it over Railway's internal network (`http://ollama.railway.internal:11434`).
4. **No Redis or Celery service needed (yet):** Although `docker-compose.yml` defines Redis and `backend/requirements.txt` lists `celery`/`redis`, no code in `backend/` currently imports Celery or Redis. Skip deploying them until you add async task queues.

---

## Files Added / Updated

| File | Purpose |
|------|---------|
| `Dockerfile` | Multi-stage build: React/Vite (`frontend/dist`) + Django/Gunicorn/WhiteNoise (timeout raised to `180s` for two-stage AI calls). |
| `railway.json` | Railway Config-as-Code for `cyberguardian-web` (healthcheck `/api/health/`). |
| `ollama/Dockerfile` | Dedicated Ollama container image copying both custom Modelfiles (without bundling 4.76 GB weights). |
| `ollama/start.sh` | Idempotent bootstrap script: starts `ollama serve`, downloads missing `.gguf` weights, strips CRLF from Modelfiles, runs `ollama create`, and optionally deletes raw `.gguf` files to save disk space. |
| `ollama/railway.json` | Railway Config-as-Code for the `ollama` service (uses repo root as build context). |
| `.dockerignore` | Still ignores `ai_model/CustomModel/*.gguf` and `ai_model/Adapters`, while allowing `Modelfile` and `Modelfile-Phishing` into the Docker build context. |
| `.env.railway.example` | Complete environment variables for both `cyberguardian-web` and `ollama`. |

---

## Step 1: Upload Your Custom GGUF Models

Both custom models are ~2.38 GB each (~4.76 GB total) and are excluded from Git (`.gitignore`) and Docker builds (`.dockerignore`):

- `ai_model/CustomModel/CyberSecurity-Qwen3-Q4_K_M.gguf` (2,381.6 MB)
- `ai_model/CustomModel/CyberSecurity-Qwen3-Phishing-Q4_K_M.gguf` (2,381.6 MB)

Upload them once to a storage host that supports direct HTTPS downloads:

- **Hugging Face Hub (private or public repo):** easiest option; for private repos, create a read-only token and set `HF_TOKEN` on the `ollama` service.
  - Direct URL format: `https://huggingface.co/<user>/<repo>/resolve/main/<filename>.gguf`
- **Cloudflare R2 / AWS S3 / Backblaze B2:** great for zero-egress or fast internal downloads using a public/presigned URL.

---

## Step 2: Create the Railway Project

### 1. Add PostgreSQL
- Create a new Railway project and add **PostgreSQL**.
- Railway automatically exposes `DATABASE_URL` to services that reference it.

### 2. Add the `ollama` service
- Add a new service from the **same GitHub repository** and name it exactly `ollama` (so its private hostname is `ollama.railway.internal`).
- **Root Directory:** leave as `/` (the repository root — required so `ollama/Dockerfile` can copy `ai_model/CustomModel/Modelfile*`).
- **Config-as-Code / Railway Config File:** `/ollama/railway.json` (or set Dockerfile Path to `ollama/Dockerfile`).
- **Persistent Volume:** attach a volume mounted at **`/root/.ollama`** (size **15–20 GB** — peak usage during initial import is ~10 GB before raw `.gguf` cleanup, ~5–6 GB after).
- **Networking:** do **not** generate a public domain. Keep it private only.
- **Variables** (copy from Service 2 in `.env.railway.example`):
  - `OLLAMA_HOST=[::]:11434` (required for Railway IPv6 private networking)
  - `OLLAMA_MAX_LOADED_MODELS=1` (prevents OOM on ≤8 GB RAM; set to `2` only with ≥16 GB RAM)
  - `OLLAMA_NUM_PARALLEL=1`
  - `OLLAMA_KEEP_ALIVE=5m`
  - `GENERAL_GGUF_URL=<direct HTTPS URL>`
  - `PHISHING_GGUF_URL=<direct HTTPS URL>`
  - `HF_TOKEN=<optional token if HF repo is private>`
  - `CLEANUP_RAW_GGUF=true`

> **Alternative (stock model quick-start):** If you want to test immediately without uploading `.gguf` files, leave `GENERAL_GGUF_URL` / `PHISHING_GGUF_URL` empty and set `OLLAMA_MODELS_TO_PULL=qwen2.5:3b` (then match `OLLAMA_MODEL`, `GENERAL_OLLAMA_MODEL`, and `PHISHING_OLLAMA_MODEL` on the web service).

### 3. Add the `cyberguardian-web` service
- Add another service from the **same GitHub repository**.
- **Root Directory:** `/`
- **Config File:** `/railway.json` (uses root `Dockerfile`).
- **Networking:** generate a Railway public domain (or attach your custom domain).
- **Optional Volume:** attach a small volume at `/app/backend/media` if you want uploaded files in `SECURE_UPLOADS_DIR` to persist across redeploys.
- **Variables** (copy from Service 1 in `.env.railway.example`):
  - `DATABASE_URL=${{Postgres.DATABASE_URL}}`
  - `SECRET_KEY=<generated random secret>`
  - `DJANGO_DEBUG=False`
  - `AGENT_ENABLED=True`
  - `OLLAMA_BASE_URL=http://ollama.railway.internal:11434`
  - `GENERAL_OLLAMA_MODEL=cyberguardian-ai:latest`
  - `PHISHING_OLLAMA_MODEL=cyberguardian-phishing:latest`
  - `OLLAMA_MODEL=cyberguardian-ai:latest`
  - `OLLAMA_TIMEOUT=120`
  - `AGENT_TIMEOUT=90`
  - Plus your SMTP, Twilio/Fast2SMS, and threat-intelligence API keys.

---

## Resource Sizing & CPU vs GPU Reality Check

Standard Railway plans run containers on **CPU** (no native GPU):

| Service | Minimum (tight) | Recommended | Notes |
|---------|----------------|-------------|-------|
| `ollama` | 4–6 GB RAM (1 model loaded at a time) | 8–16 GB RAM, 4+ vCPU, 15–20 GB Volume | Two Q4_K_M models are ~4.8 GB on disk; keeping both resident with `num_ctx: 8192` needs ≥12–16 GB RAM. |
| `cyberguardian-web` | 512 MB RAM | 1–2 GB RAM | Django + Gunicorn (2 workers × 4 threads) + WhiteNoise static assets. |
| `Postgres` | Default Railway tier | Default Railway tier | Standard relational storage. |

> **Need faster GPU inference later?** Host the exact same `ollama/Dockerfile` + `ollama/start.sh` on a GPU provider (e.g., RunPod, Vast.ai, or Modal) and update **only** `OLLAMA_BASE_URL` on Railway — zero code changes required.

---

## Code-Level Gotchas to Know in This Repo

1. **Both models load sequentially in `core_engine/ai_agent.py`:** `run_autonomous_analysis()` calls `cyberguardian-phishing` (50s timeout) and then `cyberguardian-ai` (50s timeout) with `"keep_alive": -1`. On ≤8 GB RAM, `OLLAMA_MAX_LOADED_MODELS=1` on the Ollama service prevents OOM kills by swapping models cleanly, though swapping adds latency on CPU.
2. **Short preflight ping (`1.5s`):** `core_engine/ai_agent.py` line 282 pings `/api/tags` with `timeout=1.5` before calling `/api/generate`. If Ollama is busy or cold-starting, the app gracefully falls back to the deterministic cybersecurity engine instead of crashing.
3. **Different default model env vars:** `core_engine/ai_agent.py` reads `GENERAL_OLLAMA_MODEL` and `PHISHING_OLLAMA_MODEL`, while `scanner/services/agent/config.py` reads `OLLAMA_MODEL` (defaulting to `qwen2.5:7b` in `settings.py`). Always set all three in Railway Variables.
4. **Optional native deps:** `yara` and `psutil` are not in `backend/requirements.txt`, and both have safe pure-Python/guard fallbacks in `yara_engine.py` and `users/views.py`.
5. **Minor `RAILWAY_PUBLIC_DOMAIN` CORS detail:** `settings.py` line 206 puts `os.environ.get('RAILWAY_PUBLIC_DOMAIN', '')` into `CORS_ALLOWED_ORIGINS` without `https://`. Same-origin requests and `*.railway.app` regex matching still work, so it won't block deployment on Railway.

---

## Verification Checklist

1. Check `ollama` logs until you see:
   - `[ollama-init] Ollama API is ready.`
   - `[ollama-init] Model 'cyberguardian-ai:latest' is ready.`
   - `[ollama-init] Model 'cyberguardian-phishing:latest' is ready.`
   - `ollama list` showing both models.
2. Check `cyberguardian-web`:
   - `GET https://<your-domain>/api/health/` returns `{"status": "ok", "service": "CyberGuardian API"}`.
   - From the `cyberguardian-web` shell (Railway CLI: `railway shell`), verify private network connectivity:
     ```sh
     curl -s http://ollama.railway.internal:11434/api/tags
     ```
   - Verify the Django agent health helper sees `status: "HEALTHY"`:
     ```sh
     cd /app/backend && python manage.py shell -c "from scanner.services.agent import check_ollama_health; print(check_ollama_health())"
     ```
