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

variable "github_repository" {
  description = "GitHub repository whose OIDC tokens may assume the CI role, as owner/name."
  type        = string
  default     = "rahul6364/cloud-native-chat-platform"

  validation {
    condition     = can(regex("^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$", var.github_repository))
    error_message = "github_repository must be \"owner/name\" (letters, digits, dots, underscores, hyphens)."
  }
}

variable "github_branches" {
  description = "Branches of github_repository whose OIDC tokens may assume the CI role."
  type        = list(string)
  default     = ["eks", "main"]

  validation {
    # No wildcards: each branch is compiled into an exact sub claim
    # repo:<repo>:ref:refs/heads/<branch>.
    condition     = alltrue([for b in var.github_branches : can(regex("^[A-Za-z0-9._/-]+$", b))])
    error_message = "Each branch name must match ^[A-Za-z0-9._/-]+$ (no wildcards)."
  }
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
