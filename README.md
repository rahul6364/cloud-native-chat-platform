# Cloud Native Chat Platform

A real-time chat application (React, Node.js/Express, Socket.IO, MongoDB) used as a platform-engineering project: one application, two Kubernetes delivery targets, full GitOps and an EKS-grade observability and progressive-delivery setup.

- **Kind on EC2** — Running. A single-node Kind cluster on an Ubuntu EC2 host, deployed via ArgoCD from the `restore-kind-gitops` branch with `values-ec2.yaml`. This is the live, verified environment (ingress-nginx, Docker Hub images, Sealed Secrets). Runbook: [docs/KIND-RUNBOOK.md](docs/KIND-RUNBOOK.md).
- **Amazon EKS** — Implemented, not yet deployed. A production-style target (branch `eks`): Terraform (4 stacks), ECR + cosign-signed images, External Secrets Operator with AWS Secrets Manager, Argo Rollouts canary with ALB traffic routing, and the full observability stack. All code passes fmt/validate/lint; nothing has been applied to AWS yet.

```bash
git clone https://github.com/rahul6364/cloud-native-chat-platform.git
cd cloud-native-chat-platform
```

## Status

| Capability | Status |
|---|---|
| Chat app on Kind/EC2 (ingress-nginx, nip.io hostnames, Docker Hub images) | Running |
| GitOps on Kind: ArgoCD auto-sync + self-heal (`chatapp`, `monitoring-stack`, `loki`, `alloy`) | Running |
| Observability on Kind: Prometheus, Grafana (5 ChatApp dashboards), Loki, Alloy; app metrics scraped via ServiceMonitor | Running |
| CI/CD to Docker Hub with tag bump to `values-ec2.yaml` (`restore-kind-gitops`) | Running |
| HPA autoscaling measured with k6 (backend 2 → 3 replicas) on a local Kind cluster | Running (measured on Kind; autoscaling disabled on the EC2 profile) |
| Terraform stacks: `bootstrap`, `persistent`, `cluster`, `platform` | Implemented, not yet deployed |
| EKS cluster (Kubernetes 1.36, API access entries, KMS secret encryption, managed add-ons, `system` node group) | Implemented, not yet deployed |
| ECR images: IMMUTABLE tags, scan-on-push, keep-15 lifecycle, cosign keyless signing, CycloneDX SBOM | Implemented, not yet deployed |
| External Secrets Operator + AWS Secrets Manager (backend, MongoDB, Grafana credentials) | Implemented, not yet deployed |
| Argo Rollouts canary for the backend (ALB traffic routing + Prometheus analysis) | Implemented, not yet deployed |
| App-of-apps child Applications with sync waves | Implemented, not yet deployed |
| PrometheusRule alerts (SLO burn-rate, rollout health) | Implemented, not yet deployed |
| CI: Trivy CRITICAL gate, SARIF upload, SBOM artifact, OIDC-to-ECR on the `eks` branch | Implemented, not yet deployed |
| EKS load testing (k6), canary demo captures, autoscaling on EKS | Planned |
| Karpenter node pools, HTTPS listener with ACM, multi-AZ NAT HA | Planned |
| Analysis-based failure injection for canary demos | Planned |

Everything marked "Implemented, not yet deployed" lives on the `eks` branch and passes `helm lint`, `terraform validate`, `actionlint`, `kubeconform` and `yamllint` — nothing has been applied to AWS.

## Architecture

Target design (EKS). Built from the manifests in `infra/terraform/` and `helm/chat-app/`.

