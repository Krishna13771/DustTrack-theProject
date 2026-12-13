#!/usr/bin/env bash
# Wait until Argo CD has rolled out an image tag: every app Deployment runs <tag> and its rollout is complete.
#   scripts/eks/wait-for-release.sh sha-abc1234 [timeout-seconds]
#   DEPLOYMENTS="ai-service" scripts/eks/wait-for-release.sh sha-abc1234   (only some Deployments)
# Read-only (get/rollout status); used by the CI/CD pipeline and by hand.
set -euo pipefail
TAG="${1:?usage: wait-for-release.sh <image-tag> [timeout-seconds]}"
TIMEOUT="${2:-900}"
NS="${NAMESPACE:-dusttrack}"
read -r -a DEPS <<< "${DEPLOYMENTS:-backend ai-service frontend}"
deadline=$(( $(date +%s) + TIMEOUT ))
for d in "${DEPS[@]}"; do
  until image="$(kubectl -n "$NS" get "deployment/$d" -o jsonpath='{.spec.template.spec.containers[0].image}')" && [ "${image##*:}" = "$TAG" ]; do
    [ "$(date +%s)" -ge "$deadline" ] && { echo "timeout: $d still runs ${image##*:}, expected $TAG" >&2; exit 1; }
    echo "waiting for Argo CD: $d runs ${image##*:}, expected $TAG"; sleep 15
  done
  left=$(( deadline - $(date +%s) )); [ "$left" -lt 60 ] && left=60
  kubectl -n "$NS" rollout status "deployment/$d" --timeout="${left}s"
done
echo "${DEPS[*]} run $TAG"
