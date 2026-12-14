#!/usr/bin/env bash
# Is the platform healthy? Read-only checks after "terraform apply" (Infrastructure workflow, action
# create) or at any time:
#   scripts/eks/health-check.sh [timeout-seconds]          default 600
# Waits (up to the timeout) for: every node Ready; the add-ons (load balancer controller, CoreDNS,
# EBS/EFS CSI, metrics-server, External Secrets, CloudWatch agent, Argo CD) available; their
# DaemonSets rolled out; the Secrets Manager store valid; the RDS database available; the Argo CD
# application present.
# The application itself is only reported: on a fresh platform its images are built afterwards.
set -euo pipefail
TIMEOUT="${1:-600}"
NS="${NS:-dusttrack}"
command -v kubectl >/dev/null || { echo "kubectl not found" >&2; exit 1; }
deadline=$(( $(date +%s) + TIMEOUT ))
left() { local s=$(( deadline - $(date +%s) )); [ "$s" -lt 30 ] && s=30; echo "${s}s"; }
fail=0
ok()  { printf '  OK    %s\n' "$*"; }
bad() { printf '  FAIL  %s\n' "$*"; fail=1; }

echo "== Nodes"
if kubectl wait --for=condition=Ready node --all --timeout="$(left)" >/dev/null; then
  ok "$(kubectl get nodes --no-headers | wc -l) node(s) Ready"
else
  bad "not every node is Ready"
fi
kubectl get nodes -o wide

echo "== Add-ons (Deployments)"
for ns in kube-system external-secrets amazon-cloudwatch argocd; do
  # Deployments scaled to 0 on purpose (e.g. Argo CD ApplicationSet controller) are skipped.
  for d in $(kubectl -n "$ns" get deploy -o jsonpath='{range .items[?(@.spec.replicas>0)]}{.metadata.name}{" "}{end}'); do
    if kubectl -n "$ns" rollout status "deployment/$d" --timeout="$(left)" >/dev/null 2>&1; then ok "$ns/$d"; else bad "$ns/$d not available"; fi
  done
done

for ss in $(kubectl -n argocd get statefulset -o jsonpath='{.items[*].metadata.name}'); do # Argo CD application controller
  if kubectl -n argocd rollout status "statefulset/$ss" --timeout="$(left)" >/dev/null 2>&1; then ok "argocd/$ss"; else bad "argocd/$ss not ready"; fi
done

echo "== Add-ons (DaemonSets on every node)"
for ns in kube-system amazon-cloudwatch; do
  for ds in $(kubectl -n "$ns" get ds -o jsonpath='{range .items[?(@.status.desiredNumberScheduled>0)]}{.metadata.name}{" "}{end}'); do
    if kubectl -n "$ns" rollout status "daemonset/$ds" --timeout="$(left)" >/dev/null 2>&1; then ok "$ns/$ds"; else bad "$ns/$ds not ready"; fi
  done
done

echo "== Secrets Manager store (External Secrets)"
# Created by Argo CD's first sync, which may still be running on a fresh platform ("kubectl wait" fails at once on an empty list).
until [ -n "$(kubectl -n "$NS" get secretstore -o name 2>/dev/null)" ] || [ "$(date +%s)" -ge "$deadline" ]; do sleep 5; done
if kubectl -n "$NS" wait --for=condition=Ready secretstore --all --timeout="$(left)" >/dev/null 2>&1; then ok "SecretStore Ready"; else bad "SecretStore not Ready"; fi

echo "== Database (Amazon RDS)"
DB="${DB_IDENTIFIER:-dusttrack-dev}"
if command -v aws >/dev/null && st="$(aws rds describe-db-instances --db-instance-identifier "$DB" --query 'DBInstances[0].[DBInstanceStatus,MultiAZ,EngineVersion]' --output text 2>/dev/null)"; then
  read -r status maz ver <<< "$st"
  if [ "$status" = available ]; then ok "RDS $DB available (PostgreSQL $ver, Multi-AZ $maz)"; else bad "RDS $DB is $status"; fi
else
  bad "RDS $DB not found (or no AWS access)"
fi

echo "== Argo CD application"
if kubectl -n argocd get application dusttrack >/dev/null 2>&1; then
  ok "application dusttrack exists: sync=$(kubectl -n argocd get application dusttrack -o jsonpath='{.status.sync.status}') health=$(kubectl -n argocd get application dusttrack -o jsonpath='{.status.health.status}')"
else
  bad "Argo CD application dusttrack is missing"
fi
kubectl -n "$NS" get deploy,hpa,ingress 2>/dev/null || true

echo
if [ "$fail" = 0 ]; then echo "PLATFORM HEALTHY"; else echo "PLATFORM NOT HEALTHY (see FAIL lines)"; fi
exit "$fail"
