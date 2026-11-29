# Terraform — EKS migration

Four independent stacks under `infra/terraform/`. Region: **ap-south-1**.
Terraform >= 1.10 (developed against 1.17.2). Nothing here touches the live
Kind cluster; the EKS side only starts existing once you run these stacks.

| Stack | State | Purpose |
|---|---|---|
| `bootstrap` | local, applied once | S3 bucket `chatapp-tfstate-<ACCOUNT_ID>-ap-south-1` for remote state (versioned, TLS-only, public access blocked, 90-day noncurrent expiry, `prevent_destroy`) |
| `persistent` | remote: `persistent/terraform.tfstate` | ECR repos (`chatapp-backend`, `chatapp-frontend`, IMMUTABLE, scan-on-push, keep-15), GitHub OIDC provider + `chatapp-github-ci` role for Actions, monthly cost budget |
| `cluster` | remote: `cluster/terraform.tfstate` | VPC 10.0.0.0/16, 2 AZs, public/private /24s, single NAT gateway, EKS/ALB/Karpenter subnet tags, S3 gateway endpoint **plus the EKS cluster itself** (`eks.tf`): Kubernetes 1.37, API access entries, Pod Identity, encrypted secrets, `system` managed node group |
| `platform` | remote: `platform/terraform.tfstate` | Everything installed inside the cluster: AWS Load Balancer Controller (Pod Identity), gp3 default StorageClass (gp2 annotation removed), Argo CD (ClusterIP) + the app-of-apps root Application watching `deploy/eks/apps/` |

State locking uses S3 native locking (`use_lockfile = true`) — no DynamoDB.

## Provider / module / chart versions

Pinned after checking the Terraform Registry, AWS docs and Helm chart indexes
(do not bump blindly):

| Item | Version | Pin | Verified at |
|---|---|---|---|
| Terraform | 1.17.2 | `required_version = ">= 1.10"` | `api.releases.hashicorp.com/v1/releases/terraform/latest` |
| `hashicorp/aws` | 6.74.0 | `~> 6.0` | `registry.terraform.io/v1/providers/hashicorp/aws` |
| `hashicorp/helm` | 3.3.0 | `~> 3.0` | `registry.terraform.io/v1/providers/hashicorp/helm` |
| `hashicorp/kubernetes` | 3.6.0 | `~> 3.0` | `registry.terraform.io/v1/providers/hashicorp/kubernetes` |
| `terraform-aws-modules/vpc/aws` | 6.9.0 | `~> 6.0` | `registry.terraform.io/v1/modules/terraform-aws-modules/vpc/aws` |
| `terraform-aws-modules/eks/aws` | 21.30.2 | `~> 21.0` | `registry.terraform.io/v1/modules/terraform-aws-modules/eks/aws` |
| `terraform-aws-modules/eks-pod-identity/aws` | 2.11.0 | `~> 2.0` | `registry.terraform.io/v1/modules/terraform-aws-modules/eks-pod-identity/aws` |
| Kubernetes (EKS STANDARD support, pinned one minor behind the newest 1.37) | **1.36** | `kubernetes_version` | `docs.aws.amazon.com/eks/latest/userguide/kubernetes-versions.html` |
| `aws-load-balancer-controller` chart | 3.7.0 | pinned | `aws.github.io/eks-charts/index.yaml` |
| `argo-cd` chart | 10.20.0 | pinned | `argoproj.github.io/argo-helm/index.yaml` |
| `argocd-apps` chart | 2.0.10 | pinned | `argoproj.github.io/argo-helm/index.yaml` |

`.terraform.lock.hcl` files are committed for reproducibility.

## Run order (AWS CloudShell)

```bash
# 0. One-time: install Terraform into the home directory
curl -sSLo tf.zip https://releases.hashicorp.com/terraform/1.17.2/terraform_1.17.2_linux_amd64.zip
unzip -o tf.zip -d ~/.local/bin && rm tf.zip
export PATH="$HOME/.local/bin:$PATH"
terraform version    # >= 1.10

# 1. Clone and branch
git clone https://github.com/rahul6364/cloud-native-chat-platform.git
cd cloud-native-chat-platform
git checkout eks
cd infra/terraform

# 2. STACK 1 — bootstrap (local state; no backend.hcl needed)
cd bootstrap
terraform init -backend=false
terraform apply          # prints the bucket name; record <ACCOUNT_ID>
cd ..

# 3. STACK 2 — persistent (needs the bucket name from step 2)
cd persistent
cp backend.hcl.example backend.hcl
# edit backend.hcl: replace <ACCOUNT_ID> with the account id bootstrap printed
terraform init -backend-config=backend.hcl
# supply the budget alert email WITHOUT committing it:
export TF_VAR_alert_email="ops@example.com"
terraform apply
cd ..

# 4. STACK 3 — cluster (network + EKS; needs the same backend.hcl pattern)
cd cluster
cp backend.hcl.example backend.hcl
# edit backend.hcl: replace <ACCOUNT_ID>
terraform init -backend-config=backend.hcl
terraform apply
cd ..

# 5. STACK 4 — platform (everything inside the cluster)
cd platform
cp backend.hcl.example backend.hcl
# edit backend.hcl: replace <ACCOUNT_ID>
terraform init -backend-config=backend.hcl
terraform apply
cd ..
```

Outputs to record:

- `persistent`: `ecr_backend_repository_url`, `ecr_frontend_repository_url`,
  `github_ci_role_arn` → GitHub repo *variable* `AWS_ROLE_ARN`
