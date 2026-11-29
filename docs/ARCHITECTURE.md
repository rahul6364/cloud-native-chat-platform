# Architecture

## Current Architecture (Kind on EC2)

- **Cluster:** Single-node Kind cluster running inside Docker on an Ubuntu EC2 host.
- **Ingress:** `ingress-nginx` routing host-based HTTP and WebSocket traffic (`nip.io` hostnames).
- **Application (`chat-app` namespace):**
  - **Frontend:** React SPA served by Nginx (`ClusterIP`), proxying `/api` and `/socket.io` when accessed via service.
  - **Backend:** Node.js/Express REST API + Socket.IO server (`ClusterIP`), exposing `/health` and `/metrics` (`prom-client`).
  - **Socket.IO Scaling:** Uses `@socket.io/redis-adapter` with in-cluster Redis and `websocket`-only transport so replicas share state without sticky sessions.
  - **Database:** MongoDB StatefulSet (`mongo:7.0`) with a 1Gi PVC.
- **GitOps:** ArgoCD (health endpoint `/healthz`) watches `restore-kind-gitops`. The application ArgoCD `Application` is named `chatapp` (manifest: `deploy/argocd/chat-app.yaml`) and renders `helm/chat-app` with `values-ec2.yaml`.
- **Observability (`monitoring` namespace):** Prometheus Operator (`kube-prometheus-stack`), Grafana, Loki (SingleBinary), and Grafana Alloy DaemonSet.
- **CI/CD:** GitHub Actions runs Gitleaks, ESLint, CodeQL, Docker builds, Trivy scans, pushes to Docker Hub, and bumps `frontend`/`backend` image tags in `helm/chat-app/values-ec2.yaml` on `restore-kind-gitops` (and `values-eks.yaml` on `main`).

## Target EKS Architecture

### Platform (Terraform, four stacks)

- **bootstrap** — S3 state bucket (versioned, TLS-only, public access blocked, `prevent_destroy`).
- **persistent** — ECR repos (IMMUTABLE tags, scan-on-push, keep-15 lifecycle), GitHub OIDC provider + `chatapp-github-ci` role (branch-scoped `sub` claims), monthly cost budget.
- **cluster** — VPC (10.0.0.0/16, 2 AZs, public/private /24s, single NAT, S3 gateway endpoint) and the EKS cluster: Kubernetes 1.36 (pinned one minor behind the newest standard version), `authentication_mode: API` with access entries, public endpoint restricted to `public_access_cidrs`, control-plane logging (api/audit/authenticator, 7-day CloudWatch retention), KMS envelope encryption for Secrets (rotation on), managed add-ons (`eks-pod-identity-agent`, `vpc-cni` with `enableNetworkPolicy=true`, coredns, kube-proxy, aws-ebs-csi-driver via Pod Identity), and a `system` managed node group (t3.large, ON_DEMAND, 2–3 replicas, 30Gi encrypted gp3, IMDSv2 hop limit 1).
- **platform** — in-cluster: AWS Load Balancer Controller (Pod Identity), gp3 default StorageClass (gp2 annotation removed), Argo CD (ClusterIP) with the app-of-apps root Application, and the External Secrets Pod Identity role (`secretsmanager:GetSecretValue`/`DescribeSecret` on `secret:chatapp/*` only).

### Delivery and rollout (branch `eks`)

1. Push → CI builds, scans (fail on CRITICAL), SBOMs, signs by digest (keyless cosign) and pushes SHA-tagged images to ECR.
2. `update_eks_helm_eks` rewrites only the four image lines in `helm/chat-app/values-eks.yaml` and pushes the `chore(eks)` bump commit.
3. ArgoCD app-of-apps syncs child Applications in waves: 0 external-secrets/metrics-server/argo-rollouts → 1 secret-store (ClusterSecretStore + grafana-admin-credentials ExternalSecret) → 2 monitoring-stack/loki/alloy → 3 prometheus-rules/dashboards → 4 chat-app.
4. The backend ships as an Argo **Rollout** (canary): 10% → 60s pause → inline Prometheus analysis (error-rate < 5%, p95 < 1s on canary pods) → 30% → 60% → 60s → full promotion, with ALB traffic routing (`stickinessConfig` 1h), `progressDeadlineSeconds: 600` and `abortScaleDownDelaySeconds: 30`.

### Secrets flow

`scripts/seed-aws-secrets.sh` seeds AWS Secrets Manager (`chatapp/backend`, `chatapp/mongodb`, `chatapp/grafana`). A Pod Identity role scoped to `secret:chatapp/*` lets the External Secrets Operator reconcile `backend-secrets` and `mongodb-credentials` (chat-app namespace) and `grafana-admin-credentials` (monitoring namespace). The ClusterSecretStore and the Grafana ExternalSecret are provisioned ahead of the monitoring stack by the dedicated `secret-store` ArgoCD Application (sync wave 1, before monitoring-stack at wave 2), so Grafana starts with credentials already present. No secret material lives in git.

### Observability

kube-prometheus-stack (Prometheus 3d retention on 5Gi gp3, Grafana ClusterIP with ExternalSecret-provided admin credentials, Loki datasource), Loki (single binary, 5Gi gp3, 72h retention) and Alloy (per-container log tailing, self-logs excluded) are deployed as child Applications; `PrometheusRule` resources carry SLO burn-rate alerts (99.5% availability, 14.4x/6x multi-window) and rollout health alerts.
