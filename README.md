## DustTrack

**Photo-based road-dust inspection, deployed as microservices on Amazon EKS.**

Supervisors add the roads in to inspect; inspectors photograph them. A self-hosted vision model (Qwen2.5-VL-3B on Ollama) describes the visible dust and debris. A transparent rule turns that into a 0–100 cleaning priority, and a supervisor reviews it.

Built for the UC07 brief *Microservice Deployment on Amazon EKS*: everything from VPC to pods is code. It was deployed, load-tested and torn down with recorded evidence.

> A photo cannot measure PM2.5 or air quality. The model gives a *visual* assessment only, and every result needs a supervisor's review.

**Presenting this project?** Start with the [presentation guide](docs/PRESENTATION_GUIDE.md): the story, how a request flows, every AWS and Kubernetes piece explained, the CI/CD pipeline, a live demo script, the numbers to remember and the problems we solved.

| Inspector | Supervisor |
| --- | --- |
| ![Inspector view](docs/screenshots/02-inspector-result.png) | ![Supervisor dashboard](docs/screenshots/04-supervisor-dashboard.png) |
| **CloudWatch dashboard (8 alarms OK)** | **CI/CD run: test → build → deploy to EKS** |
| ![CloudWatch dashboard](docs/screenshots/07-cloudwatch-dashboard.png) | ![GitHub Actions run](docs/screenshots/08-github-actions-run.png) |

---

## What the app does

| Role | Can do |
| --- | --- |
| **Supervisor** | adds the roads to inspect (*Roads → + Add road*: name, ward, category, length, location), sees every inspection, dashboard and statistics, reviews or overrides the AI's priority, retries a failed assessment |
| **Inspector** | sees the road list (new roads are tagged *To inspect*), uploads a photo of a road, follows the AI assessment, sees their own inspections |

An assessment runs in the background (CPU inference, about 2–3 minutes on EKS). The page shows how long it has been running and
waits up to 6 minutes, which is longer than the backend's own 5-minute AI limit, so a normal photo never shows an error. *My
inspections* refreshes itself while a photo is still processing, so leaving or reloading the page is safe.

## At a glance

| | |
| --- | --- |
| **App** | 3 microservices (React + Nginx, FastAPI backend, FastAPI AI service) + Ollama serving Qwen2.5-VL (Q4_K_M) |
| **Platform** | Amazon EKS 1.36 over 2 AZs, managed node group, ALB Ingress, HPA, Cognito sign-in |
| **IaC** | Terraform: 14 modules, remote S3 state with locking, one command to create, one to destroy |
| **CI/CD (GitOps)** | GitHub Actions with OIDC (no AWS keys): test → scan → build → ECR → commit release tag; **Argo CD** in the cluster pulls the **Helm chart** from Git and rolls it out; CI verifies (read-only) and reverts on failure |
| **Security** | WAF, TLS, KMS everywhere, Secrets Manager, IRSA, default-deny NetworkPolicies, CloudTrail, Trivy + Checkov |
| **Observability** | CloudWatch Container Insights, dashboard, 8 alarms → e-mail, AWS Budget alerts |
| **Proven live** | Rebuilt from zero and verified twice: rolling update, rollback and self-healing with no failed requests at the ALB; HPA 2 → 5 → 2; 22/22 end-to-end checks ([report](docs/LIVE_DEPLOYMENT_REPORT.md)) |

## Architecture

```mermaid
flowchart LR
  user([Browser]) -->|HTTPS| waf[AWS WAF] --> alb[Application Load Balancer]
  dev([git push]) --> gha[GitHub Actions] -->|OIDC| ecr[(Amazon ECR)]
  gha -->|kubectl rollout| eks

  subgraph eks[Amazon EKS · namespace dusttrack · 2 AZs]
    fe[frontend<br/>React + Nginx<br/>HPA 2-6] -->|/api| be[backend<br/>FastAPI]
    be --> ai[ai-service<br/>FastAPI<br/>HPA 2-4] --> ol[Ollama<br/>Qwen2.5-VL-3B]
  end

  alb --> fe
  be -->|sign-in, JWKS| cog[Amazon Cognito]
  be --- efs[(EFS · photos)]
  be --- rds[(Amazon RDS · PostgreSQL Multi-AZ)]
  ol --- ebs2[(EBS · model)]
  sm[Secrets Manager] -->|External Secrets| be
  eks -->|metrics, logs| cw[CloudWatch] --> sns[SNS e-mail]
```

**How a photo flows:** browser → ALB (WAF, HTTPS) → Nginx → backend validates the image and stores it on EFS → ai-service reads it → Ollama returns a JSON assessment → backend validates it, computes the priority and stores it → the browser polls for the result (every 2 s, up to 6 min).

**Each service has one job.** Only the frontend is reachable from outside. Only the AI service may call Ollama. NetworkPolicies enforce both.

**Why the backend and the AI service are separate:** the backend handles many fast requests (sign-in, roads, uploads, database),
while one AI assessment takes minutes and a lot of CPU. Kept apart, a slow or crashed AI never blocks sign-in or the dashboards (the
inspection just becomes `FAILED` and can be retried), each scales and is released on its own, and the AI service never touches the
database or user accounts. The cost is one more image, deployment and network hop.

More: [architecture](docs/ARCHITECTURE.md) · [platform decisions](docs/DESIGN_DECISIONS.md) · [design decisions](docs/DEVELOPMENT_DECISIONS.md) · [AI integration](docs/AI_INTEGRATION.md)

## Tools used, and what each one does here

### Application

