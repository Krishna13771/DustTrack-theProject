# UC07 viva preparation

Short, accurate answers, tied to what DustTrack actually does. "In DustTrack" points to the file or evidence to show.

## EKS and Kubernetes architecture

**1. What does EKS manage, and what do you manage?**
AWS runs the control plane (API server, etcd, scheduler, controller manager) across multiple AZs, patches it and backs up etcd.
I manage the worker nodes (through a managed node group), add-ons, workloads, networking policy and IAM.

**2. Control plane vs worker nodes?**
The control plane stores desired state and makes decisions (scheduling, reconciliation). Worker nodes run the kubelet, kube-proxy and the
container runtime and actually run pods. In DustTrack: 2 × m7i-flex.large nodes in private subnets, one per AZ.

**3. Managed node group vs self-managed nodes vs Fargate?**
Managed node group: AWS creates the Auto Scaling group and launch template, drains nodes on upgrades. Self-managed: you do all of that.
Fargate: no nodes, one micro-VM per pod, but no DaemonSets, no EBS volumes. I need EBS (model) and DaemonSets (CloudWatch agent), so managed nodes.

**4. Pod, ReplicaSet, Deployment?**
A pod is one or more containers sharing network and volumes. A ReplicaSet keeps N identical pods running. A Deployment manages
ReplicaSets: each template change creates a new ReplicaSet and the Deployment shifts pods from the old to the new one (rolling update).

**5. What happens when you delete a pod?**
The ReplicaSet controller sees fewer pods than desired and creates a new pod (new name, maybe another node). That is reconciliation.
Recorded: `evidence/11-self-healing/` (15/15 requests OK).

**6. Container restart vs pod replacement?**
If a container's process dies or its liveness probe fails, the kubelet restarts the container in the same pod (restart count +1, same
pod name). If the pod itself is deleted or its node fails, the controller creates a new pod. The recorded crash and self-heal runs in `docs/evidence/11-self-healing/` show both.

## Services, Ingress and networking

**7. Service types and which you use?**
ClusterIP (internal virtual IP), NodePort, LoadBalancer. All DustTrack Services are ClusterIP; the only public entry is the Ingress.
The ResourceQuota also allows 0 LoadBalancer and 0 NodePort Services, so one cannot be created by mistake.

**8. How does traffic reach a pod?**
Browser → WAF → ALB (public subnets) → directly to frontend pod IPs (target type `ip`, possible because the VPC CNI gives pods VPC IPs)
→ Nginx proxies `/api` to the `backend` ClusterIP Service → kube-proxy routes to the backend pod.

**9. What does the AWS Load Balancer Controller do?**
It watches Ingress objects and creates/updates the ALB, listeners, rules, target groups and the WAF association, and registers pod IPs as
targets. It runs with an IRSA role scoped to ELB/EC2 APIs.

**10. What is the pod readiness gate and why do you need it?**
With it, a new pod only counts as Ready once the ALB reports it healthy. Without it, Kubernetes could remove old pods before the ALB
sends traffic to new ones, which causes failed requests during a rollout. Together with `preStop` and a 30 s deregistration delay this gave 0 failed requests.

**11. Public vs private subnets?**
Public subnets route to an internet gateway (ALB, NAT gateway). Private subnets route outbound through the NAT gateway and have no inbound
path from the internet: the nodes live there.

**12. Why a NAT gateway, and why only one?**
Nodes need outbound access (ECR, Docker Hub for Ollama, Cognito, AWS APIs). One NAT saves ≈ USD 41/month; the trade-off is that an
outage in that AZ stops outbound traffic. For production: one per AZ (`single_nat_gateway = false`).

**13. What do your NetworkPolicies enforce?**
Default deny ingress and egress for the namespace, then only: ALB → frontend, frontend → backend, backend → AI service, AI service → Ollama,
DNS to CoreDNS, backend → Cognito (HTTPS), Ollama → internet (model download), and the HPA demo's load generator → frontend.
Nothing else can talk to Ollama (`charts/dusttrack/templates/networkpolicies.yaml`, 13 policies).

## Scaling, probes and rollouts

**14. How does HPA work?**
Every 15 s it reads pod CPU from metrics-server and computes `desired = ceil(current × currentUtil / target)`, within min/max. Frontend:
60 % target, 2-6 replicas; AI service: 2-4. Scale-down has a 120 s stabilisation window to avoid flapping. Recorded: 2 → 5 → 2.