```mermaid
graph TB
    classDef ext fill:#2d3748,stroke:#4a5568,stroke-width:2px,color:#fff;
    classDef ingress fill:#2b6cb0,stroke:#63b3ed,stroke-width:2px,color:#fff;
    classDef app fill:#2f855a,stroke:#68d391,stroke-width:2px,color:#fff;
    classDef data fill:#c05621,stroke:#fbd38d,stroke-width:2px,color:#fff;
    classDef ops fill:#553c9a,stroke:#b794f4,stroke-width:2px,color:#fff;
    classDef ci fill:#744210,stroke:#ecc94b,stroke-width:2px,color:#fff;

    Users((Users)):::ext --> ALB[ALB<br/>ingress group chatapp-public<br/>target-type ip]:::ingress

    subgraph eks ["Amazon EKS (ap-south-1) — VPC 10.0.0.0/16, private nodes"]
        ALB -->|/ and /api, /socket.io| FE[frontend<br/>Deployment + HPA 2-5]:::app
        ALB -->|canary traffic| CAN[backend-canary<br/>Service]:::app
        ALB -->|stable traffic| ST[Service backend<br/>stable]:::ingress
        RO[Argo Rollout backend<br/>canary + Prometheus analysis]:::app --> CAN
        RO --> ST
        FE --> BE[backend pods<br/>Node.js + Socket.IO]:::app
        BE --> MDB[(MongoDB<br/>StatefulSet, gp3)]:::data
        BE -.->|redis-adapter| RD[Redis]:::data
        subgraph obs ["monitoring namespace"]
            PROM[Prometheus<br/>3d retention, gp3]:::ops
            GRAF[Grafana<br/>ClusterIP]:::ops
            LOKI[(Loki<br/>72h retention, gp3)]:::ops
            ALLOY[Alloy DaemonSet<br/>pod logs]:::ops
            RULES[PrometheusRule<br/>SLO burn-rate + rollouts]:::ops
        end
        BE -->|/metrics| PROM
        ALLOY --> LOKI
        PROM --- GRAF
        RULES --> PROM
    end

    subgraph delivery ["Delivery"]
        GHA[GitHub Actions<br/>build + scan + SBOM + cosign]:::ci
        ECR[(ECR<br/>IMMUTABLE SHA tags)]:::data
        SM[Secrets Manager<br/>chatapp/*]:::data
        ESO[External Secrets<br/>Pod Identity]:::ops
        ARGO[ArgoCD<br/>app-of-apps, waves 0-4]:::ops
    end

    GHA --> ECR
    ECR -->|images| RO
    SM --> ESO
    ESO -->|backend-secrets, mongodb-credentials| RO
    ESO -->|grafana-admin-credentials| GRAF
    ARGO --> RO
```

On **Kind** the same application stack runs behind ingress-nginx with a plain backend Deployment (rolling update, no traffic splitting), images from Docker Hub, Sealed Secrets instead of External Secrets, and Prometheus without persistent storage. Details: [docs/KIND-RUNBOOK.md](docs/KIND-RUNBOOK.md).

## Tech stack

| Layer | Technology | Version (as pinned in the repo) |
|---|---|---|
| Backend | Node.js, Express, Socket.IO, MongoDB (mongoose), prom-client | node:22-alpine, socket.io ^4.8.3, mongoose ^8.8.1 |
| Real-time scaling | `@socket.io/redis-adapter` over in-cluster Redis | adapter ^8.3.0, redis 7.4-alpine |
| Frontend | React, TailwindCSS, Zustand, Vite, nginx | node:22-alpine build, nginx:alpine |
| Packaging | Helm chart `chat-app` | chart 0.1.0 |
| Kind target | Kind + ingress-nginx, Docker Hub images | kind v0.30.0 |
| EKS target | terraform-aws-modules/eks | module ~> 21.0 (21.30.2), Kubernetes 1.36 |
| Networking | AWS Load Balancer Controller | chart 3.7.0 |
| Secrets | External Secrets Operator + AWS Secrets Manager | ESO chart 2.15.0 |
| CI/CD | GitHub Actions | Gitleaks, ESLint, CodeQL, Trivy, cosign |
| Observability | kube-prometheus-stack, Loki, Alloy | 94.2.0 / 7.7.0 / 1.16.0 |
| GitOps | Argo CD | charts argo-cd 10.20.0, argocd-apps 2.0.10 |

## Key design decisions

