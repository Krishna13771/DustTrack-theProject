# UC07 rubric mapping (70 marks)

For each criterion: **what** was built, **why**, **where** it lives, **how to demonstrate** it live, and **where the evidence** is.
Gaps and their status: [ESE_UC07_GAP_ANALYSIS.md](ESE_UC07_GAP_ANALYSIS.md). Evidence index: [evidence/README.md](evidence/README.md).

## A. Problem understanding and architecture design (8)

* **What:** the platform team's question "can we run containerised microservices on Kubernetes on AWS with self-healing, scaling and
  safe rollouts?", answered with a real 3-service application plus a model server on EKS.
* **Why this architecture:** managed control plane (no etcd to run), managed node group in private subnets over 2 AZs, one public
  entry point (ALB + WAF), and stateless services scaled by HPA.
* **Where:** [UC07_SUBMISSION.md §1-3](UC07_SUBMISSION.md), [architecture diagrams](evidence/01-architecture/architecture.md),
  [DEVELOPMENT_DECISIONS.md](DEVELOPMENT_DECISIONS.md).
* **Demonstrate:** walk the diagram: browser → WAF → ALB (public subnets) → frontend pods (private subnets) → backend → AI → Ollama.

**Well-Architected pillars**

| Pillar | How DustTrack addresses it |
| --- | --- |
| Operational excellence | Everything is code (Terraform + Helm chart), GitOps with Argo CD; CI/CD with smoke test and auto-rollback; runbook; evidence scripts |
| Security | OIDC + IRSA (no keys), Cognito, WAF, TLS, KMS, Secrets Manager, default-deny NetworkPolicies, PSA, scanning |
| Reliability | 2 AZs, ≥ 2 replicas + PDBs + topology spread for stateless services, probes, self-healing, zero-downtime rollouts |
| Performance efficiency | HPA on CPU, right-sized requests, quantised 3B model (Q4_K_M), metrics-server |
| Cost optimisation | Free Tier node type, single NAT, Budget alerts, tags, 7-day log retention, destroy after the demo |
| Sustainability | small nodes run near full use; no idle GPU; environment exists only while needed |

## B. Correct implementation of AWS services (12)

* **What:** EKS 1.36, managed node group (EC2), VPC (public/private, NAT), IAM (roles, OIDC, IRSA, access entries), ECR, ALB via the
  AWS Load Balancer Controller, Container Insights, plus Cognito, WAF, EFS, EBS, Secrets Manager, KMS, SNS, CloudTrail.
* **Where:** `infra/eks/modules/*`, `charts/dusttrack/`.
* **Demonstrate:** `kubectl get nodes -L topology.kubernetes.io/zone`, `kubectl -n dusttrack get deploy,svc,ingress` (cluster, node group, add-ons, nodes per AZ, ECR images, workloads, Services all ClusterIP,
  Ingress); EC2 → Target groups (ALB, listeners, healthy targets = pod IPs) and the WAF association; sign in and assess a photo.
* **Evidence:** `evidence/02-aws-infrastructure/`, `evidence/14-live-redeployment/`.

## C. Infrastructure as Code and automation (10)

* **What:** 14 Terraform modules, 35 typed variables (16 with validation rules), dev/prod environment files (`infra/environments/`), a bootstrap config for state and a least-privilege Terraform role (`infra/bootstrap/`, applied 2026-12-13, used by the Infrastructure workflow, create / destroy), S3 remote state (encrypted, versioned, S3-native locking), outputs consumed by
  scripts; one command to create (`up.sh`), one to destroy (`down.sh`, with a leftover check).
* **Why:** repeatable, reviewable infrastructure; create and destroy on demand to control cost.
* **Where:** `infra/eks/`, `scripts/eks/`.
* **Demonstrate:** `terraform -chdir=infra/eks state list | wc -l`; `terraform plan` shows no changes on the running stack.
* **Evidence:** `evidence/03-terraform/` (plan of 152 resources), `evidence/13-cleanup/` (152 destroyed).

## D. CI/CD pipeline and deployment strategy (10)

* **What:** GitHub Actions: test → security scan → build per service (Trivy image gate, CycloneDX SBOM) → push to ECR with immutable
  `sha-<commit>` tags → release commit of the tag to the Helm values (environment `eks-dev`) → **Argo CD** pulls and rolls out
  (GitOps) → CI waits read-only for the new image and `rollout status` → smoke test through the ALB → automatic `git revert` on
  failure → release report. Concurrency group prevents overlapping releases; actions pinned to commit SHAs. CI has only `view` in
  the cluster.
