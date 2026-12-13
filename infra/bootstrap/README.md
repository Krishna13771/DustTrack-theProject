# infra/bootstrap: account foundations

Two things that every DustTrack environment depends on and that outlive any single cluster:

| Resource | Why it is separate |
| --- | --- |
| S3 bucket `dusttrack-terraform-state-parth-2026` | holds the Terraform state of every environment (`dusttrack-eks/…` for dev, `dusttrack-eks-prod/…` for prod). A stack cannot create the bucket that stores its own state. |
| IAM role `dusttrack-terraform-deployer` + policy | the identity that runs Terraform for the platform, replacing an IAM user with AdministratorAccess |

**Status:** **applied on 2026-12-13** with the owner's approval: `5 imported, 5 added, 0 changed, 0 destroyed`
([plan evidence](../../docs/evidence/03-terraform/2026-12-12-environment-plans.txt)). The role exists and has EKS cluster-admin
through `cluster_admin_principal_arns` (dev platform apply: `2 added, 0 changed, 0 destroyed`). Bootstrap state is local
(`infra/bootstrap/terraform.tfstate`, git-ignored); keep a copy, it is the only record of what this stack manages. Day-to-day
platform Terraform still runs as `parth-terraform`; the role is used by the GitHub Infrastructure workflow (actions *create* and *destroy*).

## What the configuration does

* **Imports** the existing bucket, its versioning, encryption, public-access block and ownership controls (`imports.tf`). Import does
  not change anything in AWS.
* **Adds** a bucket policy that denies any non-TLS request, and a lifecycle rule that expires old state versions after 90 days.
* Protects the bucket with `prevent_destroy`.
* **Creates** the Terraform execution role. Its policy (`policies/terraform-deployer.json.tftpl`) allows only the services the
  platform uses, only in `ap-south-1`, and - for IAM, S3, ECR, Secrets Manager and Budgets - only resources with this project's
  name prefixes. It explicitly denies creating IAM users or access keys, Organizations/account changes, and deleting the state
  bucket. Validated with IAM Access Analyzer (0 findings) and the IAM policy simulator (22/22 decisions as designed):
  [evidence](../../docs/evidence/06-security/2026-12-12-terraform-role-policy-validation.txt).

## History: where the bucket came from

The bucket was created on 2026-10-09 by an earlier bootstrap configuration (AWS provider 6.x) whose code and **local state** were
never in this repository; a copy is in `Desktop/dusttrack-legacy-terraform-backup/terraform/bootstrap`. That configuration sets
`force_destroy = true`, so a `terraform destroy` there would delete the bucket **and every environment's state**.

## Apply (owner's approval required)

```bash
cd infra/bootstrap
terraform init
terraform plan          # expect: 5 to import, 5 to add, 0 to change, 0 to destroy
terraform apply
terraform output terraform_role_arn
```

Then retire the old configuration so two states never manage the same bucket (local change only, nothing in AWS):

```bash
cd Desktop/dusttrack-legacy-terraform-backup/terraform/bootstrap
terraform state list    # 4 bucket resources
terraform state rm aws_s3_bucket.terraform_state aws_s3_bucket_public_access_block.terraform_state \
  aws_s3_bucket_server_side_encryption_configuration.terraform_state aws_s3_bucket_versioning.terraform_state
```

Optional: move this stack's own state into the bucket. Uncomment `backend "s3" {}` in `versions.tf`, copy `backend.hcl.example` to
`backend.hcl`, and run `terraform init -migrate-state -backend-config=backend.hcl`.

## Switching Terraform to the role (step by step, without lockout)

The IAM user keeps AdministratorAccess until the role has been proven, so nothing can lock you out.

1. Apply the bootstrap (above).
2. Give the role cluster-admin access to EKS (Helm and Kubernetes resources are managed through the EKS API). Add to
   `infra/environments/dev/terraform.tfvars`:
   `cluster_admin_principal_arns = ["arn:aws:iam::862994312911:role/dusttrack-terraform-deployer"]`
   and run `terraform plan` as the user: expect **1 access entry + 1 policy association to add, nothing else**. Apply.
3. Add a profile to `~/.aws/config` (no new keys; the user's credentials are used to assume the role):

   ```ini
   [profile dusttrack-terraform]
   role_arn       = arn:aws:iam::862994312911:role/dusttrack-terraform-deployer
   source_profile = default
   region         = ap-south-1
   ```

4. Prove it: `AWS_PROFILE=dusttrack-terraform terraform plan -var-file=../environments/dev/terraform.tfvars` must say
   *No changes*. If a permission is missing, the error names the action; add it to the policy template and re-apply the bootstrap.
5. Use the profile for every Terraform run (`up.sh`, `down.sh`). A full create/destroy under the role is the final proof.
6. Only then reduce the user: replace `AdministratorAccess` with a policy that allows `sts:AssumeRole` on the role plus read-only
   access, enable MFA on the user and set `require_mfa = true` here. Keep the root account (MFA enabled) as break-glass access.

The build/release pipeline never uses this role: it has its own OIDC role (`dusttrack-dev-github-actions`, ECR push +
`eks:DescribeCluster`, `view` in the app namespace).

## GitHub Infrastructure workflow (create / destroy)

The role also trusts GitHub OIDC tokens, but **only** from jobs of this repository (pinned by owner id 71459513 and repository id
1410885009) running in the GitHub environments in `github_infra_environments` (default `infra-create`, `infra-destroy`). The workflows
[infra.yml](../../.github/workflows/infra.yml) (actions *create* and *destroy*) uses it. Setup:

1. Apply this stack (above); expected plan: *5 to import, 5 to add, 0 to change, 0 to destroy*.
2. Make the role a cluster admin: `cluster_admin_principal_arns` in `infra/environments/dev/terraform.tfvars` (already set), then
   `terraform plan` of `infra/eks`: *2 to add* (access entry + policy association). Apply.
3. GitHub → Settings → Environments → **New environments `infra-create` and `infra-destroy`** → *Required reviewers*: yourself; *Deployment branches*:
   the default branch only.
4. GitHub → Settings → Secrets and variables → Actions → Variables: **`AWS_TERRAFORM_ROLE_ARN`** =
   `terraform output -raw terraform_role_arn`.

**GitHub OIDC provider (since 2026-12-13):** this stack owns the account's `token.actions.githubusercontent.com` provider (adopted
from the platform stack with an `import` block; the platform stack forgets it with a `removed` block). Because this stack is never
destroyed, GitHub can still sign in after a Destroy, which the *create* button needs. Set `github_infra_environments = []` to
remove GitHub's access.