| Tool | What it does in DustTrack | Where |
| --- | --- | --- |
| **React 19 + Vite 8** | The web app the inspector and supervisor use (login, adding roads, upload, results, dashboard). Vite compiles it to static files. | `services/frontend/src` |
| **Nginx** (unprivileged image) | Serves the static app on port 8080 and forwards `/api/*` to the backend, so the browser talks to one address only. Adds security headers. | `services/frontend/nginx` |
| **Python 3.13 + FastAPI** | The two APIs: the **backend** (login, uploads, inspections, reviews, priority score) and the **AI service** (turns a photo into a structured assessment). | `services/backend`, `services/ai-service` |
| **Uvicorn** | The web server that runs each FastAPI app; shuts down gracefully on SIGTERM during rollouts. | Dockerfile `CMD` |
| **Pydantic v2** | Validates every request and the AI's JSON answer against a schema; bad data is rejected, not stored. | `schemas/` |
| **Amazon RDS for PostgreSQL** | The backend's database (users, roads, uploads, inspections, reviews): PostgreSQL 18, Multi-AZ (standby in a second AZ, automatic failover), private subnets, TLS required, encrypted, 7-day backups. Lets the backend run 2-4 replicas. | `repositories/postgres.py`, `infra/eks/modules/database` |
| **Pillow** | Checks that an upload is a real image and resizes photos before inference. | `image_validation.py`, `ollama.py` |
| **PyJWT** | Verifies Amazon Cognito login tokens (RS256 signature from the JWKS keys, issuer, audience, expiry). | `services/cognito_auth.py` |
| **httpx** | HTTP client: backend → AI service, AI service → Ollama, backend → Cognito. | `ai_client.py`, `ollama.py` |
| **Ollama** (`ollama/ollama:0.40.21`) | Runs the vision model inside the cluster; no external AI API is called. | `charts/dusttrack/templates/ollama.yaml` |
| **Qwen2.5-VL-3B-Instruct** (GGUF Q4_K_M, 3.2 GB) | The vision-language model that describes visible dust and debris in the photo. It gives a *visual* assessment only. | downloaded by `charts/dusttrack/files/ensure-model.sh` |

### Containers

| Tool | What it does in DustTrack | Where |
| --- | --- | --- |
| **Docker** (multi-stage builds) | Packages each service into a small image: a builder stage installs dependencies, a slim runtime stage runs as non-root without build tools. | `services/*/Dockerfile` |
| **Docker Buildx** | Builds `linux/amd64` images for the EKS nodes in CI. | `.github/workflows/pipeline.yml` |

### AWS services

| Service | What it does in DustTrack |
| --- | --- |
| **Amazon EKS** | Managed Kubernetes control plane (API server, etcd, scheduler) run by AWS across AZs. Version 1.36. |
| **Amazon EC2** (managed node group) | The worker nodes that run the pods: 2 × m7i-flex.large, one per AZ, in private subnets. |
| **Amazon VPC** | Private network over 2 AZs: public subnets (load balancer, NAT gateway) and private subnets (nodes), internet gateway, route tables, flow logs. |
| **NAT gateway** | Lets the private nodes reach the internet outbound (image pulls, model download, Cognito) without being reachable from it. |
| **Amazon ECR** | Stores the 3 application images; tags are immutable and every push is scanned for vulnerabilities. |
| **Elastic Load Balancing (ALB)** | The only public entry point: HTTPS on 443, HTTP redirected to HTTPS, sends traffic straight to the frontend pods. |
| **AWS WAF** | Firewall in front of the ALB: blocks known-bad IPs, common exploits and bad inputs, and rate-limits each IP (2000 requests / 5 min). |
| **AWS Certificate Manager (ACM)** | Holds the TLS certificate used by the ALB (self-signed, because the project has no domain). |
| **Amazon Cognito** | User sign-in: user pool with the `inspector` and `supervisor` groups; issues the tokens the backend verifies. |
| **AWS Secrets Manager** | Stores the app's secrets (JWT secret, Cognito IDs); never in Git or in images. |
| **AWS KMS** | Customer-managed encryption keys for Kubernetes secrets, Secrets Manager, EFS, logs, CloudTrail and the SNS alarm topic. |
| **Amazon EFS** | Shared file storage for the photos: the backend writes them, the AI service reads them (ReadWriteMany). |
| **Amazon EBS** (gp3) | Block disks: the AI model (20 GiB), the node root volumes, and the old SQLite volume (5 GiB, kept as the source of the one-off import into RDS). Encrypted. |
| **AWS IAM** | Roles and least-privilege policies: node role, **IRSA** roles for each controller, and the **OIDC** role GitHub Actions uses (no stored keys). |
| **Amazon CloudWatch** | Container Insights metrics and logs, a dashboard (nodes, pods, ALB traffic and errors, AI latency), and 8 alarms. |
| **Amazon SNS** | Sends alarm notifications by e-mail. |
| **AWS CloudTrail** | Audit log of every AWS API call (who did what), stored encrypted in S3. |
| **AWS Budgets** | E-mails at 50 %, 80 % and 100 % of a USD 50/month budget. |
| **Amazon S3** | Holds the Terraform state (encrypted, versioned, with locking) and the CloudTrail logs. |

### Kubernetes

