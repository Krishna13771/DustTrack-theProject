# DustTrack (local setup)

**Photo-based road-dust inspection that runs entirely on your own machine with Docker Compose.**

Inspectors photograph a road. A self-hosted vision model (Qwen2.5-VL-3B on Ollama) describes the visible dust and debris. A transparent rule turns that into a 0–100 cleaning priority, and a supervisor reviews it.

> A photo cannot measure PM2.5 or air quality. The model gives a *visual* assessment only, and every result needs a supervisor's review.

This branch is the **local-only** version: no AWS, no Kubernetes, no Terraform, no CI/CD and no monitoring. The cloud (Amazon EKS) version lives on the `dusttrack-eks-deployment` branch.

| Inspector | Supervisor |
| --- | --- |
| ![Inspector view](docs/screenshots/02-inspector-result.png) | ![Supervisor dashboard](docs/screenshots/04-supervisor-dashboard.png) |

---

## What runs

Three application services, plus the stock Ollama container that runs the AI model:

| Container | What it does | Reachable from |
| --- | --- | --- |
| `frontend` | React app served by Nginx; forwards `/api/*` to the backend | your browser, port **8080** (the only published port) |
| `backend` | FastAPI: sign-in, uploads, inspections, priority score; SQLite database | frontend only |
| `ai-service` | FastAPI: sends the photo to Ollama and validates the JSON answer | backend only |
| `ollama` | Official `ollama/ollama` image serving Qwen2.5-VL-3B (Q4_K_M, ~3.2 GB) | ai-service only (plus `127.0.0.1:11435` for debugging) |

```mermaid
flowchart LR
  user([Browser]) -->|:8080| fe[frontend<br/>React + Nginx]
  fe -->|/api| be[backend<br/>FastAPI + SQLite]
  be --> ai[ai-service<br/>FastAPI]
  ai --> ol[ollama<br/>Qwen2.5-VL-3B]
  be --- db[(volume<br/>dusttrack-db)]
  be --- up[(volume<br/>dusttrack-uploads)]
  ai -.read-only.- up
  ol --- m[(volume<br/>ollama-models)]
```

**How a photo flows:** browser → Nginx → backend validates and stores the photo → ai-service reads it (read-only) → Ollama returns a JSON assessment → backend validates it, computes the priority and saves it → the browser polls for the result.

**Separated networks:** `edge` (frontend ↔ backend), `ai` (backend ↔ ai-service, no internet), `inference` (ai-service ↔ ollama, no internet). Only Ollama gets outbound internet, to download the model once.

## Run it

Needs Docker with Compose v2 and about 8 GB of memory for Docker.

```bash
cp .env.example .env                  # optional: change demo passwords, ports, limits
docker compose up --build -d --wait   # first run downloads the model (~3.2 GB) once
# open http://localhost:8080   ·   API docs: http://localhost:8080/api/docs
docker compose logs -f backend        # follow one service's logs
docker compose down                   # stop (data and model are kept)
docker compose down -v                # stop and DELETE local data and the model
```

Sign in as `inspector1` / `inspector-demo` or `supervisor1` / `supervisor-demo` (change them in `.env`).

Startup order is enforced by health checks: `ollama` is healthy only once the model is present → `ai-service` → `backend` → `frontend`. On a CPU, one photo takes tens of seconds to analyse.

## Tests

```bash
sh scripts/run-tests.sh            # backend + AI unit tests, integration tests, frontend build, Compose check (all in Docker)
python tests/e2e/smoke_test.py     # end-to-end checks against the running stack, incl. one real AI inference
```

## Repository layout

```
docker-compose.yml   the whole app: 3 services + Ollama
.env.example         optional settings (copy to .env)
services/            frontend · backend · ai-service   (each with Dockerfile and tests)
ollama/              ensure-model.sh: pulls the model on first start, then serves it
scripts/run-tests.sh all automated checks, in Docker
tests/               integration and end-to-end tests
docs/                local setup, Docker guide, API reference, AI integration
```

## Documentation

| Doc | Read it for |
| --- | --- |
| [LOCAL_SETUP.md](docs/LOCAL_SETUP.md) | Step-by-step setup, every setting, troubleshooting |
| [DOCKER_GUIDE.md](docs/DOCKER_GUIDE.md) | How the images are built and hardened |
| [API_DOCUMENTATION.md](docs/API_DOCUMENTATION.md) | REST API reference |
| [AI_INTEGRATION.md](docs/AI_INTEGRATION.md) | Prompt, output schema, model lifecycle |

## Limits

- **Local development only.** The sign-in is a simple development adapter (no lockout, no password reset, no MFA), and the demo passwords are defaults. Don't expose port 8080 to the internet.
- **AI runs on the CPU**, so each photo takes a while. A GPU would take seconds.
- **The backend is a single instance** because SQLite allows one writer.

---

## Author

**Parth Pathak**: Cloud & DevOps Engineer · B.Tech IT, KIET Group of Institutions (2024–28)
4× AWS Certified · CKAD (Certified Kubernetes Application Developer) · Terraform · Docker · Linux

I like building, automating and deploying cloud infrastructure, then breaking it and fixing it again. DustTrack is that idea end to end: a real app, real infrastructure as code, a real pipeline, and evidence that it holds up under change and load.

[LinkedIn](https://www.linkedin.com/in/parth-pathak-741556217)
