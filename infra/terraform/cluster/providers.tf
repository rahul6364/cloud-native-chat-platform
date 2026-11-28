terraform {
  required_version = ">= 1.10"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }

  # Partial backend configuration. The bucket name is supplied by backend.hcl
  # (never committed; see backend.hcl.example). Run:
  #   terraform init -backend-config=backend.hcl
  backend "s3" {
    region       = "ap-south-1"
    encrypt      = true
    use_lockfile = true
    key          = "cluster/terraform.tfstate"
  }
}

provider "aws" {
  region = var.aws_region

  default_tags {
    tags = {
      Project   = "chatapp"
      ManagedBy = "terraform"
      Repo      = "cloud-native-chat-platform"
    }
  }
}
