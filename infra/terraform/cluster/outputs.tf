output "vpc_id" {
  description = "VPC the EKS cluster will run in."
  value       = module.vpc.vpc_id
}

output "private_subnet_ids" {
  description = "Private subnets for EKS nodes and internal ALBs."
  value       = module.vpc.private_subnets
}

output "public_subnet_ids" {
  description = "Public subnets for internet-facing ALBs."
  value       = module.vpc.public_subnets
}

output "vpc_cidr_block" {
  description = "VPC CIDR; must equal networkPolicy.albCidr in values-eks.yaml."
  value       = var.vpc_cidr
}

output "cluster_name" {
  description = "EKS cluster name for phase 2."
  value       = var.cluster_name
}

output "cluster_endpoint" {
  description = "EKS API server endpoint."
  value       = module.eks.cluster_endpoint
}

output "cluster_version" {
  description = "Kubernetes version of the EKS control plane."
  value       = module.eks.cluster_version
}

output "cluster_security_group_id" {
  description = "Security group attached to the EKS control plane."
  value       = module.eks.cluster_security_group_id
}

output "node_security_group_id" {
  description = "Security group attached to EKS managed nodes."
  value       = module.eks.node_security_group_id
}

output "kms_key_arn" {
  description = "KMS key used for cluster secrets envelope encryption."
  value       = module.eks.kms_key_arn
}