| Tool / object | What it does in DustTrack | Where |
| --- | --- | --- |
| **kubectl** | Command-line tool used to inspect, roll out and roll back (`kubectl rollout undo`). | `scripts/eks/*.sh` |
| **Helm chart** (own) | Packages all 33 Kubernetes objects as templates; per-environment values (`values-dev.yaml`, `values-prod.yaml`) set image tag, account, region, HPA limits. | `charts/dusttrack/` |
| **Argo CD** (v3.6, open source) | GitOps controller inside the cluster: watches Git, renders the chart, applies it, shows drift (OutOfSync) and sync history. Limited by an AppProject to this repo and the `dusttrack` namespace. | `infra/eks/modules/gitops`, [GitOps guide](docs/GITOPS_ARGOCD.md) |
| **Deployment / ReplicaSet / Pod** | Run the 4 workloads; a Deployment does rolling updates (`maxSurge 1`, `maxUnavailable 0`) and `kubectl rollout undo` rolls back. | `charts/dusttrack/templates/{frontend,backend,ai-service,ollama}.yaml` |
| **Service** (ClusterIP) | Stable internal names (`backend`, `ai-service`, `ollama-inference`) so pods find each other; none is public. | same files |
| **Ingress** | Tells the AWS Load Balancer Controller to build the ALB, HTTPS listener and WAF link for the frontend. | `charts/dusttrack/templates/ingress.yaml` |
| **HorizontalPodAutoscaler** | Adds frontend (2-6) and AI service (2-4) replicas when CPU passes 60 %, removes them when load drops. | `charts/dusttrack/templates/hpa.yaml` |
| **Probes** (startup / readiness / liveness) | Startup waits for a process to start; readiness keeps traffic away until a pod can really serve (for Ollama: until the model is loaded in memory); liveness restarts stuck containers. | every Deployment |
| **PodDisruptionBudget** | Keeps at least 1 frontend and 1 AI pod during node maintenance. | `charts/dusttrack/templates/pdb.yaml` |
| **NetworkPolicy** | Firewall between pods: deny everything, then allow only frontend → backend → AI service → Ollama (+ DNS, Cognito, model download). | `charts/dusttrack/templates/networkpolicies.yaml` |
| **ResourceQuota / LimitRange** | Caps how much CPU, memory and storage the namespace can use, and sets defaults. Owned by Terraform, because the CI/CD role must not be able to raise its own limits. | Terraform `platform` module |
| **PersistentVolumeClaim / StorageClass** | Ask for EBS (gp3) and EFS storage; the CSI drivers create the actual volumes. | `charts/dusttrack/templates/*storage.yaml` |
| **Pod Security Admission** | Namespace rule that rejects privileged pods (`baseline` enforced, `restricted` audited). | Terraform `platform` module |
| **Helm** | Installs the two controllers below and Argo CD, from Terraform; renders the app chart. | `infra/eks/modules/platform`, `modules/gitops` |
| **AWS Load Balancer Controller** | Watches the Ingress and creates/updates the ALB and its target group; the pod readiness gate makes rollouts lossless. | Helm chart 3.7.1 |
| **External Secrets Operator** | Copies the secret from AWS Secrets Manager into a Kubernetes Secret, using its own IRSA role. | Helm chart 2.15.0, `charts/dusttrack/templates/external-secrets.yaml` |
| **EKS add-ons** | VPC CNI (pod IPs from the VPC), CoreDNS, kube-proxy, Pod Identity agent, **metrics-server** (CPU numbers for the HPA), EBS and EFS CSI drivers, CloudWatch Observability (Container Insights agent + Fluent Bit logs). | Terraform `cluster` module |

### Infrastructure as Code

| Tool | What it does in DustTrack | Where |
| --- | --- | --- |
| **Terraform** (≥ 1.10, AWS provider 5.x) | Creates and destroys the whole AWS platform (152 resources) from code, in 13 modules. | `infra/eks/` |
| **terraform-aws-modules** (vpc 5.21, eks 20.37, iam 5.60) | Well-tested community modules for the VPC, the EKS cluster and the IRSA roles. | `modules/network`, `modules/cluster` |
| **Helm, Kubernetes, TLS, Random providers** | Let Terraform install Helm charts, create namespaces/RBAC, generate the self-signed certificate and passwords. | `infra/eks/versions.tf` |
| **S3 backend with lock file** | Keeps Terraform state remote, encrypted, versioned and locked against parallel runs. | `infra/eks/versions.tf` |
| **Bash scripts** | One command each: `up.sh` (create the platform), `hpa-test.sh` (HPA test), `down.sh` (destroy + check, also run by Infrastructure → destroy), `health-check.sh` (platform health, run by Infrastructure → create). Building, pushing and deploying images is done only by CI/CD and Argo CD. | `scripts/eks/` |
| **AWS CLI** | Used by the scripts for kubeconfig, ECR login and the evidence and clean-up checks. | `scripts/eks/` |

### CI/CD, testing and security scanning

| Tool | What it does in DustTrack | Where |
| --- | --- | --- |
| **GitHub Actions** | The CI pipeline: validate → scan → build → push to ECR → commit the release tag (Argo CD deploys) → verify rollout + smoke test → automatic `git revert` on failure. | `.github/workflows/pipeline.yml` |
| **GitHub OIDC** | Lets the pipeline get short-lived AWS credentials; no AWS keys are stored in GitHub. | `infra/eks/modules/cicd` |
| **GitHub Environments** | The deploy job runs in the `eks-dev` environment; only that environment (and the 2 deployment branches) may assume the AWS role. A required reviewer can be added so a person approves each deployment. | repo settings |
| **Trivy** | Scans for leaked secrets, vulnerable dependencies and image vulnerabilities; blocks images with fixable CRITICAL issues; generates the SBOM (CycloneDX). | pipeline |
| **Checkov** | Scans Terraform and Kubernetes manifests for insecure settings. | pipeline, `infra.yml` |
| **kubeconform** | Checks every manifest against the Kubernetes schema. | `scripts/validate.sh` |
| **actionlint, ShellCheck** | Lint the workflow files and the shell scripts. | local / CI |
| **Dependabot** | Opens pull requests when actions, base images, pip, npm or Terraform versions have updates. | `.github/dependabot.yml` |
| **Git** | Version control: feature branch `dusttrack-eks-deployment`, conventional commit messages. | |

## How it all works, end to end

The project has two separate delivery paths:

