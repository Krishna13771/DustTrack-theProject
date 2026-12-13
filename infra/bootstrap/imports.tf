# Adopt the state bucket that already exists (created by the earlier, out-of-repo bootstrap configuration).
# Import changes nothing in AWS; "terraform plan" shows these as "will be imported".
import {
  to = aws_s3_bucket.state
  id = "dusttrack-terraform-state-parth-2026"
}
import {
  to = aws_s3_bucket_versioning.state
  id = "dusttrack-terraform-state-parth-2026"
}
import {
  to = aws_s3_bucket_server_side_encryption_configuration.state
  id = "dusttrack-terraform-state-parth-2026"
}
import {
  to = aws_s3_bucket_public_access_block.state
  id = "dusttrack-terraform-state-parth-2026"
}
import {
  to = aws_s3_bucket_ownership_controls.state
  id = "dusttrack-terraform-state-parth-2026"
}

# GitHub OIDC provider, created earlier by the platform stack (infra/eks, which now forgets it with a
# "removed" block). Import only records it in this state; nothing changes in AWS.
import {
  to = aws_iam_openid_connect_provider.github
  id = "arn:aws:iam::862994312911:oidc-provider/token.actions.githubusercontent.com"
}