**15. Why doesn't HPA scale the backend or Ollama?**
Backend: scales 2-4 (its data is in Amazon RDS). Ollama loads one model per pod from a RWO volume and is CPU-bound;
more replicas would need more nodes (or GPUs). Both are documented limitations with a clear next step (RDS/DynamoDB + S3).

**16. Why do requests matter for HPA?**
HPA utilisation is measured against the CPU **request**. Without requests the HPA cannot compute utilisation.

**17. Startup vs readiness vs liveness probes?**
Startup: holds off the other probes until the app has started (Ollama loading a model). Readiness: if failing, the pod is removed from
Service endpoints but not restarted. Liveness: if failing, the kubelet restarts the container. DustTrack's Ollama readiness requires the model to be present.

**18. How does a rolling update work with maxSurge 1, maxUnavailable 0?**
Kubernetes creates one extra new pod, waits until it is Ready, then removes one old pod, and repeats. Capacity never drops below the desired count.

**19. How do you roll back?**
`kubectl rollout undo deployment/<name>` scales the previous ReplicaSet back up (rolling); Argo CD then shows the app as
OutOfSync (Q65). The GitOps way is `git revert` of the release commit, which Argo CD deploys; the pipeline does that automatically if
the rollout or the smoke test fails. Recorded: `evidence/09-rolling-update/` and `evidence/10-rollback/`.

**20. What happens if you deploy an image tag that does not exist?**
New pods get ImagePullBackOff and never become Ready, so with `maxUnavailable: 0` no old pod is removed: users are unaffected. Then
`rollout undo`. Recorded in `docs/evidence/10-rollback/`.

**21. What does a PodDisruptionBudget protect against?**
Voluntary disruptions (node drain, upgrade): `minAvailable: 1` for frontend and AI service means a drain cannot evict the last pod. It
does not protect against crashes; replicas and probes do.

## AWS services, IAM and security

**22. ECR: why immutable tags?**
A tag always means the same image digest, so a rollout or rollback is reproducible and nobody can overwrite a deployed version. CI tags
images `sha-<commit>`; scan on push and lifecycle policies are on.

**23. What is IRSA?**
IAM Roles for Service Accounts: the cluster's OIDC provider lets a pod's service-account token be exchanged for temporary credentials of
one IAM role (STS AssumeRoleWithWebIdentity). Each controller gets only its own permissions; nodes do not need broad IAM rights.

**24. How does GitHub Actions authenticate to AWS?**
GitHub's OIDC token is exchanged for a short-lived role session. The role trust policy only accepts this repository, two branches and the
`eks-dev` environment. No AWS keys are stored in GitHub.

**25. How do users authenticate?**
Amazon Cognito user pool (admin-created users, no self sign-up). The backend calls `InitiateAuth`, returns the ID token, and on every
request verifies the RS256 signature against the pool's JWKS, issuer, audience, `token_use` and expiry. Groups map to roles: inspector
uploads, supervisor reviews (wrong role → 403).

**26. How are secrets delivered?**
Secrets Manager (KMS-encrypted) → External Secrets Operator (IRSA, read-only on that one secret) → Kubernetes Secret → env vars. EKS
encrypts Kubernetes Secrets in etcd with its own KMS key.

**27. Where is data encrypted?**
In transit: TLS 1.2/1.3 at the ALB. At rest: KMS for EKS secrets, Secrets Manager, EFS, CloudWatch logs and CloudTrail; EBS volumes encrypted.

**28. Why is the certificate self-signed?**
There is no domain. ACM can only issue public certificates for domains I control, so Terraform imports a self-signed certificate. Traffic
is encrypted; browsers warn because no public CA vouches for it.

**29. What does WAF block?**
AWS managed rule groups (IP reputation, known bad inputs, common rule set) and a rate limit of 2000 requests per 5 minutes per IP.

## Storage

**30. EFS vs EBS?**
EBS: block storage, one AZ, attached to one node (ReadWriteOnce), fast; used for the model. EFS: NFS, multi-AZ, many pods
at once (ReadWriteMany); used for photos that the backend writes and the AI service reads.

## Terraform

**31. Why remote state and locking?**
State maps code to real resources. Remote (S3, encrypted, versioned) so it is shared and recoverable; locking (S3 lock file) so two applies
cannot corrupt it.