| | **Infrastructure** (AWS + cluster add-ons + Argo CD) | **Application** (the 4 workloads) |
| --- | --- | --- |
| Defined in | Terraform, `infra/eks/` (14 modules) | Helm chart, `charts/dusttrack/` |
| Changed by | an operator: `scripts/eks/up.sh` (plan → type `apply`) | a `git push`: the CI/CD pipeline builds and commits the new image tag |
| Applied by | Terraform, from the operator's machine | **Argo CD**, from inside the cluster (pulls from Git) |
| Checked in CI by | `infra.yml` and the `terraform` job (fmt, validate, Checkov); `infra.yml` → *create* builds the platform on request | `pipeline.yml` (tests, scans, build, release, verification) |
| State kept in | S3 (`dusttrack-eks/terraform.tfstate`, versioned, encrypted, locked) | Git (`values-dev.yaml` holds the running tag) + Argo CD sync history |

```mermaid
flowchart TB
  subgraph op[Operator laptop]
    up[scripts/eks/up.sh<br/>terraform plan → apply]
  end
  subgraph gh[GitHub]
    code[(Repository<br/>app code · Helm chart · Terraform)]
    ci[CI/CD pipeline<br/>test · scan · build · release]
  end
  subgraph aws[AWS ap-south-1]
    s3[(S3 Terraform state)]
    ecr[(ECR images)]
    subgraph eks[EKS cluster dusttrack-dev]
      addons[Add-ons + controllers<br/>LB controller · External Secrets]
      argo[Argo CD<br/>namespace argocd]
      app[DustTrack app<br/>namespace dusttrack]
    end
    alb[ALB + WAF + ACM]
  end
  up -->|creates| aws
  up <-->|state| s3
  up -->|installs| addons & argo
  dev([Developer]) -->|git push| code --> ci
  ci -->|push sha-commit| ecr
  ci -->|commit new tag| code
  argo -->|pulls every 60 s| code
  argo -->|helm render + apply| app
  app -->|pull images| ecr
  addons -->|creates| alb --> app
  ci -.->|read-only: rollout + smoke test| app
```

### 1. Infrastructure provisioning (Terraform)

Run once per environment by an operator, never by CI:

```bash
cp infra/eks/terraform.tfvars.example infra/eks/terraform.tfvars   # your IP /32, alarm e-mail, optional demo passwords
scripts/eks/up.sh                                                    # dev; TF_ENV=prod for the prod values
```

`up.sh` runs `terraform init` (S3 backend), `terraform plan`, asks you to type `apply`, applies the saved plan (about 20-25 min;
billing starts), then runs `aws eks update-kubeconfig` so `kubectl` works. Terraform creates everything in dependency order (the *Order* column is approximate; independent resources are created in parallel):

