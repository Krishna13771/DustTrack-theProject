variable "region" {
  description = "Region of the state bucket and of the platform"
  type        = string
  default     = "ap-south-1"
}

variable "state_bucket_name" {
  description = "S3 bucket for all Terraform state of the project (globally unique)"
  type        = string
  default     = "dusttrack-terraform-state-parth-2026"
}

variable "noncurrent_state_retention_days" {
  description = "How long old state versions are kept (recovery from a bad apply)"
  type        = number
  default     = 90
}

variable "terraform_role_name" {
  description = "IAM role that people assume to run Terraform for the platform"
  type        = string
  default     = "dusttrack-terraform-deployer"
}

variable "terraform_operator_arns" {
  description = "IAM users or roles allowed to assume the Terraform role"
  type        = list(string)
  default     = ["arn:aws:iam::862994312911:user/parth-terraform"]
}

variable "require_mfa" {
  description = "Require MFA when assuming the Terraform role (enable once the operator has an MFA device)"
  type        = bool
  default     = false
}

# ------------------------------------------------------------------ GitHub Actions (Infrastructure create / destroy)
# The GitHub OIDC provider itself is created by the platform stack (infra/eks, modules/cicd); its ARN is
# fixed per account, so this trust keeps working after a rebuild of the platform.
variable "github_infra_environments" {
  description = "GitHub environments whose jobs may assume the Terraform role (empty = no GitHub access)"
  type        = list(string)
  default     = ["infra-create", "infra-destroy"]
}

variable "github_repository_owner" {
  description = "GitHub owner (user or organisation) of the repository"
  type        = string
  default     = "parth1234560"
}

variable "github_owner_id" {
  description = "Numeric id of the GitHub owner (part of the OIDC subject)"
  type        = string
  default     = "71459513"
}

variable "github_repository_name" {
  description = "GitHub repository name"
  type        = string
  default     = "DustTrack-theProject"
}

variable "github_repository_id" {
  description = "Numeric id of the GitHub repository (part of the OIDC subject)"
  type        = string
  default     = "1410885009"
}