**32. How are modules structured?**
14 modules with inputs/outputs (network, ecr, cicd, kms, cognito, secrets, cluster, storage, tls, waf, platform, gitops, monitoring, governance).
Outputs flow between modules, for example `network.private_subnet_ids` → `cluster`.

**33. What does `terraform plan` guarantee?**
Only what Terraform intends to change. The apply can still fail (quotas, capacity, eventual consistency), which is why the deployment has verification gates.

## Monitoring

**34. What does Container Insights collect?**
Node, pod and container metrics (CPU, memory, restarts, running pods) through the CloudWatch agent add-on, plus container logs through
Fluent Bit into `/aws/containerinsights/<cluster>/application`.

**35. Which alarms exist?**
8: node CPU > 80 %, node memory > 85 %, failed nodes, container restarts per workload (4), Ollama not running. All notify SNS → e-mail.

## Well-Architected, cost and trade-offs

**36. Biggest cost drivers and how you control them?**
Nodes, EKS control plane, NAT gateway (≈ USD 0.48/hour) plus RDS Multi-AZ (≈ USD 0.05/hour). Controls: Free Tier node type, single NAT, Budget alerts, tags, and destroying the stack after the demo.

**37. Why is AI inference slow?**
3B vision model on 2 vCPUs (1 physical core) without a GPU: ≈ 1,600 prompt tokens and ≈ 5 tokens/s of output, ≈ 2 minutes. A GPU node
would cut it to seconds but is not available on this account. Image downscaling did not help because Ollama uses a fixed image-token budget.

**38. What would you change for production?**
S3 instead of EFS for photos, a GPU node group or a managed model endpoint, one NAT per AZ, a real
domain with an ACM certificate, a private API endpoint, image signing with admission control, and separate staging/prod environments.

**39. Why EKS rather than ECS for this?**
The brief asks for Kubernetes. It also gives portable manifests, HPA, PDBs, NetworkPolicies and a large ecosystem (LB controller,
External Secrets). ECS would be simpler for a small team but is AWS-specific.

**40. What did you personally do?**
Everything on the branch `dusttrack-eks-deployment` (all 45 commits, mine): the three services and their tests, Dockerfiles,
Kubernetes manifests, the 14 Terraform modules and the environment/bootstrap configuration, the CI/CD workflows, security controls,
monitoring, scripts, the live deployments and the recorded evidence. The earlier serverless prototype on `main` (Lambda backend,
first frontend demo) had commits from two teammates; it was retired (DEVELOPMENT_DECISIONS D1) and none of it runs on EKS.

## CI/CD details

**41. How does GitHub Actions get into AWS without access keys?**
OIDC. GitHub signs a short-lived token for each run naming the repository, branch and environment. IAM trusts GitHub's issuer and lets
only this repository, the branches `dusttrack-eks-deployment` and `main`, and the environment `eks-dev` assume
`dusttrack-dev-github-actions`. The credentials expire after about an hour; nothing is stored in GitHub.

**42. What can the pipeline do inside the cluster, and how did you check it?**
An EKS access entry maps its role to the group `dusttrack-deployers`, which since the move to GitOps has only the **`view`** role
in namespace `dusttrack`: it can watch rollouts, nothing else (no changes, no secrets, no Argo CD objects). Checked with
`kubectl auth can-i ... --as-group=dusttrack-deployers` (get/list yes, patch/create/delete no). Before GitOps it had `edit`; a
server-side dry-run then showed it could not apply the ResourceQuota and LimitRange, so they moved into Terraform: the pipeline
should never be able to raise its own limits. Today a test fails if the chart contains a kind the Argo CD AppProject would reject.

**43. What happens if a deployment from the pipeline is bad?**
After the release commit, CI waits (up to 15 minutes) until Argo CD has rolled the new image out to backend, ai-service and frontend
(`kubectl rollout status`), then a smoke test calls `/healthz` and `/api/health` through the ALB. If either fails, the job
`git revert`s the release commit and Argo CD deploys the previous tag. Frontend and ai-service use
`maxUnavailable: 0`, so their old pods are never removed before new ones are ready and users keep being served (recorded: failed
deploy with a missing image tag, `evidence/10-rollback`). The backend now uses a rolling update with 2+ pods (database in RDS),
so a backend change has a short API gap. There is also a manual `rollback.yml` workflow (list versions per deployment, then roll back one deployment or the whole release).