- `cluster`: `cluster_name`, `cluster_endpoint`, `cluster_version`,
  `cluster_security_group_id`, `node_security_group_id`, `kms_key_arn`,
  `vpc_id`, `private_subnet_ids`, `public_subnet_ids`
- **`cluster` `vpc_cidr_block` must equal `networkPolicy.albCidr` in
  `helm/chat-app/values-eks.yaml`** (default `10.0.0.0/16`), otherwise the
  ALB→pod traffic is dropped by the NetworkPolicies.
- `platform`: `argocd_port_forward_command`, `argocd_admin_password_command`
  (commands only; secrets are never printed by Terraform)

`TF_VAR_alert_email` (or `terraform.tfvars`) is only needed for `persistent`
and is never committed. `terraform.tfvars.example` shows the shape.

## CI wiring

After `persistent` applies, set these GitHub repository settings:
- Variable `AWS_ROLE_ARN` = `github_ci_role_arn` output
- Variable `AWS_REGION` = `ap-south-1`
- The workflow `ecr_push` job assumes `chatapp-github-ci` via OIDC and only
  runs on `main`. The trust policy allows one `sub` claim per entry in
  `github_branches` (default `eks`, `main`) of `github_repository` (default
  `rahul6364/cloud-native-chat-platform`): a single StringEquals condition
  lists every allowed `repo:<repo>:ref:refs/heads/<branch>` value, so any of
  those branches can assume the role and nothing else can.

## TEARDOWN

`bootstrap` and `persistent` are long-lived (ECR images, the CI role and the
state bucket are not per-session). `cluster` and `platform` can be torn down
after a demo. Destroy in this exact order:

1. **Delete the Argo CD child Applications first** (the app-of-apps syncs
   workloads, and each workload may own an ALB through the ingress):
   ```bash
   kubectl -n argocd delete applications.argoproj.io --all
   ```
2. **Wait until no load balancer remains for this VPC** — otherwise the VPC
   cannot be torn down:
   ```bash
   aws elbv2 describe-load-balancers \
     --query 'LoadBalancers[?VpcId==`<VPC_ID>`].[LoadBalancerArn,DNSName]'
   # must return [] before continuing; if needed, delete ALBs/NLBs explicitly
   ```
3. **Destroy the platform stack** (ALB controller, Argo CD):
   ```bash
   cd platform && terraform destroy -backend-config=backend.hcl && cd ..
   ```
4. **Destroy the cluster stack** (EKS, node groups, NAT):
   ```bash
   cd cluster && terraform destroy -backend-config=backend.hcl && cd ..
   ```
5. **Never destroy** `persistent` (your images, CI role, budget) or
   `bootstrap` (the state bucket itself, guarded by `prevent_destroy`).

## Approximate phase-2 hourly cost (ap-south-1, on-demand, ballpark)

| Item | Approx USD/hour | Note |
|---|---|---|
| EKS control plane | ~0.10 | fixed per cluster |
| 2 × t3.large nodes | ~0.17 (2 × ~0.083) | on-demand Linux |
| NAT gateway (single) | ~0.045 | plus ~$0.045/GB data processing |
| ALB | ~0.025 | plus LCU charges, only while an ingress exists |
| CloudWatch logs/audit | small | API/audit/authenticator, 7-day retention |
| **Total** | **~0.34 USD/hour (~$8/day)** | approximate; verify against the AWS pricing page |

Stop the clock: destroy `cluster` and `platform` when done for the day.

## Decision log

| Decision | Reason |
|---|---|
| **Pod Identity** for EBS CSI and ALB controller | No IRSA OIDC-trust juggling per workload; associations are scoped to service accounts, roles hold least-privilege AWS-managed policies |
| **Access entries with `authentication_mode = "API"`** | No aws-auth ConfigMap to manage; human admins get explicit `AmazonEKSClusterAdminPolicy` entries from `var.admin_principal_arns` |
| **IMDSv2 required, hop limit 1** on node groups | Blocks SSRF-style container access to node metadata (tokens must be fetched from the node itself) |
| **KMS envelope encryption for secrets, rotation on** | etcd-stored Kubernetes Secrets are encrypted at rest; annual automatic rotation without downtime |
| **NetworkPolicies enforced via vpc-cni `enableNetworkPolicy=true`** | The Helm values rely on NetworkPolicies (e.g. `albCidr`); enforcement requires the CNI switch — disabled by default upstream |
| **Nodes only in private subnets** | Workloads get no public IPs; all egress flows through NAT, ingress only through the ALB |
| **Public endpoint with `public_access_cidrs` accepted** | Demo environment: CloudShell/laptop needs API access without a bastion. Auth is IAM + short-lived tokens, not static keys. **Production alternative**: `endpoint_public_access = false` and run CI/ops from a runner inside the VPC (CodeBuild or self-hosted Actions runner) |
| **gp3 as default StorageClass, gp2 annotation removed** | Cheaper and faster than gp2; single default class avoids PVC scheduling ambiguity |
| **Argo CD ClusterIP only (no ingress)** | UI access is per-session via port-forward; one less public surface to protect |
| **S3 state bucket: versioning + TLS-only + public access blocked** | State files can contain secret material in older formats; versioning allows recovery, TLS-only blocks interception |

> Terraform CI (`.github/workflows/terraform-ci.yml`) runs fmt, validate, tflint and Checkov only. It holds no AWS credentials and never plans or applies; all applies run locally.
