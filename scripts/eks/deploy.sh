#!/usr/bin/env bash
# Manual deploy of the Helm chart with kubectl, WITHOUT Argo CD.
# Normally Argo CD deploys the app (GitOps: charts/dusttrack + values-<env>.yaml in Git). Use this only
# when Argo CD is not installed, e.g. to test a chart change on a cluster built with enable_argocd = false.
#   IMAGE_TAG=sha-abc1234 scripts/eks/deploy.sh      (default: the tag in values-<env>.yaml)
# A changed image tag makes Kubernetes perform a rolling update of that Deployment.
source "$(dirname "$0")/common.sh"
need kubectl helm
load_outputs
if kubectl get application.argoproj.io dusttrack -n argocd >/dev/null 2>&1; then
  die "Argo CD manages this app: change charts/dusttrack/values-${TF_ENV}.yaml in Git instead (or delete the Application first)"
fi
export IMAGE_TAG="${IMAGE_TAG:-}"
export CHANGE_CAUSE="${CHANGE_CAUSE:-deploy ${IMAGE_TAG:-values file tag} by $(whoami 2>/dev/null || echo unknown)}"

tmp="$(mktemp)"; trap 'rm -f "$tmp"' EXIT
log "Render the Helm chart (tag ${IMAGE_TAG:-from values file})"
"$(dirname "$0")/render.sh" > "$tmp"

log "Apply"
kubectl apply -f "$tmp"

log "Wait for secrets from AWS Secrets Manager"
kubectl -n "$NS" wait externalsecret/dusttrack-secrets --for=condition=Ready --timeout=180s

log "Wait for rollouts (Ollama downloads the 3.2 GB model on its first start)"
kubectl -n "$NS" rollout status deployment/ollama --timeout=45m
for d in ai-service backend frontend; do
  kubectl -n "$NS" rollout status "deployment/$d" --timeout=10m
done

kubectl -n "$NS" get deploy,hpa,pvc,ingress
host="$(kubectl -n "$NS" get ingress dusttrack -o jsonpath='{.status.loadBalancer.ingress[0].hostname}' 2>/dev/null || true)"
log "Application URL: https://${host:-<ALB still provisioning; re-run: kubectl -n $NS get ingress>}  (self-signed certificate: accept the browser warning)"
