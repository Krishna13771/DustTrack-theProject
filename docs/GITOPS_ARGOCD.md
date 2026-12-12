# GitOps with Helm and Argo CD

DustTrack deploys the application **pull-based (GitOps)**: the desired state is the Helm chart and its values in Git; **Argo CD**
runs inside the EKS cluster, watches Git and makes the cluster match it. GitHub Actions builds and publishes images and records a
release in Git; it never applies the application to the cluster.

Argo CD is free and open source (Apache 2.0, a graduated CNCF project).

## 1. The flow

```mermaid
flowchart LR
  dev[git push] --> ci[GitHub Actions<br/>test · Terraform checks · scans]
  ci --> build[build · Trivy · SBOM<br/>push ECR sha-&lt;commit&gt;]
  build --> rel[release: commit tag to<br/>charts/dusttrack/values-dev.yaml]
  rel --> git[(GitHub<br/>dusttrack-eks-deployment)]
  argo[Argo CD in EKS] -- polls every 60 s --> git
  argo -- helm template + apply --> k8s[Deployments in namespace dusttrack<br/>rolling update]
  ci -. read-only: wait for image,<br/>rollout status, smoke test .-> k8s
  ci -. on failure: git revert .-> git
```

| Step | Who | What |
| --- | --- | --- |
| 1 | developer | pushes code to `dusttrack-eks-deployment` |
| 2 | GitHub Actions | unit/integration tests, Helm lint + render + kubeconform + 103 manifest rules, Terraform fmt/validate, gitleaks/Trivy/Checkov |
| 3 | GitHub Actions | builds the 3 images, Trivy gate (fixable CRITICAL), SBOM, pushes to ECR with the immutable tag `sha-<commit>` |
| 4 | GitHub Actions | **release**: commits `image.tag: sha-<commit>` to `charts/dusttrack/values-dev.yaml` (`release(dev): …`, by `github-actions[bot]`) |
| 5 | Argo CD | sees the new commit (polls every 60 s), renders the chart, applies the changed objects |
| 6 | Kubernetes | rolling update (maxSurge 1, maxUnavailable 0, ALB readiness gate) |
| 7 | GitHub Actions | read-only: waits until every Deployment runs the new tag and is rolled out, then smoke-tests `/healthz` and `/api/health` through the ALB |
| 8 | GitHub Actions | if 7 fails: `git revert` of the release commit → Argo CD rolls back to the previous tag; the run is red |

