output "ecr_backend_repository_url" {
  description = "Backend image repository URL."
  value       = aws_ecr_repository.app["chatapp-backend"].repository_url
}

output "ecr_frontend_repository_url" {
  description = "Frontend image repository URL."
  value       = aws_ecr_repository.app["chatapp-frontend"].repository_url
}

output "github_ci_role_arn" {
  description = "IAM role the GitHub Actions workflow assumes (store as vars.AWS_ROLE_ARN)."
  value       = aws_iam_role.github_ci.arn
}

output "tfstate_bucket_name" {
  description = "Bootstrap state bucket (informational; created by stack 1)."
  value       = "chatapp-tfstate-${data.aws_caller_identity.current.account_id}-ap-south-1"
}