| Order | Module | What it creates |
| --- | --- | --- |
| 1 | `network` | VPC 10.40.0.0/16, 2 public + 2 private subnets in 2 AZs, internet gateway, 1 NAT gateway, flow logs |
| 1 | `kms` | customer-managed KMS key for Secrets Manager, EFS, logs, CloudTrail and the alarm SNS topic |
| 1 | `ecr` | 3 private repositories (`dusttrack-frontend/backend/ai`), immutable tags, scan on push, lifecycle policy |
| 1 | `cicd` | role `dusttrack-dev-github-actions` (trusts the GitHub OIDC provider owned by `infra/bootstrap`) (ECR push to the 3 repos, `eks:DescribeCluster`; trust pinned to this repo's ids) |
| 1 | `cognito` | user pool, app client, groups `inspector` / `supervisor`, the 2 demo users |
| 2 | `secrets` | Secrets Manager secret `dusttrack/dev/app` (generated auth secret, internal API token, Cognito ids) |
| 2 | `cluster` | EKS 1.36 control plane, managed node group (2 × m7i-flex.large, private subnets), 8 pinned add-ons (VPC CNI with network policy, CoreDNS, kube-proxy, Pod Identity agent, metrics-server, EBS CSI, EFS CSI, CloudWatch observability), IRSA roles per controller, access entry for the CI role |
| 3 | `storage` | EFS file system + mount targets in both AZs (shared photo storage) |
| 3 | `tls` | self-signed certificate imported into ACM (no domain available) |
| 3 | `waf` | WAFv2 web ACL (AWS IP reputation, known bad inputs, core rule set, rate limit) with logging |
| 4 | `platform` | in the cluster: namespace `dusttrack` (Pod Security + ALB readiness-gate labels), ResourceQuota, LimitRange, storage classes gp3/EFS, **AWS Load Balancer Controller** and **External Secrets Operator** (Helm), CI group bound to `view` |
| 5 | `gitops` | **Argo CD** (Helm chart `argo-cd`, namespace `argocd`) and, via `argocd-apps`, the AppProject `dusttrack` and the Application `dusttrack` pointing at `charts/dusttrack` on branch `dusttrack-eks-deployment`. Terraform hands Argo CD the values only it knows: ACM certificate ARN, WAF ARN, cluster name |
| 6 | `monitoring` | Container Insights log group, CloudWatch dashboard, 8 alarms → SNS (KMS) → e-mail |
| 6 | `governance` | CloudTrail (S3 bucket, encrypted, versioned), AWS Budget with e-mail alerts |

When `up.sh` finishes, the cluster already has Argo CD, and Argo CD immediately starts deploying the application (section 2).
Infra changes later follow the same path: edit Terraform → push (`infra.yml` checks it) → `terraform plan` → review → `apply`.
`scripts/eks/down.sh` deletes the Argo CD Application (so it cannot re-create the app), deletes the app so the ALB and volumes are
released, waits for the ALB to disappear, runs `terraform destroy`, and checks for leftovers.

### 2. Application provisioning (Helm chart + Argo CD)

The chart `charts/dusttrack/` holds every Kubernetes object of the app:

| Template | Objects |
| --- | --- |
| `configmap.yaml` | `dusttrack-config`: non-secret settings (AI provider, Ollama URL and model, timeouts) |
| `external-secrets.yaml` | SecretStore (AWS Secrets Manager via IRSA) + ExternalSecret → Kubernetes Secret `dusttrack-secrets` |
| `storage.yaml`, `ollama-storage.yaml` | PVCs: photos (EFS, shared), model (EBS gp3), old SQLite volume (EBS gp3, kept); protected from deletion and pruning |
| `frontend.yaml`, `backend.yaml`, `ai-service.yaml`, `ollama.yaml`, `ollama-service.yaml` | 4 Deployments + ClusterIP Services; probes, resources, security context, `change-cause` annotation; Ollama has an init container that downloads the model once onto its volume, and its main container loads the model into memory before it becomes ready |
| `hpa.yaml`, `pdb.yaml` | HPAs (frontend 2-6, ai-service 2-4, 60 % CPU), PodDisruptionBudgets |
| `networkpolicies.yaml` | 13 NetworkPolicies: default deny (ingress and egress) + allow rules so each pod reaches only its next hop (plus DNS, Cognito, model download) |
| `ingress.yaml` | ALB Ingress: HTTPS 443 with the ACM certificate, HTTP → HTTPS, WAF attached, target type `ip` |

Values: `values.yaml` (defaults) + `values-dev.yaml` (account, region, cluster, **`image.tag`**, change cause) or `values-prod.yaml`.

What Argo CD does, every 60 seconds:

1. Fetches branch `dusttrack-eks-deployment` and renders the chart with `values-dev.yaml` + the Terraform parameters (`helm template`).
2. Compares the result with the live objects in namespace `dusttrack`. Equal → *Synced*. Different → *OutOfSync*.
3. If Git changed (automated sync), it applies only the changed objects. Kubernetes then does the work:
   * External Secrets creates `dusttrack-secrets` from Secrets Manager;
   * Deployments roll out: one new pod (`maxSurge 1`), wait until it is Ready **and** healthy in the ALB (readiness gate), then
     remove one old pod (`maxUnavailable 0`); the backend also rolls one pod at a time (database in RDS); Ollama uses `Recreate` (single-writer model volume);
   * the AWS Load Balancer Controller creates/updates the ALB from the Ingress, attaches WAF and the certificate, and registers
     pod IPs as targets.
4. Reports health (*Healthy* / *Progressing* / *Degraded*) and records the revision in its history.

Argo CD settings that matter: `prune: true` (objects removed from Git are deleted; PVCs excepted), **self-heal off** (so
`kubectl rollout undo` still works for the UC07 demo and shows up as OutOfSync), AppProject limited to this repo and namespace
`dusttrack`, no cluster-wide objects. Details: [docs/GITOPS_ARGOCD.md](docs/GITOPS_ARGOCD.md).

#### How the AI model gets ready (Ollama start-up)

Loading the 3 GB model into memory takes 1-3 minutes on CPU. Ollama therefore loads it **when it starts**, not when the first photo
arrives, and keeps it loaded. One script does it ([ensure-model.sh](charts/dusttrack/files/ensure-model.sh)):

```
init container  "ensure-model.sh init":  start Ollama → download the model only if it is not on the volume → verify → exit
main container  "ensure-model.sh serve": start Ollama → load the model into memory (keep_alive -1, same context size and
                                         threads as the AI service) → write /tmp/dusttrack-model-loaded → serve
```

| Probe on the Ollama pod | Checks | While the model loads | Why |
| --- | --- | --- | --- |
| Startup | `GET /api/version` (up to 3 min) | passes within seconds | protects the container only while the server process starts |
| **Readiness** | ready file **and** `ollama show` | **fails**: the pod gets no traffic | no photo reaches Ollama before the model is in memory |
| Liveness | `GET /api/version` | passes | restarts Ollama only if the server hangs |

The wait is in the **readiness** probe on purpose: a failing readiness probe only holds traffic back, however long the load takes,
while a failing startup probe would kill the container and start the load again.

*Why:* before 2026-12-13 the first photo after a start loaded the model itself, and Ollama unloaded it again after 30 idle minutes.
That photo could pass the AI service's 240 s limit and fail with `OLLAMA_TIMEOUT` (on a laptop the load alone took 144 s). After the
fix the first photo on a fresh start passed all 28 smoke checks with no reload. Details: [AI_INFERENCE_ARCHITECTURE.md](docs/AI_INFERENCE_ARCHITECTURE.md).

### 3. The four GitHub Actions workflows

**a) CI/CD** ([pipeline.yml](.github/workflows/pipeline.yml)), on every push of app code to `dusttrack-eks-deployment` or `main`,
on pull requests (first three jobs only), or by *Run workflow*. Pushes that change only `docs/`, `infra/` or `*.md` do not start it.

```mermaid
flowchart LR
  push([git push]) --> t[1 Test]
  push --> tf[2 Terraform checks]
  push --> s[3 Security scans]
  t & tf & s --> b[4 Build ×3<br/>scan · SBOM · push]
  b --> r[5 Release<br/>commit tag]
  r --> g[(Git)]
  argo[Argo CD] -- pulls --> g
  argo --> k8s[rolling update]
  r --> v{wait for new image<br/>rollout · smoke test}
  k8s -.-> v
  v -->|OK| done([live])
  v -->|fail| rb[git revert →<br/>Argo CD rolls back]
```

| # | Job | Steps | Fails when |
| --- | --- | --- | --- |
| 1 | **Validate** | frontend production build; Compose config check; `helm lint --strict` + `helm template`; kubeconform (strict Kubernetes schema) | the build is not valid |
| 2 | **Terraform** | `terraform fmt -check`, `validate` of `infra/eks` and `infra/bootstrap` (no AWS access) | format/validation error |
| 3 | **Security** | gitleaks over the whole git history; Trivy secret + dependency + Dockerfile scan; Checkov on the rendered chart | a secret is found |
| 4 | **Build** (frontend, backend, ai in parallel) | sign in to AWS with **OIDC** (no keys) → `docker build` (amd64) → Trivy image gate → CycloneDX SBOM (artifact) → push `sha-<commit>` to ECR (immutable) → digest in the run summary | a fixable CRITICAL CVE |
| 5 | **Release** (environment `eks-dev`, one at a time) | commit `image.tag: sha-<commit>` to `charts/dusttrack/values-dev.yaml` as `release(dev): sha-<commit>` (bot commit, does not retrigger) → OIDC → kubeconfig (read-only `view`) → `scripts/eks/wait-for-release.sh` waits until backend, ai-service and frontend run the new tag and their rollouts finish (15 min max) → smoke test `https://<ALB>/healthz` and `/api/health` → release report | rollout or smoke test fails → **`git revert`** of the release commit, push, wait for Argo CD to roll back; job stays red |

