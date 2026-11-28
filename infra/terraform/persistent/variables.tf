variable "aws_region" {
  description = "AWS region for all resources."
  type        = string
  default     = "ap-south-1"
}

variable "create_github_oidc_provider" {
  description = "Create the GitHub OIDC provider. Set to false if the account already has one for token.actions.githubusercontent.com."
  type        = bool
  default     = true
}

variable "github_oidc_provider_arn" {
  description = "ARN of an existing GitHub OIDC provider, used only when create_github_oidc_provider = false."
  type        = string
  default     = ""
}

variable "github_branches" {
  description = "GitHub ref claims allowed to assume the CI role (repo rahul6364/cloud-native-chat-platform)."
  type        = list(string)
  default = [
    "repo:rahul6364/cloud-native-chat-platform:ref:refs/heads/eks",
    "repo:rahul6364/cloud-native-chat-platform:ref:refs/heads/main",
  ]
}

variable "budget_limit_usd" {
  description = "Monthly cost budget in USD."
  type        = number
  default     = 100
}

# No default on purpose: the deployer must set TF_VAR_alert_email so budget
# alerts reach a real inbox. See terraform.tfvars.example / README.
variable "alert_email" {
  description = "Email address that receives budget alert notifications."
  type        = string
}