## More Kubernetes, AWS and design questions

**44. How do pods find each other (service discovery)?**
Each Service gets a stable virtual IP and a DNS name from CoreDNS: `backend.dusttrack.svc.cluster.local`, short `backend` inside the
namespace. Nginx proxies to `http://backend:8000`, the backend calls `http://ai-service:8001`, the AI service calls
`http://ollama-inference:11434`. kube-proxy forwards the Service IP to a ready pod. Pod IPs change; Service names do not.

**45. ClusterIP vs NodePort vs LoadBalancer - and why none of yours is NodePort/LoadBalancer?**
ClusterIP is reachable only inside the cluster; NodePort opens a port on every node; LoadBalancer asks AWS for a load balancer per
Service. All four DustTrack Services are ClusterIP. The single public entry is the Ingress → ALB. The namespace ResourceQuota sets
`services.loadbalancers: 0` and `services.nodeports: 0`, so nobody can expose a Service by accident.

**46. Ingress vs ALB?**
The Ingress is a Kubernetes object that *describes* routing (host/path → Service, TLS, annotations). The ALB is the AWS load balancer
that *does* it. The AWS Load Balancer Controller watches the Ingress and creates/updates the ALB, listeners, target group and WAF
association. Without the controller the Ingress would do nothing.

**47. What is metrics-server, and how is it different from Container Insights?**
metrics-server collects current CPU/memory from each kubelet and serves the Metrics API that `kubectl top` and the HPA read; it keeps
no history. Container Insights (CloudWatch agent + Fluent Bit) ships metrics and logs to CloudWatch, where they are stored, graphed and
alarmed on. The HPA does not use CloudWatch.

**48. ECR vs Docker Hub?**
ECR is private, in the same region as the nodes (fast pulls, no rate limits, no internet egress for app images), uses IAM (node role
pulls, CI role pushes - no registry passwords), scans on push, supports immutable tags and lifecycle policies. Docker Hub would need
credentials for private images and has pull limits. Public base images (python, nginx, ollama) still come from Docker Hub.

**49. Security groups vs NetworkPolicies?**
Security groups are AWS firewalls on network interfaces (ALB, nodes, EFS): e.g. only the ALB may reach the frontend port, only nodes
may reach EFS. NetworkPolicies are Kubernetes firewalls between **pods**, enforced by the VPC CNI on the node: e.g. only the AI service
may reach Ollama, even though both run on the same nodes. DustTrack uses both layers.

**50. What do SNS and KMS do in DustTrack?**
SNS is the topic `dusttrack-dev-alarms`: CloudWatch alarms publish to it, it e-mails the subscriber. KMS holds customer-managed keys
that encrypt EKS Secrets in etcd, Secrets Manager, EFS, the Container Insights log groups, CloudTrail and the SNS topic. Lesson learnt:
CloudWatch alarms cannot publish to a topic encrypted with the AWS-managed `alias/aws/sns` key; alarm e-mails failed silently until the
topic was switched to the CMK with a key policy for `cloudwatch.amazonaws.com`.

**51. Is a Kubernetes Secret encrypted?**
In the API a Secret is only base64-encoded - anyone who may read it sees the value. DustTrack protects it by (1) envelope encryption of
Secrets in etcd with a KMS key, (2) RBAC: app pods do not mount a service-account token, and the CI role is limited to the namespace,
(3) the source of truth is Secrets Manager, synced by External Secrets, so nothing secret is in Git.

**52. Why did the backend move from SQLite to RDS, and what changed?**
SQLite on a ReadWriteOnce EBS volume allowed one backend pod only (`Recreate`, a short API gap on every release). Since 2026-12-14
the data is in Amazon RDS for PostgreSQL, Multi-AZ: the backend is stateless, runs 2-4 replicas (HPA, PDB, rolling updates without
a gap), and the database has managed backups (7 days) and automatic failover. Credentials: an app role with its own password in
Secrets Manager; the master password is managed and rotated by RDS. The old data was imported once by the db-setup Job.

**53. Why does Ollama have only one replica?**
The model (3.2 GB) lives on a ReadWriteOnce EBS volume and needs ~5 GiB RAM; a second replica would need its own copy and would not
fit on 8 GiB nodes next to the other pods. One Ollama pod processes one request at a time (`OLLAMA_NUM_PARALLEL=1`), so throughput is
about one photo per 2-3 minutes. Scaling it means GPU nodes or larger nodes and the model baked into the image or on shared storage.