**b) Infrastructure** ([infra.yml](.github/workflows/infra.yml)), *Actions → Infrastructure → Run workflow*, choose the action:
* **check** (also automatic on every change under `infra/`): `terraform fmt`, `validate` (platform and bootstrap), Checkov on all
  Terraform. No AWS access.
* **create**, the **one-click build**, also used to **apply Terraform changes to the running platform** (it never deletes): type `create dusttrack-dev`, approve the run (GitHub environment `infra-create`, you as
  required reviewer). Checks → OIDC sign-in as the Terraform role → `terraform plan` → **refuses if anything would be destroyed or
  replaced** → `terraform apply` (about 25 min; this also installs **Argo CD** and its Application) →
  [scripts/eks/health-check.sh](scripts/eks/health-check.sh) (nodes Ready, every add-on and Argo CD available, Secrets Manager
  store valid, Argo CD application present) → starts the CI/CD pipeline, which builds the images; Argo CD deploys them. Personal
  values come from the repository secrets `ALARM_EMAIL` and `DEMO_PASSWORDS` (HCL map `{inspector1="...", supervisor1="..."}`);
  on an existing platform both are required (otherwise live values would change). On a running cluster the guard also refuses
  any change to cluster admin access (EKS access entries), and the plan is listed in the run summary.
  If the platform already exists the run says so first ("Platform already created": cluster status, Kubernetes version,
  resources in state); if Git and AWS already match it reports "nothing to apply" and skips the apply.
  **RDS:** the run also reports "RDS already exists" (status, PostgreSQL version, class, Multi-AZ) and keeps it as it is. When RDS
  does not exist it is created new, or restored with the input `restore_snapshot` (`latest` = the newest final snapshot kept by
  destroy, or a snapshot id).
* **destroy**, the **one-click teardown**: type `destroy dusttrack-dev`, approve the run (environment `infra-destroy`). Runs
  `scripts/eks/down.sh`: deletes the Argo CD Application, deletes the app (the controllers remove the ALB and EBS volumes),
  `terraform destroy` of everything in `infra/eks` (about 15-20 min), then a leftover check in the run summary and as an artifact.
  **RDS:** the input `rds_final_snapshot` decides: `yes` (default) takes a snapshot `dusttrack-dev-final-<date>` first, which is kept
  (a few cents a month) and restorable by *create*; `no` deletes the database, its Multi-AZ standby and all backups for good.
  Kept on purpose: the state bucket, the Terraform role and the GitHub OIDC provider (`infra/bootstrap`, so *create* works again)
  and the separate legacy prototype. Afterwards set `EKS_DEPLOY_ENABLED=false`.

Both refuse a wrong confirmation text or another branch, and never run at the same time as a release or rollback.

**c) Rollback** ([rollback.yml](.github/workflows/rollback.yml)), *Actions → Rollback → Run workflow*, in two steps (GitHub cannot
show a live list in the form):
1. action **list**: for each Deployment (frontend, backend, ai-service) a table of its previous versions: revision, image tag,
   date, change cause, whether the image is still in ECR, and which one is current. Read-only.
2. action **rollback**: choose the **deployment** (`all` = the whole release, or one service) and paste a **version** from the list
   (empty = the one before the current). The workflow changes the tag in Git (`charts/dusttrack/values-dev.yaml`; one service is
   pinned with `image.<name>Tag`), Argo CD rolls it back with a normal rolling update, and the workflow waits for the rollout. The
   next release clears any pin.

**d) HPA test** ([hpa-test.yml](.github/workflows/hpa-test.yml)), *Actions → HPA test → Run workflow* (load seconds, default 180):
runs [scripts/eks/hpa-test.sh](scripts/eks/hpa-test.sh), a CPU busy-loop inside the frontend and ai-service pods (`kubectl exec`,
wrapped in `timeout`), and reports PASS/FAIL for scale-out (frontend 2 → up to 6, ai-service 2 → up to 4) and scale-in back to 2.
About 10-15 minutes; the output is attached as an artifact. Kubernetes access: the CI role, which has `view` plus `pods/exec`
(Role `hpa-tester`) in the app namespace only.

Plus **Dependabot** ([.github/dependabot.yml](.github/dependabot.yml)): pull requests for updates of GitHub Actions, Docker base images, pip, npm and Terraform.

### 4. Ways to roll back

| Method | How | What happens |
| --- | --- | --- |
| Automatic | release fails its checks | CI reverts the release commit; Argo CD deploys the previous tag |
| GitOps, manual | Rollback workflow, or `git revert <release commit>` + push | Argo CD deploys the older tag (rolling) |
| kubectl (UC07 task) | `kubectl -n dusttrack rollout undo deploy/frontend` | previous ReplicaSet scaled up at once; Argo CD shows OutOfSync until Git is changed or the app is synced back |

### 5. Who may do what

| Identity | AWS | Kubernetes |
| --- | --- | --- |
| Operator (`parth-terraform`, MFA) | everything (Terraform) | cluster admin |
| Infrastructure workflow, *create* and *destroy* (`dusttrack-terraform-deployer`, OIDC, environments `infra-create` / `infra-destroy` only) | Terraform role: project services in ap-south-1 and project name prefixes only; cannot create IAM users/keys or delete the state bucket | cluster admin (creates the cluster; removes the app before `terraform destroy`) |
| CI (`dusttrack-dev-github-actions`, OIDC, this repo + 2 branches + `eks-dev` only) | push to 3 ECR repos, describe the cluster | **`view`** in `dusttrack` (read rollouts; no changes, no secrets) |
| Argo CD (in cluster) | none | applies only this repo's chart into `dusttrack`; no cluster-wide kinds, no quota/limit/RBAC |
| Controllers (IRSA) | each its own role: LB controller, External Secrets (one secret), EBS/EFS CSI, CloudWatch | their own service accounts |

