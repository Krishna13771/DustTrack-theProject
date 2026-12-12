#!/usr/bin/env bash
# Render the Helm chart (charts/dusttrack) for a real cluster, exactly as Argo CD renders it.
#   AWS_ACCOUNT_ID=... AWS_REGION=... ACM_CERTIFICATE_ARN=... WAF_ACL_ARN=... IMAGE_TAG=sha-abc1234 scripts/eks/render.sh > rendered.yaml
# Used by deploy.sh (manual deploy without Argo CD), down.sh (delete the app before terraform destroy)
# and the tests. CHANGE_CAUSE (optional) shows up in "kubectl rollout history".
source "$(dirname "$0")/common.sh"
need helm
: "${AWS_ACCOUNT_ID:?set AWS_ACCOUNT_ID}" "${AWS_REGION:?set AWS_REGION}" "${ACM_CERTIFICATE_ARN:?set ACM_CERTIFICATE_ARN}" "${WAF_ACL_ARN:?set WAF_ACL_ARN}"
CLUSTER_NAME="${CLUSTER_NAME:-dusttrack-dev}"   # names the ALB: <CLUSTER_NAME>-alb
VALUES="${VALUES_FILE:-$ROOT/charts/dusttrack/values-${TF_ENV:-dev}.yaml}"
[ -f "$VALUES" ] || VALUES="$ROOT/charts/dusttrack/values-dev.yaml"

args=(--namespace "$NS" -f "$VALUES"
  --set-string "aws.accountId=${AWS_ACCOUNT_ID}" --set-string "aws.region=${AWS_REGION}"
  --set-string "clusterName=${CLUSTER_NAME}"
  --set-string "ingress.certificateArn=${ACM_CERTIFICATE_ARN}" --set-string "ingress.wafAclArn=${WAF_ACL_ARN}")
# Without IMAGE_TAG the tag in the values file (the one Argo CD deploys) is used.
[ -n "${IMAGE_TAG:-}" ] && args+=(--set-string "image.tag=${IMAGE_TAG}")
[ -n "${CHANGE_CAUSE:-}" ] && args+=(--set-string "changeCause=${CHANGE_CAUSE}")

helm template dusttrack "$ROOT/charts/dusttrack" "${args[@]}"