**54. Why EKS and not just one EC2 instance running Docker Compose?**
One instance is one failure domain: an instance or AZ failure stops everything, updates mean downtime, and scaling means a bigger
instance. On EKS, crashed containers restart, stateless services run on two nodes in two AZs and scale with load, releases roll out
pod by pod and roll back with one command, and pods are isolated by NetworkPolicies. A Compose version for local development lives on branch `local-setup`.

**55. How do you show environment parity without paying for a second cluster?**
`infra/environments/dev` and `prod` use the same Terraform modules with different values (CIDR, AZ count, NAT per AZ, node counts,
CI trust) and different state keys. `dev` is deployed; for `prod` a read-only `terraform plan` shows 160 resources to add, including 3
NAT gateways over 3 AZs, and reuses dev's ECR repositories ("build once, promote"). Applying it is one command (`TF_ENV=prod up.sh`).

**56. What is configuration drift and how did you find some?**
Drift is when the real infrastructure, or what the code would produce, differs from what was reviewed. `terraform plan
-detailed-exitcode` returns 2 when there are changes. During the final audit a plan suddenly wanted to update CoreDNS: the add-ons
used "latest version", and AWS had published a new build. Fix: pin every add-on version, so the same code always gives the same
cluster; upgrades are now deliberate.

**57. Who runs Terraform, with which permissions?**
Today an IAM user (not root) with AdministratorAccess, from the operator's laptop; never CI. `infra/bootstrap` defines a dedicated
role limited to the platform's services, the region and the project's name prefixes, and explicitly denies creating users or access
keys. It passed IAM Access Analyzer and 22 policy-simulator checks and was applied on 2026-12-13; the GitHub Infrastructure (create/destroy)
workflow uses it (OIDC, environment `infra-destroy` only), and a read-only plan of the whole platform ran with it without errors.
Switching day-to-day Terraform to it changes the cluster's admin access entry, so it is planned for after the demo.

**58. Which Well-Architected trade-offs did you make on purpose?**
Cost over reliability in dev: one NAT gateway, Free Tier nodes, single-replica stateful services. Simplicity over performance: CPU
inference instead of a GPU the account does not allow. Security over convenience: private nodes and namespace-only CI rights; the one
exception is the public (IAM-authenticated) EKS endpoint so GitHub-hosted runners can deploy.

**59. Your first real pipeline deploy failed. Why, and how did you fix it?**
The build jobs could not sign in to AWS: `AssumeRoleWithWebIdentity` was denied. CloudTrail showed the subject GitHub actually sent:
`repo:parth1234560@71459513/DustTrack-theProject@1410885009:ref:refs/heads/dusttrack-eks-deployment` - GitHub now includes the
owner and repository **ids**. The role trusted only `repo:parth1234560/DustTrack-theProject:...`. I confirmed the ids with the GitHub
API, changed the trust in Terraform to the id-pinned subjects only (plan: 1 changed, 0 added, 0 destroyed; same role ARN), and re-ran
the pipeline: every job green, then the E2E test passed 23/23. The ids are also safer: a new repository with the same name would
have different ids and could not use the role.

## GitOps with Argo CD (added 2026-12-12)

**60. Is your deployment push-based or pull-based?**
Pull-based (GitOps) for the application. GitHub Actions builds, scans and pushes the images, then only commits the new tag to
`charts/dusttrack/values-dev.yaml`. Argo CD runs inside the cluster, checks Git every 60 seconds, renders the Helm chart and applies
the difference. Infrastructure is still applied by an operator with Terraform after reading the plan. Until 2026-12-12 the pipeline
pushed with `kubectl apply` (run 48939842573); the first GitOps release was run 49003775264.

**61. Why Argo CD, and why not keep `kubectl apply` in CI?**
Git becomes the single source of truth: what runs is what is in the repository, every release is a commit, and rollback is a revert.
CI no longer needs write access to the cluster (only `view`). Argo CD shows drift, history and health in a UI. It is free, open
source and a CNCF graduated project. Flux CD would also work; Argo CD has the UI that helps in the demo.

