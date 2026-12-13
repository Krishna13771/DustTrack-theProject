# UC07 viva guide, in the order of the evaluation sheet

The ESE sheet (*IT317E DevOps Engineering – Use Cases*) marks every use case out of **70** on 9 criteria. This guide follows that
order: for each criterion, what the examiner checks (copied from the sheet), a 30-second answer, what to show, and the questions most
likely to be asked, with short answers that match what DustTrack actually does. More questions: [VIVA_QUESTIONS.md](VIVA_QUESTIONS.md)
(69, by topic). Timed demo: [ESE_DEMO_GUIDE.md](ESE_DEMO_GUIDE.md).

**UC07 brief (from the sheet):** *Microservice Deployment on Amazon EKS*. Unit 4, CO4, intermediate, ~20 hours. "Deploy a
containerized application on EKS with self-healing, scaling and rolling updates."

| UC07 key task | Done in DustTrack |
| --- | --- |
| 1. EKS cluster with a managed node group (eksctl or Terraform) | Terraform, `infra/eks` (module `cluster`): EKS 1.36, managed node group, 2 × m7i-flex.large in 2 AZs |
| 2. Push image to ECR | CI pushes 3 images with immutable `sha-<commit>` tags; scan on push |
| 3. Deployment, Service and Ingress manifests | Helm chart `charts/dusttrack/templates/` (4 Deployments, 4 ClusterIP Services, 1 Ingress → ALB) |
| 4. HPA and readiness/liveness probes | HPA frontend 2–6, AI service 2–4 (CPU 60 %); startup, readiness and liveness probes on every workload |
| 5. Rolling update and rollback with kubectl | `kubectl rollout restart / status / history / undo`, recorded with 0 failed requests |

Mandatory services in the sheet: **EKS, ECR, EC2 (node group), VPC, IAM, Elastic Load Balancing, CloudWatch Container Insights**. All
seven are used. Deliverables: **K8s manifests** (Helm chart), **cluster setup script** (`scripts/eks/up.sh`), **HPA scaling evidence**
(`evidence/08-hpa/`), **rollout/rollback demo** (`evidence/09-rolling-update/`, `evidence/10-rollback/`), **README**.

---

## The whole flow in one minute (say this first)

1. **Problem.** Inspectors photograph roads; a vision model grades the visible dust; a rule turns it into a 0–100 cleaning priority;
   a supervisor reviews it. The platform team wants to know whether such microservices run well on Kubernetes on AWS.
2. **App.** 3 microservices (React + Nginx frontend, FastAPI backend, FastAPI AI service) plus Ollama serving Qwen2.5-VL-3B.
3. **Infrastructure.** `scripts/eks/up.sh` runs Terraform (14 modules): VPC over 2 AZs, EKS with a managed node group, ECR, IAM
   roles, ALB controller, Cognito, WAF, KMS, Secrets Manager, EFS/EBS, monitoring, budget, and Argo CD.
4. **Application release.** A `git push` starts GitHub Actions: tests → security scans → build → push to ECR → the pipeline commits
   the new image tag into the Helm values. **Argo CD** inside the cluster sees the commit and does a rolling update. CI then checks the
   rollout and runs a smoke test through the load balancer; if it fails, it reverts the commit and Argo CD rolls back.
5. **A user request.** Browser → WAF → ALB (HTTPS) → frontend pods → backend → AI service → Ollama → result saved → browser.
6. **Operations.** HPA scales on CPU; failed pods are replaced; Container Insights, a dashboard and 8 alarms e-mail through SNS.
7. **Cost and cleanup.** About USD 0.52/hour (Pricing Calculator: USD 346.61/month before RDS; RDS Multi-AZ adds about USD 36/month). After the demo, **Infrastructure → destroy**
   GitHub workflow (or `scripts/eks/down.sh`) deletes everything and writes a leftover check.

---

## 1. Problem understanding and architecture design (8 marks, CO1)

**Examiner checks:** clear problem statement; diagram with AZs, subnets and data flow; Well-Architected mapping; HA/scalability
decisions justified. *Excellent (7–8): complete, accurate diagram; every design choice justified against the pillars.*