| Decision | Implemented as | Why |
|---|---|---|
| Four Terraform stacks with different lifetimes | `bootstrap` (state bucket, local state, `prevent_destroy`), `persistent` (ECR, OIDC, budget — long-lived), `cluster` (VPC + EKS — destroyable per session), `platform` (in-cluster: ALB controller, gp3 class, Argo CD — destroyable) | The state bucket and image repos must outlive demo sessions; clusters are disposable. See [infra/terraform/README.md](infra/terraform/README.md) |
| EKS access entries (`authentication_mode: API`) | `enable_cluster_creator_admin_permissions = true` plus optional `AmazonEKSClusterAdminPolicy` entries from `var.admin_principal_arns` | No `aws-auth` ConfigMap to hand-edit; human access is explicit IAM |
| Pod Identity for EBS CSI / ALB controller / External Secrets | `eks-pod-identity` module associations on dedicated service accounts, least-privilege policies (ESO: `GetSecretValue`/`DescribeSecret` on `secret:chatapp/*` only) | No IRSA OIDC-trust plumbing per workload, no static AWS keys |
| IMDSv2 required, hop limit 1 | `metadata_options` on the `system` managed node group | Containerized workloads cannot read node metadata (SSRF mitigation) |
| KMS envelope encryption for Kubernetes Secrets | `encryption_config` + `enable_kms_key_rotation = true` | etcd-stored Secrets are encrypted at rest with an annually rotated key |
| VPC CNI network policy enforcement | `vpc-cni` add-on with `enableNetworkPolicy = "true"` | The Helm values rely on NetworkPolicies (e.g. `albCidr`); enforcement requires the CNI switch |
| Nodes only in private subnets | `subnet_ids` = private subnets for nodes and control-plane ENIs | No public IPs on workloads; egress via NAT |
| Argo CD not exposed publicly | `server.service.type: ClusterIP` in the platform stack; access via port-forward | One less public surface; the UI is only needed per session |
| ALB with `target-type: ip` and shared group | `alb.ingress.kubernetes.io/target-type: ip`, `group.name: chatapp-public` | Pods register directly on target groups; one ALB shared by future ingresses |
| Socket.IO without sticky sessions | `@socket.io/redis-adapter` (Redis pub/sub) and `websocket`-only transport; `sessionAffinity: None` | State is shared through Redis, so no cookie affinity or ClientIP sessionAffinity is configured |
| No secrets in git (EKS) | ExternalSecrets → AWS Secrets Manager (`chatapp/backend`, `chatapp/mongodb`, `chatapp/grafana`); Pod Identity role scoped to `secret:chatapp/*` | Values are seeded by script; rotation never requires a commit |
| Argo Rollouts canary with Prometheus analysis | Inline analysis step: error-rate < 5% and p95 < 1s on canary pods (30s interval, 3 measurements), ALB stickiness 3600s, `progressDeadlineSeconds: 600` | Traffic-weighted canary with automatic abort and snap-back to stable |
| Keyless GitHub OIDC for CI | `chatapp-github-ci` role; trust policy pins the `sub` claim to `repo:…:ref:refs/heads/eks` and `…main` in a single OR condition | No long-lived AWS keys in GitHub; branch-pinned |
| cosign keyless signing of pushed digests | `cosign sign --yes` on each ECR digest after Trivy passes | Signature proves the image came from this exact CI run |
| Immutable SHA-tagged ECR images | `image_tag_mutability = IMMUTABLE`, SHA tags only (never `latest`), keep-15 lifecycle | Tags are content-addressed by commit; overwrites impossible |
| SLO burn-rate alerting | Recording rules `chatapp:slo_errors:burn_rate{1m,5m,30m,6h}`; page at 14.4x (5m+1h), ticket at 6x (30m+6h) against a 99.5% availability target | Multi-window multi-burn-rate per the Google SRE workbook; fast and slow pages cannot be triggered by a brief spike alone |

## GitOps and CI/CD flow

**Kind (Docker Hub) — running:**

1. Push to `restore-kind-gitops` → Gitleaks, ESLint, CodeQL, Docker build, Trivy scan.
2. Images pushed to Docker Hub with the commit-SHA tag (+ `latest`).
3. `update_kind_helm` bumps `backend.image.tag` / `frontend.image.tag` in `helm/chat-app/values-ec2.yaml` and pushes (`chore(kind): update image tags [skip ci]`).
4. ArgoCD app `chatapp` detects the diff and rolls out the new pods.

**EKS (ECR) — implemented:**

1. Push to `eks` → the same scan/build pipeline produces image tars.
2. `eks_ecr_push` assumes `vars.AWS_ROLE_ARN` via OIDC, logs into ECR, fails on CRITICAL Trivy findings, uploads SARIF, publishes CycloneDX SBOMs, pushes SHA-tagged images and signs each pushed digest with cosign.
3. `update_eks_helm_eks` rewrites only the four image lines in `helm/chat-app/values-eks.yaml` (script: `scripts/bump-eks-images.py`) and pushes the `chore(eks)` bump commit.
4. The ArgoCD root Application (app-of-apps) syncs the child Applications in waves:

