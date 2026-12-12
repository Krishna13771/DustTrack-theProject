variable "argocd_chart_version" {
  description = "argo-cd Helm chart version (argoproj/argo-helm)"
  type        = string
}

variable "argocd_apps_chart_version" {
  description = "argocd-apps Helm chart version (declares the AppProject and Application)"
  type        = string
}

variable "repo_url" {
  description = "Git repository that holds the Helm chart (public; no credentials needed)"
  type        = string
}

variable "target_revision" {
  description = "Branch Argo CD follows"
  type        = string
}

variable "chart_path" {
  description = "Path of the Helm chart in the repository"
  type        = string
}

variable "values_file" {
  description = "Environment values file inside the chart, e.g. values-dev.yaml"
  type        = string
}

variable "app_namespace" {
  description = "Namespace the application is deployed to (created by Terraform, not by Argo CD)"
  type        = string
}

variable "helm_parameters" {
  description = "Chart values that come from Terraform outputs (e.g. certificate and WAF ARNs), never stored in Git"
  type        = map(string)
}

variable "self_heal" {
  description = "Revert manual changes in the cluster automatically. false keeps 'kubectl rollout undo' usable for demos; drift is still shown as OutOfSync"
  type        = bool
}