* **Rolling strategy:** `maxSurge 1`, `maxUnavailable 0`, ALB pod readiness gate, `preStop` drain, 30 s deregistration delay.
* **Where:** `.github/workflows/pipeline.yml`, `rollback.yml`, `infra.yml`; Helm chart `charts/dusttrack/` (`templates/{frontend,backend,ai-service,ollama}.yaml`, `values-dev.yaml`); Argo CD in `infra/eks/modules/gitops`; [GITOPS_ARGOCD.md](GITOPS_ARGOCD.md).
* **Demonstrate:** a commit → pipeline → `release(dev):` commit → Argo CD Synced/Healthy (run 49003775264); `kubectl rollout undo` → Argo CD OutOfSync → sync back to Git (86/86 and 103/103 OK); recorded rollout + undo (0 failed requests) and failed rollout (bad tag; old pods keep serving; undo) in `docs/evidence/09-*` and `10-*`.
* **Evidence:** `evidence/05-cicd/` (incl. `2026-12-12-gitops-argocd.txt`, `2026-12-12-gitops-e2e.txt`), `evidence/09-rolling-update/` (incl. `2026-12-12-gitops-kubectl-undo-and-resync.txt`), `evidence/10-rollback/`.

## E. Security and DevSecOps (8)

* **What:** no long-lived keys (OIDC for CI, IRSA for pods); least-privilege CI role (ECR push to 3 repos + `eks:DescribeCluster`, read-only
  `view` in the namespace; Argo CD AppProject limited to one repo and namespace); Cognito with group-based roles and verified JWTs; Secrets Manager + External Secrets; KMS for EKS secrets,
  Secrets Manager, EFS, logs, CloudTrail; TLS 1.2/1.3 at the ALB; WAF; private nodes; default-deny NetworkPolicies; non-root, read-only,
  capability-dropped containers; PSA; Trivy + Checkov + Dependabot; CloudTrail.
* **Where:** `infra/eks/modules/{cicd,cluster,kms,secrets,cognito,waf,governance}`, `charts/dusttrack/templates/networkpolicies.yaml`, `.github/workflows/`.
* **Demonstrate:** wrong password → 401, no/tampered token → 401, supervisor uploading → 403; `kubectl get networkpolicy`;
  `kubectl -n dusttrack get externalsecret`; WAF on the ALB (EC2 → Load balancers → Integrations).
* **Evidence:** `evidence/06-security/`.

## F. Monitoring, logging and reliability (7)

* **What:** Container Insights (metrics + application logs), control-plane, VPC flow and WAF logs; dashboard (nodes, pods, restarts, HPA
  replicas, ALB traffic/errors/latency, AI inference latency, app errors); 8 alarms → SNS e-mail; probes on every workload; self-healing.
* **Where:** `infra/eks/modules/monitoring`, [OPERATIONS_RUNBOOK.md](OPERATIONS_RUNBOOK.md).
* **Demonstrate:** delete a pod (`kubectl -n dusttrack delete pod <pod>`) and watch it come back; `scripts/eks/hpa-test.sh`; open the dashboard; show the restart alarm.
* **Evidence:** `evidence/07-monitoring/`, `evidence/11-self-healing/`, `evidence/04-kubernetes/` (probes).

## G. Cost awareness and resource hygiene (3)

* **What:** [AWS Pricing Calculator estimate](https://calculator.aws/#/estimate?id=4d19ba1af2deaf17ffea367a922a2de82f7833e7) (USD 346.61/month, 730 h) cross-checked with Price List API prices, right-sizing, Budget alerts, tags on every resource, complete cleanup with a check.
* **Where:** [COST_ESTIMATE.md](COST_ESTIMATE.md), `modules/governance`, `scripts/eks/down.sh`.
* **Evidence:** `evidence/12-cost/`, `evidence/13-cleanup/`.

## H. Documentation and version control (5)

* **What:** README, architecture, decisions D1-D21, deployment guide, API docs, runbook, viva notes; conventional commits on the feature branch
  `dusttrack-eks-deployment` (the default branch; direct commits; history linear; releases are `release(dev):` commits). `local-setup` is a local-only
  Docker Compose version of the app; `main` still holds the earlier serverless prototype.
* **Where:** `README.md`, `docs/`.

## I. Demonstration and viva (7)

* **Demo script:** [UC07_SUBMISSION.md §5](UC07_SUBMISSION.md) and [ESE_DEMO_GUIDE.md](ESE_DEMO_GUIDE.md).
* **Viva:** [VIVA_BY_RUBRIC.md](VIVA_BY_RUBRIC.md) (by criterion, as in the evaluation sheet) and [VIVA_QUESTIONS.md](VIVA_QUESTIONS.md) (69, by topic).
* **Demo script:** [ESE_DEMO_GUIDE.md](ESE_DEMO_GUIDE.md) (5–7 minutes, with fallback evidence per step).
* **Individual contribution:** Parth Pathak built the EKS platform (all commits on `dusttrack-eks-deployment`): application services,
  Dockerfiles, Kubernetes manifests, 14 Terraform modules, CI/CD, security controls, monitoring, scripts, live deployment and evidence.
  The retired serverless prototype on `main` had teammate commits (viva Q40).