**One-time GitHub setup** (Settings → Secrets and variables → Actions → **Variables** → *Repository variables*):
`AWS_DEPLOY_ROLE_ARN`, `EKS_CLUSTER_NAME` (from `terraform -chdir=infra/eks output`) and `EKS_DEPLOY_ENABLED=true`, plus an
environment named `eks-dev`. Without them, test and scan jobs still run and build/release are skipped. For Infrastructure *create* / *destroy* also:
variable `AWS_TERRAFORM_ROLE_ARN` (`terraform -chdir=infra/bootstrap output -raw terraform_role_arn`), environments
`infra-create` and `infra-destroy` with yourself as required reviewer, and (optional) secrets `ALARM_EMAIL` and `DEMO_PASSWORDS`.

**Status (2026-12-12):** first GitOps release green end to end: [run 49003775264](https://github.com/parth1234560/DustTrack-theProject/actions/runs/49003775264)
built `sha-12a54cd`, committed `release(dev): sha-12a54cd`, Argo CD synced all 33 objects (Synced/Healthy), CI verified the rollout
and smoke test; end-to-end test 23/23 afterwards. `kubectl rollout undo` + Argo CD drift detection + re-sync recorded with 0 failed
requests ([evidence](docs/evidence/05-cicd/README.md)). The earlier push-based deploy ([run 48939842573](https://github.com/parth1234560/DustTrack-theProject/actions/runs/48939842573))
and its OIDC fix are kept in the same evidence folder.

## Validate the code (no AWS needed)

```bash
sh scripts/validate.sh             # frontend build, Helm lint + kubeconform (runs in Docker)
```

This branch is cloud-only. The local Docker Compose version of the app lives on branch `local-setup`.

## Deploy to AWS

```bash
cp infra/eks/terraform.tfvars.example infra/eks/terraform.tfvars   # region, your IP, alert e-mail
scripts/eks/up.sh                                # Terraform builds everything, incl. Argo CD   (~25 min)
# ECR is empty after a rebuild: run the pipeline once (GitHub → Actions → CI/CD → Run workflow, or git push).
# It builds and pushes the images and commits the new tag; Argo CD then deploys it.

scripts/eks/hpa-test.sh                          # optional: HPA scale-out -> scale-in test
scripts/eks/down.sh                              # destroy everything + clean-up check
```

`TF_ENV` picks the environment (`dev` default, `prod`): values in [infra/environments/](infra/environments/README.md), same modules.
State bucket and Terraform role: [infra/bootstrap/](infra/bootstrap/README.md). Live demo: [docs/ESE_DEMO_GUIDE.md](docs/ESE_DEMO_GUIDE.md).

Full guide: [docs/EKS_DEPLOYMENT.md](docs/EKS_DEPLOYMENT.md)

**Cost:** about **USD 0.52/hour** (~$12.5/day; RDS Multi-AZ is about USD 0.05/hour of it) while running, $0 when destroyed ([estimate](docs/COST_ESTIMATE.md)). An AWS Budget e-mails you at 50/80/100 %.

## What was proven on the live cluster

Recorded twice on 2026-12-11 with an evidence script (since removed), probing the public URL every 0.5 s: on the first build (then destroyed)
and on a full redeployment from zero ([report](docs/LIVE_DEPLOYMENT_REPORT.md), [evidence](docs/evidence/README.md)):

| Scenario | First build | Redeployment |
| --- | --- | --- |
| Rolling update (`maxSurge 1`, `maxUnavailable 0`) | 32/32 requests OK | 18/18 requests OK |
| Rollback with `kubectl rollout undo` | 23/23 requests OK | 42/42 requests OK |
| Failed deploy (image tag missing) → old pods keep serving → undo | - | 66/68 OK (2 lost before reaching the ALB, see report) |
| Self-healing (pod deleted) | 15/15 requests OK | 17/17 requests OK |
| Crash (PID 1 killed) | restart 0 → 1 | restart 0 → 1; alarm fired and e-mailed |
| HPA under load | 2 → 5 in ~2 min, back to 2 | 2 → 5 in ~1 min, back to 2 in ~4 min |
| End to end | sign-in → upload → AI result | 22/22 checks: Cognito RS256 tokens, 401 × 3, 403 × 2, AI result, priority 75, supervisor review |
| Terraform | 152 destroyed, leftovers checked | 152 created; afterwards `plan` = no changes |

Zero-downtime rollouts needed four things: the ALB pod readiness gate, a `preStop` drain, a short deregistration delay, and replicas spread across nodes per revision.

## Security highlights

- **No long-lived keys anywhere:** CI uses GitHub OIDC; pods use IRSA; nothing secret is in Git or in images.
- **Identity:** Amazon Cognito (no self sign-up, strong password policy, optional MFA); every request's token is verified (signature, issuer, audience, expiry), and roles come from Cognito groups.
- **Network:** private worker nodes; default-deny ingress *and* egress; each service may call only its next hop.
- **Edge and encryption:** WAF (IP reputation, common exploits, rate limit), TLS 1.2/1.3, KMS for EKS secrets, Secrets Manager, EFS, logs and CloudTrail.
- **Workloads:** non-root containers, dropped capabilities, read-only root filesystems, Pod Security Admission, resource quotas (owned by Terraform, out of CI's reach).
- **Supply chain:** actions pinned to commit SHAs, Trivy blocks critical CVEs, Checkov on Terraform and manifests, Dependabot.

Trade-offs that were accepted, and why: [docs/UC07_SUBMISSION.md §7](docs/UC07_SUBMISSION.md#7-security-summary)

## Honest limits

- **AI is slow on EKS (about 1-3 min per photo).** The AWS account allows only Free Tier instances (1 physical core), so inference runs on CPU. The model is preloaded at start, so the first photo no longer waits for it to load. A GPU node would take seconds. Measured breakdown in [D20](docs/DEVELOPMENT_DECISIONS.md).
- **Ollama runs as a single replica** (one model volume, CPU only). The backend runs 2-4 replicas on Amazon RDS; photos are still on EFS (S3 + presigned URLs would be the next step).
- **Self-signed certificate** (no domain name), so the browser shows a warning.

## Repository layout

```
services/      frontend · backend · ai-service   (each with Dockerfile and tests)
charts/        Helm chart dusttrack: Deployments, Services, Ingress, HPA, PDB, NetworkPolicies, PVCs, ExternalSecret
infra/eks/     Terraform: 14 modules (network, cluster, cognito, waf, gitops/Argo CD, monitoring, governance, ...)
scripts/eks/   up · render · wait-for-release · health-check · hpa-test · down · common (shared helpers)
.github/       pipeline (CI/CD) · rollback · infra checks · Dependabot
tests/         end-to-end, integration and manifest validation
docs/          guides, decisions, UC07 submission, recorded evidence
```

## Documentation

| Doc | Read it for |
| --- | --- |
| [PRESENTATION_GUIDE.md](docs/PRESENTATION_GUIDE.md) | **Start here to present:** story, request flow, AWS + Kubernetes explained, CI/CD, demo script, key numbers, problems solved, glossary |
| [UC07_SUBMISSION.md](docs/UC07_SUBMISSION.md) | Rubric mapping, architecture, Well-Architected, cost, security, demo script, viva notes |
| [UC07_RUBRIC_MAPPING.md](docs/UC07_RUBRIC_MAPPING.md) · [ESE_UC07_GAP_ANALYSIS.md](docs/ESE_UC07_GAP_ANALYSIS.md) | Per criterion: what, why, where, how to demonstrate, evidence; audit with status of every item |
| [LIVE_DEPLOYMENT_PLAN.md](docs/LIVE_DEPLOYMENT_PLAN.md) · [LIVE_DEPLOYMENT_REPORT.md](docs/LIVE_DEPLOYMENT_REPORT.md) | Pre-deployment audit and plan; what the live rebuild actually showed |
| [GITOPS_ARGOCD.md](docs/GITOPS_ARGOCD.md) | Helm chart + Argo CD: how a release flows, Argo CD settings and why, UI access, rollout/rollback/drift demos |
| [ESE_DEMO_GUIDE.md](docs/ESE_DEMO_GUIDE.md) · [UC07_FINAL_AUDIT.md](docs/UC07_FINAL_AUDIT.md) | 5–7 minute demo script with fallbacks; final audit and scorecard (verified vs not verified) |
| [OPERATIONS_RUNBOOK.md](docs/OPERATIONS_RUNBOOK.md) · [MONITORING_RUNBOOK.md](docs/MONITORING_RUNBOOK.md) | Incident procedures; logs, metrics, alarms, self-healing and how to diagnose a failed deployment |
| [COST_ESTIMATE.md](docs/COST_ESTIMATE.md) · [RESOURCE_CLEANUP.md](docs/RESOURCE_CLEANUP.md) | Pricing Calculator inputs and cost model; cleanup plan and legacy-resource inventory |
| [SECURITY.md](docs/SECURITY.md) · [CICD.md](docs/CICD.md) | Security controls and open items; pipeline steps, safeguards, setup, branching |
| [DESIGN_DECISIONS.md](docs/DESIGN_DECISIONS.md) | Platform decisions P1–P20 (EKS, networking, IaC, CI/CD, security, cost) with trade-offs |
| [VIVA_BY_RUBRIC.md](docs/VIVA_BY_RUBRIC.md) | **Viva prep in the order of the evaluation sheet:** the whole flow in one minute, then per criterion what is checked, what to show, likely questions and answers |
| [VIVA_QUESTIONS.md](docs/VIVA_QUESTIONS.md) · [evidence/](docs/evidence/README.md) | 69 viva questions with answers; recorded evidence by rubric criterion |
| [EKS_DEPLOYMENT.md](docs/EKS_DEPLOYMENT.md) | Step-by-step AWS deployment and CI/CD setup |
| [ARCHITECTURE.md](docs/ARCHITECTURE.md) · [architecture.png](docs/architecture.png) | AWS architecture, request flow, EKS vs EC2, Well-Architected, HA limits; services, data model |
| [DEVELOPMENT_DECISIONS.md](docs/DEVELOPMENT_DECISIONS.md) | Every decision with alternatives and reasons (D1–D21) |
| [API_DOCUMENTATION.md](docs/API_DOCUMENTATION.md) | REST API reference |
| [AI_INTEGRATION.md](docs/AI_INTEGRATION.md) · [AI_INFERENCE_ARCHITECTURE.md](docs/AI_INFERENCE_ARCHITECTURE.md) | Prompt, output schema, model lifecycle |
| [DOCKER_GUIDE.md](docs/DOCKER_GUIDE.md) | How the images are built and hardened |

---

## Author

**Parth Pathak**: Cloud & DevOps Engineer · B.Tech IT, KIET Group of Institutions (2024–28)
4× AWS Certified · CKAD (Certified Kubernetes Application Developer) · Terraform · Docker · Linux

I like building, automating and deploying cloud infrastructure, then breaking it and fixing it again. DustTrack is that idea end to end: a real app, real infrastructure as code, a real pipeline, and evidence that it holds up under change and load.

[LinkedIn](https://www.linkedin.com/in/parth-pathak-741556217)