| Wave | Application | Installs |
|---|---|---|
| 0 | `external-secrets`, `metrics-server`, `argo-rollouts` | ESO chart 2.15.0 (+CRDs), metrics-server 3.14.0 (no `--kubelet-insecure-tls`), Rollouts chart 2.43.12 |
| 1 | `secret-store` | ClusterSecretStore `aws-secrets-manager` + `grafana-admin-credentials` ExternalSecret (monitoring ns) |
| 2 | `monitoring-stack`, `loki`, `alloy` | kube-prometheus-stack 94.2.0, loki 7.7.0, alloy 1.16.0 |
| 3 | `prometheus-rules`, `dashboards` | `PrometheusRule` alerts and Grafana dashboard ConfigMaps |
| 4 | `chat-app` | The app: Rollout, AnalysisTemplate, ExternalSecrets, Services, Ingress |

Waves before 4 guarantee that CRDs, the ECR-pull service accounts and Grafana's credentials all exist before the app needs them. See [deploy/eks/apps/README.md](deploy/eks/apps/README.md).

## Progressive delivery

The backend is an Argo Rollout (`argoproj.io/v1alpha1`, canary strategy with ALB traffic routing):

1. ArgoCD syncs a new pod-template hash; the controller scales the canary ReplicaSet and rewrites the ALB action annotation on the `chat-app` Ingress to split traffic between the `backend-canary` and `backend` target groups.
2. Steps (from `backend.rollout.steps`): 10% → 60s pause → inline Prometheus analysis → 30% → 60s → 60% → 60s pause → full promotion.
3. Two metrics run per pause, 3 measurements 30s apart, `failureLimit: 1`:
   - `error-rate` — 5xx share on app routes (health/metrics probes excluded), pass when empty, NaN or < 5%.
   - `p95-latency` — p95 of `chatapp_http_request_duration_seconds_bucket` on canary pods, pass when empty, NaN or < 1.0 s.
4. An idle canary passes (no-traffic guards); run load during the canary for a real verdict.
5. `progressDeadlineSeconds: 600` aborts a stuck rollout (e.g. a nonexistent image tag), `abortScaleDownDelaySeconds: 30` keeps the failed canary pods for 30s of debugging, and traffic snaps back to stable.
6. ALB target-group stickiness (3600s) keeps users pinned to one target during the window. The pod readiness gate is NOT injected on backend canary/stable pods during selector-swap canaries — see [docs/DEMO.md](docs/DEMO.md).

## Observability

**Metrics** (`backend/src/lib/metrics.js`, exposed at `GET /metrics`, scraped by the `backend` ServiceMonitor):

| Metric | Type | Meaning |
|---|---|---|
| `chatapp_http_requests_total` | Counter (`method`, `route`, `status_code`) | HTTP requests handled by the API |
| `chatapp_http_request_duration_seconds` | Histogram | Request latency (5 ms – 5 s buckets) |
| `chatapp_socket_connections_active` | Gauge | Active Socket.IO connections |
| `chatapp_active_users` | Gauge | Users with an active socket session |
| `chatapp_user_logins_total` | Counter | Successful logins |
| `chatapp_user_registrations_total` | Counter | Successful registrations |
| `chatapp_messages_sent_total` | Counter | Messages saved and delivered |
| `chatapp_registered_users_total` | Gauge | Current MongoDB user count (not online users) |

Plus default Node.js/process metrics with the `chatapp_` prefix.

**Dashboards:** five ChatApp dashboards (`deploy/monitoring/dashboards/` — application overview, user activity, Kubernetes infrastructure, logs and errors, observability) provisioned by the grafana sidecar, alongside the stock kube-prometheus-stack dashboards.

**Logs:** Alloy (DaemonSet) tails `/var/log/pods` on every node and ships to Loki with labels `namespace`, `pod`, `container`, `app`, `node`, `stream`. LogQL examples: `{namespace="chat-app", app="backend", stream="stderr"}`, `{namespace="chat-app", app="mongodb"} | json`. Retention: 72h on EKS, 168h on Kind.

**Alerts** (`deploy/eks/monitoring/rules/`, PrometheusRule labelled `release: monitoring-stack`): `BackendSLOErrorBudgetBurnFast`, `BackendSLOErrorBudgetBurnSlow` (99.5% availability SLO, 14.4x/6x multi-window burn rate over the 5xx ratio excluding `/health` and `/metrics`), `BackendHighLatencyP95`, `BackendPodRestarts`, `BackendDown`, `MongoDown`, `RolloutAborted`, `RolloutDegraded`, `PVCNearlyFull`. Recording rules: `chatapp:slo_errors:ratio_rate{1m,5m,30m,6h}` and `chatapp:slo_errors:burn_rate{1m,5m,30m,6h}`.

