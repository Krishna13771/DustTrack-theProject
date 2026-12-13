# Docker Guide

## Images

| Image | Dockerfile | Base (pinned) | Runtime user | Port | Health check | Size* |
| --- | --- | --- | --- | --- | --- | --- |
| `dusttrack-frontend` | `services/frontend/Dockerfile` | `node:22.24.0-alpine` (build) → `nginxinc/nginx-unprivileged:1.29.8-alpine` | `nginx` (101) | 8080 | `GET /healthz` | 82 MB |
| `dusttrack-backend` | `services/backend/Dockerfile` | `python:3.13-slim` | `app` (10001) | 8000 | `GET /api/health` | 285 MB |
| `dusttrack-ai` | `services/ai-service/Dockerfile` | `python:3.13-slim` | `app` (10001) | 8001 | `GET /health` | 254 MB |
| `ollama/ollama:0.40.21` (official, not built here) | n/a | n/a | root (image default) | 11434 | `ollama show "$OLLAMA_MODEL"` | 3.47 GB (runtime incl. GPU libraries; no model) |

\* Measured locally with `docker images`. No image contains model weights: the model (about 3.2 GB) lives on the `ollama-models` PVC (EBS). The AI image contains no Ollama binary; it talks to Ollama over HTTP.

Each image builds on its own, from its own directory as the build context:

```bash
docker build -t dusttrack-frontend:1.0.0 services/frontend
docker build -t dusttrack-backend:1.0.0  services/backend
docker build -t dusttrack-ai:1.0.0       services/ai-service
```

### Build stages

| Image | Stages |
| --- | --- |
| Frontend | `build` (`npm ci` from the lockfile → `vite build`) → `runtime` (only `dist/` + Nginx config) |
| Backend / AI | `builder` (venv from the fully pinned `requirements.txt`, then `pip check`) → `runtime` (copies only the venv + app code) |

### Dependency pinning

* Python: `requirements.in` lists the direct dependencies. `requirements.txt` is the **full transitive lock**, generated inside `python:3.13-slim` and installed with `--no-deps` so nothing unpinned can slip in.
* Node: exact versions in `package.json`, plus `package-lock.json` with `npm ci`.
* Base images use exact version tags. For production, pin by digest in CI and let Dependabot or Renovate bump them.

### Hardening

| Measure | Where |
| --- | --- |
| Non-root numeric UID | All three (`USER 10001` / `USER 101`) |
| App code owned by root, not writable by the runtime user | Backend, AI (`COPY --chown=root:root`) |
| All capabilities dropped, `allowPrivilegeEscalation: false` | Pod `securityContext` in the Helm chart, all four workloads |
| Read-only root filesystem + `tmpfs /tmp` | Backend, AI (`readOnlyRootFilesystem: true` in the chart). The frontend needs to write its rendered Nginx config at start |
| No secrets or credentials in any layer | `.dockerignore` excludes `.env*`; separate build contexts keep the repo-root credential files out of every build |
| Minimal exposure | Only the frontend is reachable (through the ALB Ingress); every Service is ClusterIP and NetworkPolicies allow only frontend → backend → ai-service → ollama |
| No model weights in images | `.dockerignore` excludes `*.gguf` and `.ollama`; weights live only on the `ollama-models` PVC |
| Resource limits | requests and limits on every container in the Helm chart, plus a namespace ResourceQuota and LimitRange (Terraform) |
| Logs | JSON to stdout, collected by CloudWatch Container Insights (Fluent Bit) |

### Process model and graceful shutdown

* Python services run `uvicorn` in exec form as PID 1. On `SIGTERM` they stop accepting connections and finish in-flight requests within `--timeout-graceful-shutdown 20`. The pods' `terminationGracePeriodSeconds` gives them time to finish.
* Nginx uses `STOPSIGNAL SIGQUIT` (graceful worker shutdown).
* Work interrupted by a kill is never silently lost: see "Interrupted work" in ARCHITECTURE.md.


> The backend runs as a single replica because SQLite allows one writer (also on EKS, where its database is an RWO volume). A DynamoDB adapter would remove that limit.
