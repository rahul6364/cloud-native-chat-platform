variable "aws_region" {
  description = "AWS region for all resources."
  type        = string
  default     = "ap-south-1"
}

variable "cluster_name" {
  description = "Name of the EKS cluster created by the cluster stack."
  type        = string
  default     = "chatapp-eks"
}

# Chart versions verified in the upstream Helm repository indexes:
#   https://aws.github.io/eks-charts/index.yaml        (aws-load-balancer-controller)
#   https://argoproj.github.io/argo-helm/index.yaml   (argo-cd, argocd-apps)
locals {
  alb_controller_chart_version = "3.7.0"
  argocd_chart_version         = "10.20.0"
  argocd_apps_chart_version    = "2.0.10"
}
