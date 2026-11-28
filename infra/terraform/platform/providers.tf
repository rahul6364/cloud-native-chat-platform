terraform {
  required_version = ">= 1.10"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
    helm = {
      source  = "hashicorp/helm"
      version = "~> 3.0"
    }
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = "~> 3.0"
    }
  }

  # Partial backend configuration. The bucket name is supplied by backend.hcl
  # (never committed; see backend.hcl.example). Run:
  #   terraform init -backend-config=backend.hcl
  backend "s3" {
    region       = "ap-south-1"
    encrypt      = true
    use_lockfile = true
    key          = "platform/terraform.tfstate"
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

# Cluster credentials via the aws CLI exec plugin (CloudShell ships the CLI),
# so no kubeconfig file and no long-lived tokens are stored anywhere.
data "aws_eks_cluster" "this" {
  name = var.cluster_name
}

provider "kubernetes" {
  host                   = data.aws_eks_cluster.this.endpoint
  cluster_ca_certificate = base64decode(data.aws_eks_cluster.this.certificate_authority[0].data)

  exec {
    api_version = "client.authentication.k8s.io/v1beta1"
    command     = "aws"
    args        = ["eks", "get-token", "--cluster-name", var.cluster_name, "--region", var.aws_region]
  }
}

provider "helm" {
  # In helm provider v3 the Kubernetes connection is an object argument.
  kubernetes = {
    host                   = data.aws_eks_cluster.this.endpoint
    cluster_ca_certificate = base64decode(data.aws_eks_cluster.this.certificate_authority[0].data)

    exec = {
      api_version = "client.authentication.k8s.io/v1beta1"
      command     = "aws"
      args        = ["eks", "get-token", "--cluster-name", var.cluster_name, "--region", var.aws_region]
    }
  }
}
