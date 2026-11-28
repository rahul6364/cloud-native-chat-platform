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