**30-second answer:** "One public entry: WAF and an ALB in public subnets. Everything else is private: two worker nodes, one per AZ,
in private subnets with outbound traffic through one NAT gateway. Stateless services run at least two replicas spread across AZs and
scale with HPA. The database is Amazon RDS (PostgreSQL, Multi-AZ), so the backend scales 2-4 too; the 3 GB model runs as a single replica on EBS. That's a deliberate dev
trade-off, and I can explain the production fix."

**Show:** `docs/architecture.png`, [ARCHITECTURE.md](ARCHITECTURE.md), Well-Architected table in [UC07_RUBRIC_MAPPING.md](UC07_RUBRIC_MAPPING.md).

**Q: What problem does the project solve, and what does UC07 ask?**
A: Road-dust inspection with photo-based AI assessment and supervisor review. UC07 asks whether containerised microservices can run on
EKS with self-healing, scaling and rolling updates. DustTrack is the real workload used to prove that.

**Q: Walk me through the diagram.**
A: VPC 10.x with 2 public and 2 private subnets in 2 AZs. Internet gateway and ALB in public subnets; NAT gateway in one public subnet.
EKS control plane is managed by AWS; the managed node group puts one node in each private subnet. Pods get VPC IPs (VPC CNI), so the
ALB sends traffic straight to pod IPs. Photos on EFS (shared, multi-AZ), database and model on EBS.

**Q: Map the design to the six Well-Architected pillars.**
A: Operational excellence: everything is code, GitOps, runbook. Security: OIDC and IRSA (no keys), WAF, TLS, KMS, NetworkPolicies.
Reliability: 2 AZs, ≥ 2 replicas and PDBs for stateless services, probes, self-healing. Performance: HPA, right-sized requests,
quantised model. Cost: Free Tier node type, one NAT, budget alerts, destroy after use. Sustainability: small nodes used near capacity,
no idle GPU, environment exists only while needed.

**Q: How is it highly available, and where is it not?**
A: Frontend and AI service: 2+ replicas spread over 2 AZs with PDBs, so a pod, node or AZ failure keeps them serving. Backend and
Ollama: one replica (the model lives on a single-AZ EBS volume), so it restarts rather than fails over. RDS Multi-AZ fails over to its standby in 1-2 minutes.
The NAT gateway is single too (saves ≈ USD 41/month). Production: RDS/DynamoDB + S3, one NAT per AZ, more nodes or GPUs.

**Q: Why microservices and not one app?**
A: Each part scales and fails independently: the AI service scales on CPU without touching the database; the frontend can roll out
without restarting the model. NetworkPolicies isolate them, so only the AI service can call Ollama.

**Q: Why are the backend and the AI service separate?**
A: The backend serves many fast requests (sign-in, roads, uploads, database); one AI assessment takes minutes of CPU. Apart, a slow
or crashed AI never blocks sign-in or dashboards (the inspection becomes `FAILED`, retryable), each is scaled and released on its
own, and the AI service has no database or user access. Cost: one more image, deployment and network hop.

**Q: Why EKS and not one EC2 instance with Docker Compose, or ECS?**
A: One instance is one failure domain and updates mean downtime. The brief asks for Kubernetes; EKS gives self-healing, HPA, rolling
updates and NetworkPolicies, and AWS runs the control plane. ECS would be simpler but is AWS-only. Compose is still used locally
(branch `local-setup`).

---

## 2. Correct implementation of AWS services (12 marks, CO1/CO4)

**Examiner checks:** all mandatory services used and correctly configured; services integrate end-to-end; VPC, SG and subnets
correct; solution works as specified. *Excellent (11–12): all mandatory services working together end-to-end.*

**30-second answer:** "All seven mandatory services work together. Terraform creates the VPC, the EKS cluster and its managed node
group of EC2 instances, the ECR repositories and IAM roles. The AWS Load Balancer Controller turns the Ingress into an ALB. Container
Insights sends metrics and logs to CloudWatch. I can sign in and analyse a photo end-to-end right now."

**Show:** `kubectl get nodes -L topology.kubernetes.io/zone -o wide`, `kubectl -n dusttrack get deploy,svc,ingress,hpa,pdb`, the app
in the browser, CloudWatch dashboard `dusttrack-dev`. Fallback: `evidence/14-live-redeployment/`.

