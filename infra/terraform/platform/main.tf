# Everything Terraform installs INSIDE the EKS cluster. This stack must be
# applied after the cluster stack: it looks the cluster up by name and fails
# planning if it does not exist yet.

# The VPC is found by its Name tag, which the vpc module sets to
# "<cluster_name>-vpc". No hardcoded IDs.
data "aws_vpc" "cluster" {
  filter {
    name   = "tag:Name"
    values = ["${var.cluster_name}-vpc"]
  }
}

# --- AWS Load Balancer Controller -------------------------------------------
# Pod Identity role/association for its service account are created by the
# cluster stack; here we only install the controller bound to that account.
resource "helm_release" "aws_load_balancer_controller" {
  name       = "aws-load-balancer-controller"
  repository = "https://aws.github.io/eks-charts"
  chart      = "aws-load-balancer-controller"
  namespace  = "kube-system"
  version    = local.alb_controller_chart_version

  # helm provider v3: `set` is an attribute (list of objects), not a block.
  set = [
    { name = "clusterName", value = var.cluster_name },
    { name = "region", value = var.aws_region },
    { name = "vpcId", value = data.aws_vpc.cluster.id },
    { name = "serviceAccount.create", value = "true" },
    { name = "serviceAccount.name", value = "aws-load-balancer-controller" },
    { name = "replicaCount", value = "2" },
    { name = "resources.requests.cpu", value = "100m" },
    { name = "resources.requests.memory", value = "128Mi" },
  ]
}

# --- Storage -----------------------------------------------------------------
# The EKS gp2 class ships as the account default. gp3 becomes the new default,
# so the gp2 default annotation is removed first (setting an annotation to null
# deletes it).
resource "kubernetes_annotations" "gp2_default_removal" {
  api_version = "storage.k8s.io/v1"
  kind        = "StorageClass"

  metadata {
    name = "gp2"
  }

  annotations = {
    "storageclass.kubernetes.io/is-default-class" = null
  }
}

resource "kubernetes_storage_class_v1" "gp3" {
  metadata {
    name = "gp3"

    annotations = {
      "storageclass.kubernetes.io/is-default-class" = "true"
    }
  }

  storage_provisioner    = "ebs.csi.aws.com"
  reclaim_policy         = "Delete"
  volume_binding_mode    = "WaitForFirstConsumer"
  allow_volume_expansion = true

  parameters = {
    type      = "gp3"
    encrypted = "true"
  }

  depends_on = [kubernetes_annotations.gp2_default_removal]
}
