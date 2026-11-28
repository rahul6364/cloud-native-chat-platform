variable "aws_region" {
  description = "AWS region for all resources."
  type        = string
  default     = "ap-south-1"
}

variable "cluster_name" {
  description = "EKS cluster name. Also used in subnet discovery tags."
  type        = string
  default     = "chatapp-eks"
}

# MUST match networkPolicy.albCidr in helm/chat-app/values-eks.yaml: the ALB
# (target-type ip) sends traffic to pods from VPC IPs, and the NetworkPolicy
# only allows this CIDR through.
variable "vpc_cidr" {
  description = "CIDR block for the VPC."
  type        = string
  default     = "10.0.0.0/16"
}

variable "az_count" {
  description = "Number of availability zones to use."
  type        = number
  default     = 2
}

variable "public_access_cidrs" {
  description = "CIDRs allowed to reach the EKS public API endpoint."
  type        = list(string)
  default     = ["0.0.0.0/0"]
}

variable "admin_principal_arns" {
  description = "IAM principal ARNs that receive AmazonEKSClusterAdminPolicy access entries on the cluster."
  type        = list(string)
  default     = []
}