| Mandatory service | How it is used |
| --- | --- |
| EKS | cluster `dusttrack-dev` 1.36, managed control plane, add-ons pinned (VPC CNI, CoreDNS, kube-proxy, EBS/EFS CSI, CloudWatch agent) |
| EC2 (node group) | managed node group, 2 × m7i-flex.large (Free Tier type), private subnets, 1 per AZ |
| ECR | 3 private repos, immutable tags, scan on push, lifecycle policy |
| VPC | 2 public + 2 private subnets, IGW, 1 NAT, flow logs, security groups |
| IAM | node role, IRSA roles per controller, OIDC role for CI, Terraform role, EKS access entries |
| Elastic Load Balancing | ALB from the Ingress via the AWS Load Balancer Controller, target type `ip`, HTTPS, WAF attached |
| CloudWatch Container Insights | node/pod/container metrics and logs, dashboard, 8 alarms → SNS e-mail |

Also used: Cognito (sign-in), WAF, KMS, Secrets Manager, EFS, EBS, SNS, CloudTrail, AWS Budgets.

**Q: How does a request reach a pod?**
A: Browser → WAF → ALB in the public subnets → frontend pod IP (target type `ip`) → Nginx proxies `/api` to the `backend` ClusterIP
Service → backend pod → `ai-service` Service → AI pod → `ollama-inference` Service → Ollama pod.

**Q: Public vs private subnets: what is in each?**
A: Public: ALB and NAT gateway (route to the internet gateway). Private: the worker nodes and pods; no inbound path from the internet,
outbound only through NAT (to pull images and download the model).

**Q: What do your security groups allow?**
A: ALB: 80 and 443 from the internet (80 only redirects to HTTPS). Nodes: traffic from the ALB to the pod ports and node-to-node traffic. EFS: NFS only from the nodes. The
EKS API is public but needs IAM authentication (so GitHub-hosted runners can reach it).

**Q: What does the AWS Load Balancer Controller do?**
A: It watches the Ingress and creates the ALB, listeners, target groups and WAF association, and registers pod IPs as targets. It uses
an IRSA role limited to ELB/EC2 actions.

**Q: Ingress vs Service vs ALB?**
A: A Service gives pods a stable internal IP and DNS name (all four are ClusterIP). The Ingress describes HTTP routing. The ALB is the
AWS load balancer that does it, created by the controller from the Ingress.

**Q: How do pods get AWS permissions without keys?**
A: IRSA: the cluster's OIDC provider lets a pod's service-account token be swapped for temporary credentials of one IAM role. Each
controller (ALB, EBS/EFS CSI, External Secrets, CloudWatch) has its own scoped role.

**Q: EFS vs EBS: why both?**
A: EFS is shared and multi-AZ (ReadWriteMany): the backend writes photos and the AI service reads them. EBS is block storage in one AZ
(ReadWriteOnce): fast storage for the 3 GB model.

**Q: Does it actually work end-to-end?**
A: Yes: sign in through Cognito, upload a photo, the AI service gets an assessment from Ollama, the backend stores the priority, and
the supervisor reviews it. The end-to-end test after the GitOps change passed all 22 checks (`evidence/05-cicd/2026-12-12-gitops-e2e.txt`). Limitation: CPU inference takes 2–3 minutes
per photo.

---

## 3. Infrastructure as Code and automation (10 marks, CO2)

**Examiner checks:** resources provisioned via Terraform (no manual console setup); modular, parameterised templates; state
management / environment parity; repeatable create and destroy. *Excellent (9–10): entire stack reproducible from code; modular,
parameterised, environment-aware.* (Console-only solutions cannot score above *Needs Improvement*.)

**30-second answer:** "The whole platform is Terraform: 14 modules, 35 typed variables with validation, remote state in S3 with
encryption, versioning and locking. `infra/environments/dev` and `prod` use the same modules with different values. One command
creates it (`up.sh`), and one command or Infrastructure → destroy deletes it. The last full destroy removed 152 resources."

**Show:** `infra/eks/main.tf` (module calls), `infra/environments/`, `terraform plan` showing no changes. Evidence:
`evidence/03-terraform/`, `evidence/13-cleanup/`.

