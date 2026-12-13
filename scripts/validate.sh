#!/usr/bin/env sh
# Offline validation in Docker (no local Python, no Ollama, no AWS, no cluster).
#   1. frontend production build     (compile check)
#   2. Docker Compose config         (syntax + interpolation)
#   3. Helm chart                    (helm lint, render, strict Kubernetes schema)
# Security scanning (Trivy, Checkov) runs in the CI "security" and "build" jobs.
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
OUT="$(mktemp -d)"
trap 'rm -rf "$OUT"' EXIT
# Git Bash on Windows: /tmp/... is not a path Docker Desktop can mount; translate it.
HOST_OUT="$OUT"
if command -v cygpath >/dev/null 2>&1; then HOST_OUT="$(cygpath -m "$OUT")"; fi

echo "==> [1/3] Frontend build"
docker build --target build -t dusttrack-frontend-build services/frontend
echo "==> [2/3] Docker Compose configuration"
docker compose config -q && echo "docker-compose.yml is valid"
echo "==> [3/3] Helm chart and Kubernetes manifests (offline; never contacts a cluster)"
# Rendered exactly as Argo CD does (values-dev.yaml); the certificate and WAF ARNs, which Terraform
# passes to Argo CD, are replaced by syntactically valid placeholders.
HELM_ARGS="--namespace dusttrack -f charts/dusttrack/values-dev.yaml
  --set-string ingress.certificateArn=arn:aws:acm:ap-south-1:000000000000:certificate/test
  --set-string ingress.wafAclArn=arn:aws:wafv2:ap-south-1:000000000000:regional/webacl/test/test"
# HELM_ARGS is split into words on purpose (POSIX sh has no arrays).
# shellcheck disable=SC2086
if command -v helm >/dev/null 2>&1; then
  helm lint --strict charts/dusttrack $HELM_ARGS
  helm template dusttrack charts/dusttrack $HELM_ARGS > "$OUT/rendered.yaml"
else
  MSYS_NO_PATHCONV=1 docker run --rm -v "$ROOT:/repo:ro" -w /repo alpine/helm:3.18.0 lint --strict charts/dusttrack $HELM_ARGS
  MSYS_NO_PATHCONV=1 docker run --rm -v "$ROOT:/repo:ro" -w /repo alpine/helm:3.18.0 template dusttrack charts/dusttrack $HELM_ARGS > "$OUT/rendered.yaml"
fi
# Custom resources (ExternalSecret, SecretStore) are validated against the
# community CRD schema catalog.
MSYS_NO_PATHCONV=1 docker run --rm -v "$HOST_OUT:/out:ro" ghcr.io/yannh/kubeconform:v0.6.7 \
  -strict -summary -kubernetes-version 1.32.0 \
  -schema-location default \
  -schema-location 'https://raw.githubusercontent.com/datreeio/CRDs-catalog/main/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json' \
  /out/rendered.yaml
echo "All validation passed."
