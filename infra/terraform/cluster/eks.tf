# Phase 2: EKS control plane, add-ons and the system managed node group.
# The network comes from main.tf; the platform stack installs the in-cluster
# software (ALB controller, gp3 default class, Argo CD).

locals {
  # Add-ons that must exist before any compute is created.
  before_compute_addons = {
    eks-pod-identity-agent = {
      before_compute = true
      most_recent    = true
    }
    vpc-cni = {
      before_compute = true
      most_recent    = true
      # Enforce Kubernetes NetworkPolicies through the CNI.
      configuration_values = jsonencode({
        enableNetworkPolicy = "true"
      })
    }
  }
}

# Pod Identity role for the EBS CSI add-on. The association itself is created
# by the EKS add-on (pod_identity_association below), which can only happen
# once the cluster exists - so this module creates the ROLE only.
module "ebs_csi_pod_identity" {
  # checkov:skip=CKV_TF_1:registry module pinned via version constraint ~> 2.0
  source  = "terraform-aws-modules/eks-pod-identity/aws"
  version = "~> 2.0"

  name = "${var.cluster_name}-ebs-csi"

  attach_aws_ebs_csi_policy = true
}

module "eks" {
  # checkov:skip=CKV_TF_1:registry module pinned via version constraint ~> 21.0
  source  = "terraform-aws-modules/eks/aws"
  version = "~> 21.0"

  name = var.cluster_name
  # Second-newest version under STANDARD support (newest is 1.37): one minor
  # behind the bleeding edge so add-on/compat issues surface upstream first.
  # Verified against https://docs.aws.amazon.com/eks/latest/userguide/kubernetes-versions.html
  # (standard support: 1.37, 1.36, 1.35, 1.34).
  kubernetes_version = "1.36"

  vpc_id                   = module.vpc.vpc_id
  subnet_ids               = module.vpc.private_subnets
  control_plane_subnet_ids = module.vpc.private_subnets

  # API authentication mode: access entries only, no aws-auth ConfigMap.
  authentication_mode                      = "API"
  enable_cluster_creator_admin_permissions = true

  # Extra human admins via access entries.
  access_entries = { for arn in var.admin_principal_arns : arn => {
    principal_arn = arn
    policy_associations = {
      admin = {
        policy_arn = "arn:aws:iam::aws:policy/AmazonEKSClusterAdminPolicy"
      }
    }
  } }

  # Public endpoint is a deliberate tradeoff for a demo environment; see the
  # README risk-acceptance section. Production: private endpoint + VPC runner.
  endpoint_private_access = true
  endpoint_public_access  = true
  # checkov:skip=CKV_AWS_39:public endpoint restricted to var.public_access_cidrs and API-mode auth with short-lived tokens; README documents the acceptance and the production alternative
  # checkov:skip=CKV_AWS_41:same public-endpoint tradeoff; credentials are IAM-based, not static
  endpoint_public_access_cidrs = var.public_access_cidrs

  # Control plane logging: api, audit, authenticator.
  enabled_log_types                      = ["api", "audit", "authenticator"]
  create_cloudwatch_log_group            = true
  cloudwatch_log_group_retention_in_days = 7

  # Secrets envelope encryption with the module KMS key, rotation enabled.
  create_kms_key          = true
  enable_kms_key_rotation = true
  encryption_config = {
    resources = ["secrets"]
  }

  addons = merge(local.before_compute_addons, {
    coredns = {
      most_recent = true
    }
    kube-proxy = {
      most_recent = true
    }
    aws-ebs-csi-driver = {
      most_recent = true
      pod_identity_association = [
        {
          role_arn        = module.ebs_csi_pod_identity.iam_role_arn
          service_account = "ebs-csi-controller-sa"
        },
      ]
    }
  })

  eks_managed_node_groups = {
    system = {
      name           = "system"
      instance_types = ["t3.large"]
      capacity_type  = "ON_DEMAND"
      min_size       = 2
      max_size       = 3
      desired_size   = 2

      labels = { role = "system" }

      block_device_mappings = {
        xvda = {
          device_name = "/dev/xvda"
          ebs = {
            volume_size           = 30
            volume_type           = "gp3"
            encrypted             = true
            delete_on_termination = true
          }
        }
      }

      # IMDSv2 required, hop limit 1: metadata reachable only from the node
      # itself, not from containers one hop away.
      metadata_options = {
        http_tokens                 = "required"
        http_put_response_hop_limit = 1
      }
    }
  }

  # Karpenter (later phase) will discover the node security group via this tag.
  node_security_group_tags = {
    "karpenter.sh/discovery" = var.cluster_name
  }

  tags = {
    # TODO(karpenter): phase 3 - add Karpenter node pools/EC2NodeClasses that
    # discover subnets and the node security group through these tags.
    KarpenterDiscovery = "planned"
  }
}

# Pod Identity role + association for the AWS Load Balancer Controller.
# The association needs the cluster to exist, hence the explicit dependency.
module "alb_controller_pod_identity" {
  # checkov:skip=CKV_TF_1:registry module pinned via version constraint ~> 2.0
  source  = "terraform-aws-modules/eks-pod-identity/aws"
  version = "~> 2.0"

  name = "${var.cluster_name}-alb-controller"

  attach_aws_lb_controller_policy = true

  associations = {
    alb_controller = {
      cluster_name    = var.cluster_name
      namespace       = "kube-system"
      service_account = "aws-load-balancer-controller"
    }
  }

  depends_on = [module.eks]
}