**Q: List your Terraform modules.**
A: network, ecr, cicd, kms, cognito, secrets, cluster, storage, tls, waf, platform (controllers and add-ons), gitops (Argo CD),
monitoring, governance (budget, CloudTrail). Outputs flow between them, e.g. `network.private_subnet_ids` → `cluster`.

**Q: Why remote state and locking?**
A: State maps code to real resources. S3 (encrypted, versioned) makes it shared and recoverable; the S3 lock file stops two applies
from corrupting it. The state bucket and a least-privilege Terraform role are managed by a separate `infra/bootstrap` config.

**Q: How do you show environment parity without paying for a second cluster?**
A: dev and prod are the same code with different `terraform.tfvars` and state keys. dev is deployed; a read-only plan of prod shows
160 resources including 3 NAT gateways over 3 AZs. Applying it is `TF_ENV=prod scripts/eks/up.sh`.

**Q: Is anything created by hand in the console?**
A: Only the state bucket's first creation (chicken-and-egg), which `infra/bootstrap` has since imported into Terraform. Everything
else, including Argo CD and the monitoring, is Terraform.

**Q: What does `up.sh` do?**
A: Checks tools and the AWS account, `terraform init` with the dev backend, `terraform plan` saved to a file, asks you to type `apply`,
applies exactly that plan, configures kubectl and waits until the nodes and Argo CD's app are ready.

**Q: How is destroy made safe and complete?**
A: `down.sh` (or Infrastructure → destroy) deletes the app first so the controllers remove the ALB and EBS volumes, then runs `terraform
destroy`, then lists anything left with the project's tags. Typed confirmation, default branch only, and a required reviewer for the
GitHub button.

**Q: What is drift, and have you seen it?**
A: Drift is when real infrastructure differs from code. A plan once wanted to update CoreDNS because add-ons used "latest". I pinned
every add-on version so the same code always gives the same cluster.

**Q: What went wrong with Terraform, and how did you recover?**
A: The network dropped mid-apply while installing Argo CD; Terraform left `errored.tfstate` and a lock. I compared it with the remote
state, removed the stale lock (`force-unlock`), pushed the saved state, and the next plan showed only the two missing Helm releases.

---

## 4. CI/CD pipeline and deployment strategy (10 marks, CO3)

**Examiner checks:** automated build, test and deploy stages; artifact versioning and storage; appropriate strategy (rolling here);
rollback demonstrated. *Excellent (9–10): fully automated pipeline triggered by commit; strategy and rollback demonstrated.*

**30-second answer:** "Every push to the deployment branch runs GitHub Actions: validation (frontend build, Helm lint, kubeconform), Terraform checks,
security scans, then each image is built, scanned by Trivy and pushed to ECR with an immutable `sha-<commit>` tag. The pipeline
commits the new tag to the Helm values, Argo CD pulls it and does a rolling update, and CI verifies the rollout and smoke-tests
through the ALB. If anything fails, it reverts the commit and Argo CD rolls back."

**Show:** GitHub → Actions (CI/CD run 49003775264, later runs green), the `release(dev): sha-…` commit, `kubectl -n argocd get
application dusttrack` (Synced/Healthy), `kubectl rollout history/undo`. Evidence: `evidence/05-cicd/`, `09-rolling-update/`, `10-rollback/`.

**Q: How many workflows, and what does each do?**
A: Four. **CI/CD** (on push): validate → scan → build → push → release commit → Argo CD → verify → auto-revert on failure.
**Infrastructure**: check (fmt, validate, Checkov) on every Terraform change; manual *create* (plan → refuse destroy/replace → apply,
which installs Argo CD → health-check script → starts CI/CD) and *destroy*, both with typed confirmation and approval.
**Rollback** (manual): *list* shows each deployment's previous versions, *rollback* moves one deployment or the whole release to a
chosen version through Git. **HPA test** (manual): CPU load in the pods, PASS/FAIL for scale-out and scale-in.

**Q: How are artifacts versioned and stored?**
A: Docker images in ECR, tagged `sha-<git commit>`, tags immutable, so a version always means the same bytes. Each build also produces
a CycloneDX SBOM. Old images expire through the ECR lifecycle policy.

**Q: Which deployment strategy, and why rolling?**
A: Rolling update with `maxSurge 1, maxUnavailable 0`: one new pod starts, must pass readiness and the ALB health check (pod readiness
gate), then one old pod is removed (with `preStop` drain and a 30 s deregistration delay). It needs no second environment, so it suits
a small dev cluster. Blue-green would double the pods; canary needs a traffic-splitting layer.

