# Pod Identity role for the External Secrets Operator. The association binds
# the role to the external-secrets service account (installed by the
# external-secrets child Application, sync wave 0); the policy is read-only
# over the chatapp/* Secrets Manager secrets. Terraform does NOT create the
# secrets themselves - they are seeded with scripts/seed-aws-secrets.sh.

data "aws_caller_identity" "current" {}

module "external_secrets_pod_identity" {
  # checkov:skip=CKV_TF_1:registry module pinned via version constraint ~> 2.0
  source  = "terraform-aws-modules/eks-pod-identity/aws"
  version = "~> 2.0"

  name = "${var.cluster_name}-external-secrets"

  attach_custom_policy      = true
  custom_policy_description = "Read-only access to chatapp/* secrets in AWS Secrets Manager"

  policy_statements = [
    {
      sid = "ReadChatappSecrets"
      # No wildcard actions: read-only over the chatapp/* secret path only.
      actions   = ["secretsmanager:GetSecretValue", "secretsmanager:DescribeSecret"]
      effect    = "Allow"
      resources = ["arn:aws:secretsmanager:${var.aws_region}:${data.aws_caller_identity.current.account_id}:secret:chatapp/*"]
    },
  ]

  associations = {
    external_secrets = {
      cluster_name    = var.cluster_name
      namespace       = "external-secrets"
      service_account = "external-secrets"
    }
  }
}

output "external_secrets_role_arn" {
  description = "Pod Identity role assumed by the External Secrets Operator."
  value       = module.external_secrets_pod_identity.iam_role_arn
}