First real run: [CI/CD 49003775264](https://github.com/parth1234560/DustTrack-theProject/actions/runs/49003775264) on commit `12a54cd`
→ release commit `4d9a585` → Argo CD synced, all 33 objects Synced/Healthy → E2E 23/23
([evidence](evidence/05-cicd/2026-12-12-gitops-argocd.txt)).

## 2. Where things are

| Part | Location |
| --- | --- |
| Helm chart (13 templates, 33 objects) | [charts/dusttrack/](../charts/dusttrack/) |
| Defaults / dev / prod values | `values.yaml`, `values-dev.yaml` (tag written by CI), `values-prod.yaml` |
| Argo CD install + AppProject + Application (Terraform) | [infra/eks/modules/gitops](../infra/eks/modules/gitops/main.tf) |
| Pipeline (release job) and rollback workflow | [.github/workflows/pipeline.yml](../.github/workflows/pipeline.yml), [rollback.yml](../.github/workflows/rollback.yml) |
| Wait-for-release helper (read-only) | [scripts/eks/wait-for-release.sh](../scripts/eks/wait-for-release.sh) |

Values that change whenever the platform is rebuilt (ACM certificate ARN, WAF ARN, cluster name) are **not** in Git: Terraform
passes them to the Application as Helm parameters.

## 3. Argo CD configuration and why

| Setting | Value | Reason |
| --- | --- | --- |
| Install | Helm chart `argo-cd` 10.20.9 (Argo CD v3.6.6), pinned, by Terraform | the deployment tool is part of the infrastructure code; one `terraform apply` builds it |
| Components | controller, repo-server, server, redis; **no** Dex, notifications or ApplicationSet controller | fits on 2 small nodes (~0.23 vCPU and ~0.6 GiB requested) |
| UI/API exposure | ClusterIP only; `kubectl port-forward` | no new public endpoint; admin password in a Kubernetes Secret, anonymous access off |
| AppProject `dusttrack` | source = this repository only; destination = namespace `dusttrack` only; no cluster-scoped objects; ResourceQuota, LimitRange, Role, RoleBinding blocked | even a malicious chart change cannot escape the namespace or raise its own limits |
| Sync | automated, `prune: true` | Git is the source of truth; objects removed from the chart are removed from the cluster |
| Self-heal | **off** | UC07 task 5 asks for `kubectl rollout undo`; with self-heal on, Argo CD would immediately undo it. Drift is still detected and shown as **OutOfSync** |
| PVCs | `Prune=false, Delete=false` + `helm.sh/resource-policy: keep` | the database, uploads and model volumes are never deleted by a sync |
| Finalizer | none | deleting the Application never deletes the running app (`down.sh` removes the app explicitly) |

## 4. Using it

```bash
# UI (not public)
kubectl -n argocd port-forward svc/argocd-server 8080:443          # open https://localhost:8080 (self-signed)
kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d   # user: admin

# CLI-free status
kubectl -n argocd get application dusttrack                          # SYNC STATUS / HEALTH STATUS
kubectl -n argocd get application dusttrack -o jsonpath='{.status.sync.revision}{"\n"}'
```

Never paste the admin password into documents, screenshots or chat.

## 5. Demo: rolling update and rollback (three ways)

**Rolling update (GitOps).** Push an app change (or run *Actions → CI/CD → Run workflow*). Show the pipeline, the bot's
`release(dev): sha-…` commit, the Argo CD UI moving to the new revision, and `kubectl -n dusttrack rollout status deploy/frontend`.

**Rollback 1: `kubectl rollout undo` (UC07 task 5).**
```bash
kubectl -n dusttrack rollout history deploy/frontend
kubectl -n dusttrack rollout undo deploy/frontend          # rolling update back to the previous ReplicaSet
kubectl -n argocd get application dusttrack               # now OutOfSync: the cluster differs from Git (drift detected)
```
Then bring Git and cluster together again: in the Argo CD UI press **Sync** (back to the Git version), or without the UI:
```bash
kubectl -n argocd patch application dusttrack --type merge \
  -p '{"operation":{"initiatedBy":{"username":"demo"},"sync":{"syncStrategy":{"apply":{}}}}}'
```
or make the rollback permanent in Git (rollback 3). Recorded on 2026-12-12: undo to `sha-33e87f2` with 86/86 requests answered 200,
Argo CD showed `OutOfSync` on `Deployment/frontend`, the sync restored `sha-12a54cd` with 103/103 requests answered 200
([evidence](evidence/09-rolling-update/2026-12-12-gitops-kubectl-undo-and-resync.txt)).

**Rollback 2: Argo CD UI → History and Rollback.** Argo CD allows this only while automated sync is off: disable auto-sync in the
app's details, pick an earlier sync in *History and Rollback*, roll back, and re-enable auto-sync afterwards (otherwise the next Git
commit is not deployed). Not rehearsed yet; rollbacks 1 and 3 are the recommended demo.

**Rollback 3: GitOps (the production way).** *Actions → Rollback → Run workflow* (empty tag = revert the last release commit, or give
a tag such as `sha-33e87f2`). The workflow commits the change; Argo CD rolls back; the workflow waits for the rollout. Every
rollback is a commit, so `git log charts/dusttrack/values-dev.yaml` is the full release and rollback history.

**Drift detection.** Rollback 1 already shows it: any manual change to an object from the chart makes the app OutOfSync and the
UI shows the diff. (Replica counts of frontend and AI service are owned by the HPA and not set in the chart, so scaling them is not
drift.)

## 6. Push vs pull: what changed

| | Before (push) | Now (pull, GitOps) |
| --- | --- | --- |
| Who applies the app | GitHub runner, `kubectl apply` | Argo CD inside the cluster |
| CI rights in Kubernetes | `edit` in `dusttrack` | **`view`** in `dusttrack` (verify only; cannot change anything or read Secrets) |
| Source of truth | whatever CI applied last | Git: chart + values |
| Drift | unnoticed | shown as OutOfSync |
| Rollback | `kubectl rollout undo` | `git revert` (plus `kubectl rollout undo` and the Argo CD UI) |
| Audit trail | CI logs | Git history of `values-dev.yaml` + Argo CD sync history |

## 7. Limits (say them honestly)

* Argo CD polls Git every 60 s (no webhook, because the Argo CD API is not exposed), so a release starts up to ~1-2 minutes after
  the commit.
* Infrastructure (Terraform, including Argo CD itself) is still applied by an operator after reading the plan; running Terraform
  from GitHub Actions needs the scoped role in `infra/bootstrap` (planned, not applied).
* The release commit is pushed with the workflow's `GITHUB_TOKEN`. That works on `dusttrack-eks-deployment`; a protected `main`
  would need a pull-request-based promotion instead.
* Single Argo CD replica (non-HA) to fit the small nodes; if Argo CD is down, the running app is unaffected, only new releases wait.
* On adoption (2026-12-12) Ollama restarted once because its script ConfigMap got a stable name; all other pods were replaced by the
  first GitOps release itself.