**Q: Show a rollback.**
A: `kubectl -n dusttrack rollout history deploy/frontend` then `rollout undo`: the previous ReplicaSet scales back up, rolling.
Recorded with 0 failed requests. In GitOps the normal rollback is reverting the release commit (the Rollback workflow does it).

**Q: What is GitOps, and is your deployment push- or pull-based?**
A: Pull-based. Git holds the desired state; Argo CD inside the cluster polls Git every 60 s and applies the Helm chart. CI never
applies anything to the cluster; it only has `view` rights to check the rollout.

**Q: What if a bad image is released?**
A: New pods fail readiness (or ImagePullBackOff), and with `maxUnavailable 0` the old pods keep serving. CI's rollout check or smoke
test fails, it `git revert`s the release commit, and Argo CD deploys the previous tag. Recorded in `evidence/10-rollback/`.

**Q: Why is Argo CD self-heal off?**
A: UC07 asks for rollback with kubectl. With self-heal on, Argo CD would undo my kubectl rollback within seconds. With it off the undo
works, Argo CD shows OutOfSync, and a sync returns to Git. In production I'd turn it on.

**Q: How does the pipeline log in to AWS?**
A: GitHub OIDC: a short-lived token naming the repository (pinned by its ids), branch and environment is exchanged for a temporary
role session. No AWS keys are stored in GitHub.

**Q: What stops two releases at once?**
A: A shared concurrency group (`deploy-eks-dev`) across release, rollback and destroy, and the `eks-dev` environment.

---

## 5. Security and DevSecOps practices (8 marks, CO5)

**Examiner checks:** least-privilege IAM (no root, no hard-coded keys); secrets in Secrets Manager / Parameter Store; encryption at
rest and in transit (KMS, TLS); security scanning and restricted security groups. *Hard-coded AWS keys in the repository cap this
criterion at 2 marks.*

**30-second answer:** "No access keys anywhere in the repository or GitHub: CI uses OIDC, pods use IRSA, and the full Git history was
scanned with gitleaks. Secrets live in Secrets Manager and reach pods through External Secrets. Data is encrypted with KMS at rest and
TLS in transit. WAF protects the ALB, nodes are private, and NetworkPolicies deny everything by default. Trivy, Checkov and gitleaks run in the
pipeline, and Dependabot keeps dependencies updated."

**Show:** `kubectl -n dusttrack get networkpolicy`, `kubectl -n dusttrack get externalsecret`, a wrong password → 401, inspector on
the supervisor page → 403, the WAF on the ALB. Evidence: `evidence/06-security/`.

**Q: Where are secrets, and how do they reach the app?**
A: Secrets Manager (KMS-encrypted) → External Secrets Operator (IRSA, read-only on that one secret) → Kubernetes Secret → environment
variables. Nothing secret is in Git. Kubernetes Secrets are also envelope-encrypted in etcd with a KMS key.

**Q: Where is data encrypted?**
A: In transit: TLS 1.2/1.3 at the ALB. At rest: KMS for EKS Secrets, Secrets Manager, EFS, CloudWatch logs, CloudTrail and SNS; EBS
volumes encrypted; ECR and the state bucket encrypted.

**Q: How is IAM least privilege?**
A: CI role: push to 3 ECR repos, describe the cluster, and `view` in one namespace. Each controller has its own IRSA role. The Destroy
workflow uses a separate Terraform role limited to the project's services, region and name prefixes, which cannot create IAM users or
keys or delete the state bucket, and only GitHub environment `infra-destroy` (with a required reviewer) can use it.

**Q: Who runs Terraform, with what rights?**
A: Today an IAM user (not root) with MFA, from my laptop, and never from CI except the approved Infrastructure create/destroy actions. A least-privilege
Terraform role exists (`infra/bootstrap`, applied 2026-12-13) and I've already run a read-only plan with it. Switching day-to-day
Terraform to it is the next step; I didn't do it right before the demo because it changes the cluster's admin access.

