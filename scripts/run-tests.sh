#!/usr/bin/env sh
# Runs every automated check in Docker (no local Python, no Ollama needed).
#   1. backend unit/API tests        (Dockerfile "test" stage)
#   2. AI service tests              (Dockerfile "test" stage, Ollama HTTP mocked)
#   3. backend <-> AI integration    (both apps in one process, Ollama HTTP mocked)
#   4. frontend production build     (compile check)
#   5. Docker Compose config         (syntax + interpolation)
# Live checks (model download, real inference, E2E) need the stack running:
# see docs/LOCAL_SETUP.md.
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

echo "==> [1/5] Backend tests"
docker build --target test -t dusttrack-backend-test services/backend
echo "==> [2/5] AI service tests"
docker build --target test -t dusttrack-ai-test services/ai-service
echo "==> [3/5] Integration tests"
MSYS_NO_PATHCONV=1 docker run --rm -v "$ROOT:/repo:ro" -w /repo/tests/integration \
  -e PYTHONDONTWRITEBYTECODE=1 python:3.13-slim \
  sh -c "pip install -q --disable-pip-version-check --root-user-action=ignore -r requirements.txt && python -m pytest"
echo "==> [4/5] Frontend build"
docker build --target build -t dusttrack-frontend-build services/frontend
echo "==> [5/5] Docker Compose configuration"
docker compose config -q && echo "docker-compose.yml is valid"
echo "All checks passed."