**62. Why a Helm chart instead of plain manifests or Kustomize?**
One package for the whole application with per-environment values (`values-dev.yaml`, `values-prod.yaml`: account, cluster name,
image tag, HPA limits), `required` checks for missing values, and native support in Argo CD. Values that Terraform creates and that
change on every rebuild (certificate and WAF ARNs) are passed by Terraform as Helm parameters, so Git never holds them.

**63. How is Argo CD itself installed, and how is it restricted?**
By Terraform (`infra/eks/modules/gitops`) with the official `argo-cd` and `argocd-apps` Helm charts at pinned versions. Its AppProject
`dusttrack` allows one source repository and one destination namespace, no cluster-scoped objects, and blocks ResourceQuota,
LimitRange, Role and RoleBinding. The UI is not exposed (ClusterIP, reached with `kubectl port-forward`), anonymous access and
web-terminal exec are disabled, and unused parts (Dex, notifications, ApplicationSet) are off to save memory.

**64. How does CI know that Argo CD has finished deploying?**
`scripts/eks/wait-for-release.sh` polls the Deployments (read-only) until backend, ai-service and frontend all use the new tag, then
runs `kubectl rollout status`. Only then the smoke test runs. CI never needs Argo CD's API.

**65. Self-heal is off. Why, and what happens after `kubectl rollout undo`?**
UC07 asks for rollback with kubectl. With self-heal on, Argo CD would revert my kubectl change within seconds. With it off, the undo
works (recorded: 86/86 requests OK), Argo CD marks the app OutOfSync and shows the drifted Deployment, and a sync returns to the
version in Git (103/103 OK). In production I would turn self-heal on and roll back only with Git.

**66. How do you roll back in GitOps?**
Revert the release commit (`git revert`), or run the Rollback workflow, which does exactly that or pins an earlier `sha-` tag. Argo CD
deploys the older tag with a normal rolling update. Images are immutable in ECR, so an old tag is still the same bytes.

**67. Why polling every 60 seconds and not a webhook?**
A webhook needs an endpoint reachable from GitHub, so the Argo CD server would have to be public. Polling keeps it private. The cost
is up to one minute of delay, which CI absorbs by waiting for the rollout.

**68. Could Argo CD delete your data volumes?**
No. Pruning is on for normal objects, but the PVCs carry `helm.sh/resource-policy: keep` and Argo CD `Delete=false,Prune=false`, and the
Application has no deletion finalizer, so removing the Application or a sync never deletes the model, database or photo volumes.

**69. Anything go wrong while installing Argo CD?**
The network dropped in the middle of `terraform apply`. Terraform could not upload the new state and left `errored.tfstate` and a
lock. I compared it with the remote state: the only difference was the 4 RBAC changes that had already been applied. I removed the
stale lock with `terraform force-unlock`, uploaded the saved state with `terraform state push` (S3 versioning kept the older one),
and the next plan showed only the two Helm releases still missing, which I applied. Nothing was recreated.

## Application changes (added 2026-12-13)

**70. Why are the backend and the AI service two services and not one?**
They do different work. The backend answers many fast requests (sign-in, roads, uploads, database); one AI assessment takes minutes
and a full CPU. Separate, a slow or crashed AI never blocks sign-in or dashboards (the inspection becomes `FAILED` and can be
retried), each has its own replicas, HPA, resource limits and release, and the AI service never touches the database or user
accounts; NetworkPolicies let only the backend call it and only it call Ollama. The cost is one more image, deployment and network
hop; for a small app one service would also work, but slow, heavy AI work is exactly the case where the split pays off.

**71. Who decides which roads are inspected?**
Supervisors. `POST /api/segments` is supervisor-only (403 for inspectors, 401 without a token), validates the input, rejects a
duplicate name in the same ward with 409 `SEGMENT_EXISTS`, and assigns the next id (`SEG-0xx`) inside one PostgreSQL transaction holding an advisory lock (safe with several backend pods). The
inspector's list tags roads with no inspection yet as *To inspect*.

**72. The first photo used to fail. Why, and what did you change?**
Two causes. (1) Ollama loaded the 3 GB model only on the first request, so that photo paid the load and passed the 240 s limit: now
the model is loaded when Ollama starts and kept (`keep_alive -1`), and the pod is Ready only after that. (2) The page stopped waiting
after 120 s while inference on EKS takes about 2 min 20 s, so a photo that succeeded looked failed: now the page waits up to 6
minutes (longer than the backend's 5-minute limit), shows the elapsed time, and *My inspections* refreshes itself.
