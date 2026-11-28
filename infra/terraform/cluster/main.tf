# STACK 3: cluster — phase 1 is the network only. The EKS control plane and
# node groups arrive in phase 2 as eks.tf, consuming these outputs.

data "aws_availability_zones" "available" {
  # checkov:skip=CKV_AWS_394:AZ names resolve at plan time inside the one target account; pinning zone IDs would hardcode account-specific identifiers into the repo
  state = "available"
}

locals {
  # Two AZs, one public /24 and one private /24 per AZ:
  #   10.0.0.0/24, 10.0.1.0/24 (public), 10.0.10.0/24, 10.0.11.0/24 (private)
  azs             = slice(data.aws_availability_zones.available.names, 0, var.az_count)
  public_subnets  = [for i in range(var.az_count) : cidrsubnet(var.vpc_cidr, 8, i)]
  private_subnets = [for i in range(var.az_count) : cidrsubnet(var.vpc_cidr, 8, i + 10)]

  # Tags every subnet needs so the ALB controller finds them and Karpenter can
  # discover the private subnets.
  common_cluster_tag = {
    "kubernetes.io/cluster/${var.cluster_name}" = "shared"
  }
}

module "vpc" {
  # checkov:skip=CKV_TF_1:module pinned by registry version constraint ~> 6.0; a commit-hash pin would block patch uptake on a registry module
  source  = "terraform-aws-modules/vpc/aws"
  version = "~> 6.0"

  name = "${var.cluster_name}-vpc"
  cidr = var.vpc_cidr

  azs             = local.azs
  public_subnets  = local.public_subnets
  private_subnets = local.private_subnets

  # One NAT gateway shared by all private subnets keeps cost down (~4-5 cents
  # per hour); the tradeoff is a single point of failure and a throughput
  # ceiling across AZs. Revisit before phase 2 if HA networking is required.
  enable_nat_gateway   = true
  single_nat_gateway   = true
  enable_dns_hostnames = true
  enable_dns_support   = true

  # EKS/ALB discovery tags (aws-load-balancer-controller and Karpenter).
  public_subnet_tags = merge(local.common_cluster_tag, {
    "kubernetes.io/role/elb" = 1
  })

  private_subnet_tags = merge(local.common_cluster_tag, {
    "kubernetes.io/role/internal-elb" = 1
    "karpenter.sh/discovery"          = var.cluster_name
  })
}

# S3 gateway endpoint on the private route tables: free, and it keeps image
# layer pulls (ECR stores layers in S3) and state access off the NAT gateway.
resource "aws_vpc_endpoint" "s3_gateway" {
  vpc_id            = module.vpc.vpc_id
  service_name      = "com.amazonaws.${var.aws_region}.s3"
  vpc_endpoint_type = "Gateway"
  route_table_ids   = module.vpc.private_route_table_ids

  tags = {
    Name = "${var.cluster_name}-s3-gateway"
  }
}
