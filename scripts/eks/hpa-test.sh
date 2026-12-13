#!/usr/bin/env bash
# HPA test for frontend and ai-service: CPU load -> scale-out -> load ends -> scale-in.
#
#   scripts/eks/hpa-test.sh [load-seconds]        default 180
#
# The load is a CPU busy-loop started inside each running pod with "kubectl exec" and wrapped in
# "timeout", so the test creates no objects, changes no NetworkPolicy (only the backend may call
# the AI service) and the load always stops by itself, even if this script is interrupted.
# Each loop is capped by the container's CPU limit (500m) and measured against its request
# (frontend 50m, ai-service 100m), so both HPAs see far more than their 60 % target.
# Don't upload a photo during the test: the extra CPU slows the AI assessment.
set -euo pipefail

NS="${NS:-dusttrack}"
LOAD_SECONDS="${1:-180}"
INTERVAL=15
SCALE_IN_TIMEOUT=600          # scale-in: 120 s stabilisation, then 1 pod per minute
APPS=(frontend ai-service)

command -v kubectl >/dev/null || { echo "kubectl not found" >&2; exit 1; }
[[ "$LOAD_SECONDS" =~ ^[0-9]+$ ]] || { echo "usage: $0 [load-seconds]" >&2; exit 1; }

hpa() { kubectl -n "$NS" get hpa "$1" -o jsonpath="$2"; }
ts() { date -u +%H:%M:%SZ; }

declare -A MIN MAX PEAK
for a in "${APPS[@]}"; do
  MIN[$a]="$(hpa "$a" '{.spec.minReplicas}')"
  MAX[$a]="$(hpa "$a" '{.spec.maxReplicas}')"
  PEAK[$a]="$(hpa "$a" '{.status.currentReplicas}')"
done

row() {
  local line a cur des cpu
  line="$(ts)"
  for a in "${APPS[@]}"; do
    cur="$(hpa "$a" '{.status.currentReplicas}')"
    des="$(hpa "$a" '{.status.desiredReplicas}')"
    cpu="$(hpa "$a" '{.status.currentMetrics[0].resource.current.averageUtilization}')"
    (( cur > PEAK[$a] )) && PEAK[$a]=$cur
    line+="$(printf '   %-10s %s/%s pods (want %s) cpu %4s%%' "$a" "$cur" "${MAX[$a]}" "$des" "${cpu:-?}")"
  done
  echo "$line"
}

PIDS=()
# shellcheck disable=SC2329  # called from the trap below
stop_load() {
  for p in "${PIDS[@]}"; do kill "$p" 2>/dev/null || true; done
  echo "Interrupted: the busy-loops inside the pods end by themselves within ${LOAD_SECONDS}s (timeout)."
}
trap 'stop_load; exit 130' INT TERM

echo "== 1. Before the test (target 60 % of the CPU request; metrics from metrics-server)"
kubectl -n "$NS" get hpa
for a in "${APPS[@]}"; do
  [ -n "$(hpa "$a" '{.status.currentMetrics[0].resource.current.averageUtilization}')" ] \
    || { echo "HPA $a has no CPU metric yet (metrics-server?)" >&2; exit 1; }
done

echo
echo "== 2. CPU load for ${LOAD_SECONDS}s inside every running frontend and ai-service pod"
for a in "${APPS[@]}"; do
  for pod in $(kubectl -n "$NS" get pods -l "app.kubernetes.io/name=$a" --field-selector=status.phase=Running -o name); do
    echo "   load -> $pod"
    kubectl -n "$NS" exec "$pod" -- timeout "$LOAD_SECONDS" sh -c 'while :; do :; done' >/dev/null 2>&1 &
    PIDS+=($!)
  done
done
end=$(( SECONDS + LOAD_SECONDS ))
while (( SECONDS < end )); do sleep "$INTERVAL"; row; done
wait "${PIDS[@]}" 2>/dev/null || true
PIDS=()

echo
echo "== 3. Load stopped; waiting for scale-in (120 s stabilisation, then 1 pod per minute)"
end=$(( SECONDS + SCALE_IN_TIMEOUT ))
while (( SECONDS < end )); do
  sleep "$INTERVAL"; row
  done_all=1
  for a in "${APPS[@]}"; do
    [ "$(hpa "$a" '{.status.currentReplicas}')" -le "${MIN[$a]}" ] || done_all=0
  done
  (( done_all )) && break
done

echo
echo "== 4. HPA events"
for a in "${APPS[@]}"; do
  echo "-- $a"
  kubectl -n "$NS" get events --field-selector "involvedObject.kind=HorizontalPodAutoscaler,involvedObject.name=$a" \
    --sort-by=.lastTimestamp -o custom-columns=TIME:.lastTimestamp,MESSAGE:.message --no-headers | tail -8
done

echo
echo "== 5. Result"
rc=0
for a in "${APPS[@]}"; do
  final="$(hpa "$a" '{.status.currentReplicas}')"
  out=FAIL; in=FAIL
  (( PEAK[$a] > MIN[$a] )) && out=PASS
  (( final <= MIN[$a] )) && in=PASS
  printf '   %-10s scale-out %s (%s -> %s, max %s)   scale-in %s (now %s)\n' \
    "$a" "$out" "${MIN[$a]}" "${PEAK[$a]}" "${MAX[$a]}" "$in" "$final"
  [ "$out$in" = PASSPASS ] || rc=1
done
exit "$rc"
