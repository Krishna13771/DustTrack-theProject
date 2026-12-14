#!/usr/bin/env bash
# Tear everything down after the demo and record clean-up evidence.
#   scripts/eks/down.sh                dev
#   TF_ENV=prod scripts/eks/down.sh    another environment from infra/environments/
# Order matters: the ALB and EBS volumes are created by Kubernetes controllers,
# not by Terraform, so the app is removed first and the controllers delete them.
source "$(dirname "$0")/common.sh"
need terraform aws kubectl
tf_init >/dev/null
load_outputs

# Non-interactive use (GitHub "Destroy" workflow): CONFIRM_DESTROY=destroy
answer="${CONFIRM_DESTROY:-}"
[ -n "$answer" ] || read -r -p "Destroy the DustTrack EKS platform '$TF_ENV' ($CLUSTER_NAME) in $AWS_ACCOUNT_ID/$AWS_REGION? Type 'destroy': " answer
[ "$answer" = "destroy" ] || die "aborted"

log "Stop Argo CD from re-creating the app (delete its Application, keep the objects for the next step)"
kubectl -n argocd delete application.argoproj.io dusttrack --cascade=orphan --ignore-not-found --timeout=2m || true

# Everything the app owns lives in its namespace (the Argo CD AppProject allows nothing else), so it is
# deleted by kind, not from a rendered chart. The controllers that clean up in AWS need the network, IAM
# roles and EFS that Terraform deletes next, so this step must really finish: errors stop the script.
if kubectl get namespace "$NS" >/dev/null; then
  log "Delete the Ingress (the AWS Load Balancer Controller deletes the ALB)"
  kubectl -n "$NS" delete ingress --all --ignore-not-found --timeout=10m

  log "Delete the workloads"
  kubectl -n "$NS" delete hpa,deployments,statefulsets,daemonsets,cronjobs,jobs --all --ignore-not-found --timeout=5m
  # A pod can hang in Terminating (e.g. its EFS mount is already gone after an interrupted destroy) and
  # would block the namespace for ever. The nodes are deleted anyway, so drop such pods from the API.
  if ! kubectl -n "$NS" wait --for=delete pod --all --timeout=3m; then
    echo "  pods still terminating - force deleting them"
    kubectl -n "$NS" delete pods --all --ignore-not-found --force --grace-period=0
  fi

  log "Delete the External Secrets objects (while their operator still runs and can clear the finalizers)"
  for kind in externalsecrets secretstores; do
    if kubectl get crd "$kind.external-secrets.io" >/dev/null 2>&1; then
      kubectl -n "$NS" delete "$kind.external-secrets.io" --all --ignore-not-found --timeout=2m
    fi
  done

  log "Delete the volumes (PVCs -> EBS volumes and EFS access points)"
  kubectl -n "$NS" delete pvc --all --ignore-not-found --timeout=5m
  # The CSI drivers delete the AWS volumes after the PVCs are gone; Terraform removes the drivers next.
  kubectl wait --for=delete pv --all --timeout=3m || echo "  some volumes are still being deleted - check the clean-up report"
else
  # Only "not found" may be skipped; an unreachable cluster must not look like an empty one.
  kubectl get namespace kube-system >/dev/null || die "cannot reach the cluster $CLUSTER_NAME"
  echo "Namespace $NS does not exist - no application to delete"
fi

log "Wait for the load balancer to disappear"
left=""
for _ in $(seq 1 30); do
  left="$(aws elbv2 describe-load-balancers --region "$AWS_REGION" \
    --query "LoadBalancers[?contains(LoadBalancerName, 'dusttrack') || contains(LoadBalancerName, 'k8s-dusttrac')].LoadBalancerName" --output text)"
  [ -z "$left" ] && break
  echo "  still present: $left"; sleep 10
done
# The ALB holds the certificate, the WAF, the public subnets and the internet gateway: with it in place
# "terraform destroy" retries for 20 minutes and leaves the platform half deleted.
[ -z "$left" ] || die "load balancer $left still exists - stopped before terraform destroy, see: kubectl -n kube-system logs deploy/aws-load-balancer-controller"

log "Terraform destroy"
terraform -chdir="$TF_DIR" destroy -input=false -auto-approve "$TF_VAR_FILE"

log "Clean-up evidence"
mkdir -p "$ROOT/docs/evidence/13-cleanup"
evidence="$ROOT/docs/evidence/13-cleanup/cleanup-$(date +%Y%m%d-%H%M%S).txt"
{
  echo "DustTrack clean-up check - $(date -u +%Y-%m-%dT%H:%M:%SZ) - account $AWS_ACCOUNT_ID region $AWS_REGION"
  echo "--- EKS clusters";            aws eks list-clusters --region "$AWS_REGION" --output text
  echo "--- Load balancers (dusttrack / k8s-*)";  aws elbv2 describe-load-balancers --region "$AWS_REGION" --query "LoadBalancers[?starts_with(LoadBalancerName,'k8s-') || contains(LoadBalancerName,'dusttrack')].LoadBalancerName" --output text
  echo "--- EBS volumes from PVCs";   aws ec2 describe-volumes --region "$AWS_REGION" --filters "Name=tag:kubernetes.io/created-for/pvc/namespace,Values=$NS" --query 'Volumes[].VolumeId' --output text
  echo "--- RDS instances (dusttrack)"; aws rds describe-db-instances --region "$AWS_REGION" --query "DBInstances[?starts_with(DBInstanceIdentifier,'dusttrack')].DBInstanceIdentifier" --output text
  echo "--- RDS final snapshots KEPT on purpose (Infrastructure -> destroy, rds_final_snapshot=yes)"; aws rds describe-db-snapshots --snapshot-type manual --region "$AWS_REGION" --query "DBSnapshots[?starts_with(DBSnapshotIdentifier,'dusttrack')].DBSnapshotIdentifier" --output text
  echo "--- NAT gateways (available)"; aws ec2 describe-nat-gateways --region "$AWS_REGION" --filter "Name=state,Values=available" "Name=tag:Project,Values=dusttrack" --query 'NatGateways[].NatGatewayId' --output text
  echo "--- Resources still tagged Project=dusttrack, UseCase=UC07"
  aws resourcegroupstaggingapi get-resources --region "$AWS_REGION" --tag-filters Key=UseCase,Values=UC07 --query 'ResourceTagMappingList[].ResourceARN' --output text
} | tee "$evidence"
echo "Saved: $evidence  (empty sections = nothing left; ECR repos are deleted too)"