**Q: What scanning do you do?**
A: Trivy on every image (the build fails on a fixable CRITICAL vulnerability; HIGH/CRITICAL in dependencies and Dockerfiles are reported), a Trivy secret scan, Checkov on Terraform and the rendered chart, gitleaks for secrets (including full history),
Dependabot for dependencies, ECR scan on push.

**Q: Security groups vs NetworkPolicies?**
A: Security groups are AWS firewalls on network interfaces (ALB, nodes, EFS). NetworkPolicies are pod-to-pod firewalls inside the
cluster: default deny, then only ALB → frontend → backend → AI → Ollama, DNS, and the few egress paths needed (13 policies).

**Q: How do users authenticate?**
A: Amazon Cognito user pool, admin-created users only. The backend verifies the token's RS256 signature, issuer, audience and expiry
on every request; Cognito groups map to inspector and supervisor roles.

**Q: Why is the certificate self-signed?**
A: There is no domain name, and ACM only issues public certificates for domains you control. Traffic is still encrypted; the browser
warns because no public CA signed it. With a domain: ACM certificate and Route 53.

**Q: What do the containers do for security?**
A: The three app containers run as non-root with a read-only root filesystem, all Linux capabilities dropped and no privilege
escalation; app pods don't mount a service-account token; every pod has resource limits. Pod Security Admission enforces `baseline`
and warns/audits on `restricted`: the official Ollama image runs as root, which `restricted` would block.

---

## 6. Monitoring, logging and reliability (7 marks, CO5)

**Examiner checks:** CloudWatch logs and metrics; dashboards and alarms with notifications; failure simulation and recovery shown;
health checks and auto-healing. *Excellent (6–7): meaningful dashboard and alarms; failure detected and recovered in the demo.*

**30-second answer:** "Container Insights collects node, pod and container metrics and ships logs to CloudWatch. The `dusttrack-dev`
dashboard shows nodes, pods, restarts, HPA replicas, ALB traffic and errors, and AI latency. Eight alarms e-mail through SNS. I'll
delete a pod and you'll see Kubernetes replace it while the other replica keeps serving."

**Show:** CloudWatch → Dashboards → `dusttrack-dev`, Alarms; live: delete one **frontend** pod and watch it come back. Evidence:
`evidence/07-monitoring/`, `evidence/11-self-healing/`, `evidence/04-kubernetes/`.

**Q: Which alarms exist, and who is notified?**
A: 8: node CPU > 80 %, node memory > 85 %, failed nodes, container restarts per workload (4), Ollama not running. All publish to SNS
topic `dusttrack-dev-alarms`, which e-mails me. Delivery was tested with `set-alarm-state`.

**Q: What logs do you collect?**
A: Application container logs (Fluent Bit → `/aws/containerinsights/dusttrack-dev/application`), EKS control-plane logs, VPC flow logs,
WAF logs, CloudTrail. Retention 7 days to limit cost.

**Q: Startup vs readiness vs liveness probes?**
A: Startup holds the others off while the app starts (Ollama loading the model). Readiness failing removes the pod from the Service but
doesn't restart it. Liveness failing makes the kubelet restart the container.

**Q: Show self-healing.**
A: `kubectl -n dusttrack delete pod <frontend pod>`: the ReplicaSet sees 1 of 2 and creates a new pod; the other pod keeps serving.
Recorded 15/15 requests OK. A crashing container is restarted in place (restart count goes up), also recorded.

**Q: How does the HPA scale, and what did you observe?**
A: Every 15 s it reads CPU from metrics-server and computes desired replicas against the 60 % target of the CPU **request**. Under load
the frontend went 2 → 5 within about 45 s and back to 2 after the 120 s scale-down window.

**Q: metrics-server vs Container Insights?**
A: metrics-server gives current CPU/memory to the HPA and `kubectl top`, with no history. Container Insights stores metrics and logs in
CloudWatch for dashboards and alarms.

**Q: Something you learnt while setting up alarms?**
A: Alarm e-mails failed silently because the SNS topic used the AWS-managed `alias/aws/sns` key, which CloudWatch cannot use. I
switched the topic to our own KMS key with a key policy for `cloudwatch.amazonaws.com`.

**Do not** delete the backend or Ollama pod live: each has one replica, so the app pauses (Ollama reloads a 3 GB model).

---

## 7. Cost awareness and resource hygiene (3 marks, CO5)

