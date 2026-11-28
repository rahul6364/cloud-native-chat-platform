# --- Argo CD ------------------------------------------------------------------
# ClusterIP only: access is via port-forward (see outputs.tf). No ingress.
# The root app-of-apps Application in the argocd-apps release below picks up
# every child Application manifest committed under deploy/eks/apps/.
resource "helm_release" "argocd" {
  name             = "argocd"
  repository       = "https://argoproj.github.io/argo-helm"
  chart            = "argo-cd"
  namespace        = "argocd"
  create_namespace = true
  version          = local.argocd_chart_version

  values = [yamlencode({
    dex = {
      enabled = false
    }

    server = {
      service = {
        type = "ClusterIP"
      }
      resources = {
        requests = { cpu = "100m", memory = "128Mi" }
        limits   = { cpu = "300m", memory = "512Mi" }
      }
    }

    controller = {
      resources = {
        requests = { cpu = "150m", memory = "256Mi" }
        limits   = { cpu = "500m", memory = "1Gi" }
      }
    }

    repoServer = {
      resources = {
        requests = { cpu = "100m", memory = "128Mi" }
        limits   = { cpu = "300m", memory = "512Mi" }
      }
    }

    redis = {
      resources = {
        requests = { cpu = "50m", memory = "64Mi" }
        limits   = { cpu = "200m", memory = "128Mi" }
      }
    }

    # Notifications and the applicationSet controller stay enabled (defaults).
    notifications  = { enabled = true }
    applicationSet = { enabled = true }
  })]
}

# App-of-apps: ONE root Application, managed by the argocd-apps chart, that
# watches deploy/eks/apps/ in this repo for child Applications.
resource "helm_release" "argocd_root_app" {
  name       = "argocd-root-app"
  repository = "https://argoproj.github.io/argo-helm"
  chart      = "argocd-apps"
  namespace  = "argocd"
  version    = local.argocd_apps_chart_version

  values = [yamlencode({
    applications = {
      root = {
        namespace = "argocd"
        project   = "default"
        source = {
          repoURL        = "https://github.com/rahul6364/cloud-native-chat-platform.git"
          targetRevision = "eks"
          path           = "deploy/eks/apps"
        }
        destination = {
          server    = "https://kubernetes.default.svc"
          namespace = "argocd"
        }
        syncPolicy = {
          automated = {
            prune    = true
            selfHeal = true
          }
          syncOptions = ["CreateNamespace=true"]
        }
      }
    }
  })]

  depends_on = [helm_release.argocd]
}
