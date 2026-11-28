data "aws_caller_identity" "current" {}

locals {
  repos = ["chatapp-backend", "chatapp-frontend"]

  oidc_provider_arn = var.create_github_oidc_provider ? aws_iam_openid_connect_provider.github[0].arn : var.github_oidc_provider_arn

  # One sub claim per allowed branch:
  #   repo:<github_repository>:ref:refs/heads/<branch>
  github_ci_subs = [
    for branch in var.github_branches : "repo:${var.github_repository}:ref:refs/heads/${branch}"
  ]
}

# ECR repositories for the two app images. IMMUTABLE tags: a pushed tag can
# never be overwritten, which makes every deployment point at a distinct image.
resource "aws_ecr_repository" "app" {
  for_each = toset(local.repos)

  name                 = each.value
  image_tag_mutability = "IMMUTABLE"
  force_delete         = true

  image_scanning_configuration {
    scan_on_push = true
  }

  encryption_configuration {
    # AES256 instead of a customer-managed KMS key: fine for this workload.
    encryption_type = "AES256" # checkov:skip=CKV_AWS_136:app images are non-sensitive build artifacts; AES256 is sufficient
  }
}

# Keep only the 15 most recent images per repository.
resource "aws_ecr_lifecycle_policy" "app" {
  for_each = toset(local.repos)

  repository = each.value

  policy = jsonencode({
    rules = [
      {
        rulePriority = 1
        description  = "Expire images beyond the newest 15"
        selection = {
          tagStatus   = "any"
          countType   = "imageCountMoreThan"
          countNumber = 15
        }
        action = {
          type = "expire"
        }
      }
    ]
  })
}

# GitHub OIDC lets the CI workflow exchange a short-lived GitHub token for AWS
# credentials, so no long-lived AWS keys live in GitHub secrets.
resource "aws_iam_openid_connect_provider" "github" {
  count = var.create_github_oidc_provider ? 1 : 0

  url            = "https://token.actions.githubusercontent.com"
  client_id_list = ["sts.amazonaws.com"]
  # AWS stopped validating thumbprints for OIDC providers created after June
  # 2024; the provider resource still requires the argument, so we pass the
  # SHA-1 thumbprints of the chain served by
  # token.actions.githubusercontent.com (Let's Encrypt intermediate + ISRG
  # Root YR, computed 2026-11-28 with openssl).
  thumbprint_list = [
    "cbcfd09ce3cd22d99d94e58f92e9898fbee51a5e",
    "ab9d0263244dd0326eb67015705a667e79cfe998",
  ]
}

# Intended behaviour: chatapp-github-ci may only be assumed via GitHub OIDC,
# with a token whose audience is sts.amazonaws.com AND whose subject is one of
# the allowed repo/branch refs in local.github_ci_subs (OR within the single
# sub condition). Any other repo, branch, ref type or audience is denied.
data "aws_iam_policy_document" "github_ci_trust" {
  statement {
    sid     = "GitHubCIAssumeRole"
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [local.oidc_provider_arn]
    }

    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }

    # Single StringEquals condition on the sub claim with a list of values:
    # values inside ONE condition block are OR, separate condition blocks are
    # AND. Listing every allowed sub here means a token from ANY of the allowed
    # branches can assume the role, and a token matching every value is not
    # required.
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:sub"
      values   = local.github_ci_subs
    }
  }
}

resource "aws_iam_role" "github_ci" {
  name               = "chatapp-github-ci"
  assume_role_policy = data.aws_iam_policy_document.github_ci_trust.json
}

# Scoped push/pull for exactly the two app repositories. GetAuthorizationToken
# is account-wide by AWS design; every other action is ARN-restricted.
data "aws_iam_policy_document" "github_ci_ecr" {
  statement {
    sid       = "ECRGetAuthorizationToken"
    actions   = ["ecr:GetAuthorizationToken"]
    resources = ["*"]
  }

  statement {
    sid = "ECRPushPull"
    actions = [
      "ecr:BatchCheckLayerAvailability",
      "ecr:InitiateLayerUpload",
      "ecr:UploadLayerPart",
      "ecr:CompleteLayerUpload",
      "ecr:PutImage",
      "ecr:BatchGetImage",
      "ecr:GetDownloadUrlForLayer",
    ]

    resources = [
      for name in local.repos : "arn:aws:ecr:${var.aws_region}:${data.aws_caller_identity.current.account_id}:repository/${name}"
    ]
  }
}

resource "aws_iam_role_policy" "github_ci_ecr" {
  name   = "chatapp-github-ci-ecr"
  role   = aws_iam_role.github_ci.id
  policy = data.aws_iam_policy_document.github_ci_ecr.json
}