**Examiner checks:** AWS Pricing Calculator estimate; right-sized / Free Tier resources and tagging; resources cleaned up after the
demo (evidence of clean-up counts).

**30-second answer:** "The Pricing Calculator estimate is USD 346.61 a month for 730 hours, which matches my own Price List API
estimate of about USD 0.48 an hour; RDS Multi-AZ, added later, adds about 5 cents an hour. Nodes are a Free Tier type, there's one NAT gateway, every resource is tagged, and a USD 50
budget alerts me. After the demo I run Infrastructure → destroy, which deletes everything and records the leftover check."

**Show:** [COST_ESTIMATE.md](COST_ESTIMATE.md), the [public estimate](https://calculator.aws/#/estimate?id=4d19ba1af2deaf17ffea367a922a2de82f7833e7),
`evidence/12-cost/` (PDF, CSV, screenshots), `evidence/13-cleanup/` (152 resources destroyed in the earlier run).

**Q: What are the biggest costs?**
A: The 2 EC2 nodes (USD 156/month incl. disks), the EKS control plane (USD 73) and the NAT gateway with public IPv4 (USD 52). About
95 % of the bill is fixed per hour, whether anyone uses the app or not.

**Q: How did you reduce cost?**
A: Free Tier node type, a single NAT gateway, 7-day log retention, ECR lifecycle, HPA instead of sizing for peak, and above all
destroying the stack when it's not needed (a demo day costs about USD 4).

**Q: How are resources tagged?**
A: Terraform `default_tags` on every resource: `Project=dusttrack`, `Environment=dev`, `Owner`, `UseCase=UC07`, `ManagedBy=terraform`,
`Repository`. The ALB gets tags through the Ingress annotation. The leftover check after destroy searches by these tags.

**Q: How do you prove cleanup?**
A: The destroy writes `docs/evidence/13-cleanup/cleanup-<time>.txt` with what was left (should be only the state bucket and the
Terraform role, kept on purpose). Infrastructure → destroy also uploads it as a run artifact.

**Q: Why not Spot or Fargate?**
A: Spot can be interrupted and Ollama takes minutes to reload the model. Fargate doesn't support DaemonSets or EBS volumes, which
Container Insights and the model need.

---

## 8. Documentation and version control (5 marks, CO3)

**Examiner checks:** README with setup, architecture and run steps; meaningful commit history and branching strategy; code
readability and structure. *Needs improvement: no README, single bulk commit.*

**30-second answer:** "The README explains the whole flow end to end: how Terraform builds the infrastructure, how the Helm chart and
Argo CD deploy the app, and what each of the four workflows does. Docs cover architecture, decisions, API, security, cost, runbooks and
recorded evidence. The history uses conventional commits, and releases are visible as `release(dev): sha-…` commits."

**Show:** README, `docs/`, `git log --oneline`, GitHub branches.

**Q: What is your branching strategy?**
A: `dusttrack-eks-deployment` is the default branch and the deployment branch: pushes there build and release. `local-setup` is a
separate, local-only Docker Compose version (no AWS). `main` keeps the original serverless prototype. Pull requests run tests and
scans but don't deploy.

**Q: How do commits show what changed?**
A: Conventional commits (`feat:`, `fix:`, `docs:`, `ci:`), and every release is its own commit written by the pipeline, so `git log`
is also the deployment history. A rollback is a revert commit.

**Q: How is the code structured?**
A: `services/` (3 services, each with Dockerfile and tests), `charts/dusttrack/` (Helm chart), `infra/eks/` (Terraform modules),
`infra/environments/` (dev/prod values), `infra/bootstrap/` (state and Terraform role), `scripts/eks/`, `.github/workflows/`, `tests/`,
`docs/`.

**Q: How do I run it locally?**
A: Branch `local-setup`, then `docker compose up --build -d --wait` and open http://localhost:8080. No AWS needed.

---

## 9. Demonstration and viva (7 marks, CO1–CO5)

**Examiner checks:** live demo of the working solution; explanation of design trade-offs; conceptual questions (SAA-C03 aligned);
individual contribution clarity. May be marked individually.

**Demo order (5–7 minutes):** follow [ESE_DEMO_GUIDE.md](ESE_DEMO_GUIDE.md): problem → diagram → nodes per AZ → ECR images → workloads
and Services → the app (start a photo assessment **before** the demo; it takes 2–3 minutes) → HPA → delete a frontend pod →
rolling update → rollback and Argo CD OutOfSync → sync → dashboard and alarms → Terraform plan → GitHub Actions and Argo CD → trade-offs.

**Trade-offs to state yourself, before you're asked:**

| Choice | Gain | Cost / risk | Production fix |
| --- | --- | --- | --- |
| One NAT gateway | ≈ USD 41/month saved | an AZ outage stops outbound traffic | one NAT per AZ |
| Amazon RDS Multi-AZ instead of SQLite | backend scales 2-4, failover, backups, no API gap on release | about USD 36/month | read replica if reads grow; S3 for photos |
| Single Ollama replica, CPU only | no GPU cost (not allowed on the account) | 2–3 min per photo (UI waits up to 6 min and shows elapsed time), restart reloads 3 GB (preloaded before Ready) | GPU node group or managed model endpoint |
| Self-signed certificate | no domain needed | browser warning | domain + ACM |
| Argo CD self-heal off | kubectl rollback can be shown | drift isn't corrected automatically | self-heal on, roll back via Git |
| Public EKS API (IAM-authenticated) | GitHub-hosted runners can reach it | larger attack surface | private endpoint + self-hosted runners |

**SAA-C03-style questions:**

**Q: What does AWS manage in EKS and what do you?**
A: AWS runs the control plane (API server, etcd, scheduler) across AZs and patches it. I manage nodes (through the managed node group),
add-ons, workloads, IAM and network policy.

**Q: Managed node group vs self-managed vs Fargate?**
A: Managed: AWS creates the Auto Scaling group and drains nodes on upgrade. Self-managed: I do that myself. Fargate: no nodes, but no
DaemonSets or EBS, which I need.

**Q: What's the difference between an ALB and an NLB?**
A: ALB is layer 7 (HTTP/HTTPS, path routing, WAF, TLS termination); NLB is layer 4 (TCP/UDP, static IPs, very high throughput). A web
app with WAF needs the ALB.

**Q: How would you make this multi-region or more resilient?**
A: First within the region: managed database, S3 for photos, NAT per AZ, 3 AZs (the prod values already do that). Multi-region:
Route 53 failover, ECR replication, Terraform applied to a second region from the same modules.

**Q: What's IAM role vs user, and why roles?**
A: A user has long-lived credentials; a role is assumed for short-lived credentials. CI, pods and Infrastructure → destroy all use roles,
so nothing long-lived can leak from them.

**Q: S3 storage and encryption options?**
A: SSE-S3, SSE-KMS (customer-managed keys, audit in CloudTrail), client-side. The state bucket uses encryption, versioning, blocked
public access and a TLS-only bucket policy.

**Individual contribution:** Parth Pathak built everything on `dusttrack-eks-deployment`: the three services and their tests,
Dockerfiles, the Helm chart, 14 Terraform modules and the environment and bootstrap configs, the four workflows, security, monitoring,
scripts, live deployments and evidence. The earlier serverless prototype on `main` had teammate commits and isn't part of the EKS app.

---

## Quick numbers to remember

| | |
| --- | --- |
| Cluster | `dusttrack-dev`, EKS 1.36, ap-south-1, 2 AZs |
| Nodes | 2 × m7i-flex.large (2 vCPU, 8 GiB), managed node group |
| Workloads | 4 Deployments, 4 ClusterIP Services, 1 Ingress, 2 HPAs, 13 NetworkPolicies |
| HPA | frontend 2–6, AI 2–4, CPU target 60 %; recorded 2 → 5 → 2 |
| Terraform | 14 modules, 35 variables (16 validated), 152 resources destroyed in the last full cleanup |
| CI/CD | 4 workflows; images tagged `sha-<commit>`; Argo CD polls every 60 s |
| Monitoring | Container Insights, 1 dashboard, 8 alarms → SNS e-mail |
| Cost | ≈ USD 0.52/hour (incl. RDS Multi-AZ); Pricing Calculator USD 346.61/month before RDS; budget USD 50/month |
| AI | Qwen2.5-VL-3B Q4_K_M on Ollama, CPU, 2–3 min per photo on EKS |