## Security

| Area | Control |
|---|---|
| Supply chain | IMMUTABLE SHA-tagged ECR images, Trivy CRITICAL gate + SARIF, CycloneDX SBOM artifact, cosign keyless signatures on pushed digests |
| Secrets | No secrets in git: External Secrets Operator + Secrets Manager (chatapp/*); Sealed Secrets on Kind; sealed ciphertext only in values files |
| IAM | GitHub OIDC role restricted to two branch `sub` claims and ECR push/pull on two repo ARNs; Pod Identity roles scoped per service account |
| Network | NetworkPolicies (enforced by the VPC CNI on EKS), ALB restricted to the VPC CIDR for pod targets, nodes in private subnets, no public IPs on pods |
| Cluster | API access entries (no aws-auth), public endpoint limited by IAM auth + `public_access_cidrs`, KMS envelope encryption for Secrets, control-plane logging, IMDSv2 hop limit 1 |
| Runtime | Non-root backend image, resource requests/limits on every workload, `preload`-free JSON body limit (10 MB), PDBs on frontend/backend |

**Known limitations**

- The EKS API endpoint is public (`endpoint_public_access = true`), mitigated only by IAM authentication and `public_access_cidrs`; production should use a private endpoint with a VPC-internal runner.
- A single NAT gateway serves all private subnets (cost choice; single point of failure).
- MongoDB and Redis run in-cluster (StatefulSet/Deployment) without replication; persistence is a single gp3 volume per stack session.
- The ALB is HTTP-only until a domain and ACM certificate are added; the backend cookie `secure` flag is therefore `false` (env-driven via `COOKIE_SECURE`).
- During canaries the elbv2 pod readiness gate is not injected on backend pods (selector-swap services do not trigger the mutating webhook); the `eks.podReadinessGate` label mainly benefits the frontend.
- Backend auth cookies use `sameSite: strict`, which breaks if the API and UI are ever served from different sites.
- The CI `paths-ignore` for `deploy/**` and `helm/**` means Terraform-only or Helm-only changes rely on the separate `terraform-ci` workflow.

## Repository structure

```
cloud-native-chat-platform/
├── backend/                        # Node.js API + Socket.IO (Dockerfile, src/, tests via CI)
│   └── src/lib/metrics.js          # prom-client metric definitions
├── frontend/                       # React app + nginx (Dockerfile, nginx.conf)
├── helm/chat-app/                  # Application Helm chart (Deployment/Rollout, Services, Ingress,
│   │                               #   HPA, PDB, NetworkPolicy, ServiceMonitor, ESO/SealedSecrets)
│   ├── values.yaml                 # shared defaults
│   ├── values-ec2.yaml             # Kind/EC2 profile (restore-kind-gitops)
│   └── values-eks.yaml             # EKS profile (eks branch)
├── deploy/
│   ├── argocd/                     # Kind ArgoCD Applications (bootstrap with kubectl apply)
│   ├── eks/apps/                   # EKS child Applications (app-of-apps, sync waves)
│   ├── eks/secret-store/           # ClusterSecretStore + Grafana ExternalSecret
│   ├── eks/monitoring/rules/       # PrometheusRule: SLO burn-rate + health alerts
│   ├── eks/storageclass-gp3.yaml   # gp3 StorageClass (EBS CSI, Delete)
│   ├── ingress/                    # Kind public ingresses (grafana, argocd)
│   ├── kind/kind-config.yaml       # Kind cluster with host ports 80/443
│   ├── monitoring/dashboards/      # Grafana dashboard ConfigMaps
│   └── secrets/                    # kubeseal instructions (cert gitignored)
├── infra/terraform/                # bootstrap | persistent | cluster | platform (+ README)
├── scripts/
│   ├── update-ec2-endpoints.sh     # Kind/EC2: nip.io hostname recovery
│   ├── seed-aws-secrets.sh         # EKS: create/update the three Secrets Manager secrets
│   └── bump-eks-images.py          # CI: rewrite ECR repo/tag lines in values-eks.yaml
├── docs/
│   ├── ARCHITECTURE.md             # current + target architecture
│   ├── DEMO.md                     # canary demo runbook
│   └── KIND-RUNBOOK.md             # full Kind/EC2 runbook (moved from this README)
├── docker-compose.yml              # local development (frontend, backend, mongo)
├── load.js                         # k6 load test used for the Kind HPA validation
└── .github/workflows/              # cicd.yml (both targets) + terraform-ci.yml
```

## Infrastructure (Terraform)

| Stack | Purpose | State key | Cost behaviour |
|---|---|---|---|
| `bootstrap` | S3 bucket `chatapp-tfstate-<AWS_ACCOUNT_ID>-ap-south-1` for remote state (versioned, TLS-only, public access blocked) | local state | near zero |
| `persistent` | ECR repos, GitHub OIDC + CI role, cost budget | `persistent/terraform.tfstate` | near zero (empty repos) |
| `cluster` | VPC (10.0.0.0/16, 2 AZs, single NAT), S3 gateway endpoint, EKS 1.36 + `system` node group + KMS | `cluster/terraform.tfstate` | billed while it exists |
| `platform` | ALB controller, gp3 default class, Argo CD + root app, ESO Pod Identity role | `platform/terraform.tfstate` | billed while the cluster exists |

Apply order: `bootstrap` → `persistent` → `cluster` → `platform`. Destroy order: ArgoCD child Applications first, wait until no ALB remains in the VPC, then `platform`, then `cluster` — never `persistent` or `bootstrap`. Exact commands, CI wiring and the decision log: [infra/terraform/README.md](infra/terraform/README.md).

## Running it

**(a) Local development with Docker Compose**

```bash
git clone https://github.com/rahul6364/cloud-native-chat-platform.git
cd cloud-native-chat-platform
docker-compose up -d --build
docker-compose ps
```

Open `http://localhost:8082` (compose maps the frontend to port 8082; backend and mongo run on the compose network — see `docker-compose.yml`).

**(b) Kind on EC2 (running target)** — full runbook with infra setup, sealed-secret re-sealing, ArgoCD install, IP-change recovery, access URLs and troubleshooting: [docs/KIND-RUNBOOK.md](docs/KIND-RUNBOOK.md).

**(c) Amazon EKS (implemented target)** — Terraform apply order, CloudShell commands, CI wiring and teardown: [infra/terraform/README.md](infra/terraform/README.md). Canary promotion and abort demos: [docs/DEMO.md](docs/DEMO.md).

## Cost

Approximate **ap-south-1** on-demand rates while the EKS session is up (estimates — verify against the AWS pricing page):

| Component | Count | Approx USD/hour |
|---|---|---|
| EKS control plane | 1 | ~0.10 |
| t3.large nodes (`system` group, desired 2) | 2 | ~0.17 (2 × ~0.083) |
| NAT gateway (single) | 1 | ~0.045 + data processing |
| ALB (`chatapp-public` group) | 1 | ~0.025 + LCU |
| EBS gp3 (2 × 30Gi nodes, 5Gi Loki, 1Gi MongoDB — ~66 GiB total) | — | ~0.5 USD/month total (gp3 ≈ 0.008 USD per GB-month) — approximate |
| CloudWatch (control-plane logs, 7-day retention) | — | small, usage-based |

Practice: destroy `cluster` and `platform` after each session (see [infra/terraform/README.md](infra/terraform/README.md) TEARDOWN). The Docker Hub/Kind target costs nothing beyond the EC2 instance itself.

## Results

> TODO — the sections below are placeholders; they will be filled after the first real EKS run.

- **Load test (k6) on EKS** — Planned. (The Kind-measured result is documented in [docs/KIND-RUNBOOK.md](docs/KIND-RUNBOOK.md): backend HPA scaled 2 → 3 replicas at the 70% CPU threshold under a 10-VU k6 run.)
- **Canary promotion capture** — Planned (screenshots of the Rollout steps, ALB annotation weights and Prometheus analysis runs).
- **Aborted canary capture** — Planned (progress-deadline abort via a nonexistent image tag, per [docs/DEMO.md](docs/DEMO.md)).
- **Autoscaling on EKS** — Planned.
- **Failure tests** (MongoDB pod kill, node drain with PDBs) — Planned.

## Troubleshooting

The full Kind/EC2 troubleshooting runbook (IP change, pod startup, ArgoCD drift, ingress 502, datasource, Loki, Alloy, PVC issues and the issues/fixes log) lives in [docs/KIND-RUNBOOK.md](docs/KIND-RUNBOOK.md#troubleshooting).

## Contributing

Contributions are welcome! Please report issues or open pull requests.

## License

This project is licensed under the MIT License.
