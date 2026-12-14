# GitOps: Argo CD (open source, CNCF graduated) runs inside the cluster and PULLS the application from Git.
#
#   CI (GitHub Actions)  : test -> build -> scan -> push image to ECR -> commit the new tag to
#                          charts/dusttrack/values-<env>.yaml          (CI never touches the cluster for the app)
#   Argo CD (in cluster) : sees the commit -> renders the Helm chart -> applies it -> Kubernetes rolling update
#
# Installed here (Terraform) so the whole platform, including the deployment tool, is code.
# Slim install for 2-vCPU nodes: no Dex (SSO), no notifications controller, no ApplicationSet controller.
# The UI/API is NOT exposed: ClusterIP only, reached with "kubectl port-forward".

resource "helm_release" "argocd" {
  name             = "argocd"
  repository       = "https://argoproj.github.io/argo-helm"
  chart            = "argo-cd"
  version          = var.argocd_chart_version
  namespace        = "argocd"
  create_namespace = true
  wait             = true
  timeout          = 900

  values = [yamlencode({
    dex            = { enabled = false }
    notifications  = { enabled = false }
    applicationSet = { replicas = 0 }
    configs = {
      params = {
        # How often Argo CD checks Git (default 3 min); 60 s keeps the demo responsive.
        "timeout.reconciliation" = "60s"
      }
      cm = {
        # Only the admin account (password in the argocd-initial-admin-secret Secret); no anonymous access.
        "users.anonymous.enabled" = "false"
        "exec.enabled"            = "false"
      }
    }
    controller = {
      resources = { requests = { cpu = "100m", memory = "256Mi" }, limits = { memory = "768Mi" } }
    }
    repoServer = {
      resources = { requests = { cpu = "50m", memory = "128Mi" }, limits = { memory = "384Mi" } }
    }
    server = {
      service   = { type = "ClusterIP" }
      resources = { requests = { cpu = "50m", memory = "128Mi" }, limits = { memory = "256Mi" } }
    }
    redis = {
      resources = { requests = { cpu = "25m", memory = "64Mi" }, limits = { memory = "128Mi" } }
    }
  })]
}

# The AppProject limits what this application may do, whatever the chart contains:
# only this repository, only the app namespace, no cluster-wide objects, and no quota,
# limit or RBAC changes (those stay with Terraform).
resource "helm_release" "dusttrack_app" {
  name       = "argocd-apps"
  repository = "https://argoproj.github.io/argo-helm"
  chart      = "argocd-apps"
  version    = var.argocd_apps_chart_version
  namespace  = "argocd"

  values = [yamlencode({
    projects = {
      dusttrack = {
        namespace                = "argocd"
        description              = "DustTrack application"
        sourceRepos              = [var.repo_url]
        destinations             = [{ server = "https://kubernetes.default.svc", namespace = var.app_namespace }]
        clusterResourceWhitelist = []
        namespaceResourceBlacklist = [
          { group = "", kind = "ResourceQuota" },
          { group = "", kind = "LimitRange" },
          { group = "rbac.authorization.k8s.io", kind = "Role" },
          { group = "rbac.authorization.k8s.io", kind = "RoleBinding" },
        ]
      }
    }
    applications = {
      dusttrack = {
        namespace = "argocd"
        project   = "dusttrack"
        # No resources finalizer: deleting the Application never deletes the running app
        # (scripts/eks/down.sh removes the app explicitly before terraform destroy).
        finalizers = []
        source = {
          repoURL        = var.repo_url
          targetRevision = var.target_revision
          path           = var.chart_path
          helm = {
            releaseName = "dusttrack"
            valueFiles  = [var.values_file]
            parameters  = [for k in sort(keys(var.helm_parameters)) : { name = k, value = var.helm_parameters[k] }]
          }
        }
        destination = { server = "https://kubernetes.default.svc", namespace = var.app_namespace }
        syncPolicy = {
          automated   = { prune = true, selfHeal = var.self_heal }
          syncOptions = ["CreateNamespace=false", "ApplyOutOfSyncOnly=true"]
          # refresh: retry with the newest commit. Without it, a sync that failed on the old image tag keeps
          # retrying that old commit and never sees the new tag the pipeline has committed.
          retry = { limit = 5, refresh = true, backoff = { duration = "10s", factor = 2, maxDuration = "3m" } }
        }
        revisionHistoryLimit = 10
      }
    }
  })]

  depends_on = [helm_release.argocd]
}
