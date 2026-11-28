# Terraform — EKS migration (phase 1)

Three independent stacks under `infra/terraform/`. Region: **ap-south-1**.
Terraform >= 1.10 (developed against 1.17.2). Nothing here touches the live
Kind cluster; the EKS side only starts existing once you run these stacks.

| Stack | State | Purpose |
|---|---|---|
| `bootstrap` | local, applied once | S3 bucket `chatapp-tfstate-<ACCOUNT_ID>-ap-south-1` for remote state (versioned, TLS-only, public access blocked, 90-day noncurrent expiry, `prevent_destroy`) |
| `persistent` | remote: `persistent/terraform.tfstate` | ECR repos (`chatapp-backend`, `chatapp-frontend`, IMMUTABLE, scan-on-push, keep-15), GitHub OIDC provider + `chatapp-github-ci` role for Actions, monthly cost budget |
| `cluster` | remote: `cluster/terraform.tfstate` | Phase-1 network only: VPC 10.0.0.0/16, 2 AZs, public/private /24s, single NAT gateway, EKS/ALB/Karpenter subnet tags, S3 gateway endpoint. `eks.tf` is the phase-2 placeholder |

State locking uses S3 native locking (`use_lockfile = true`) — no DynamoDB.

## Provider / module versions

Pinned after checking the Terraform Registry (do not bump blindly):
- `hashicorp/aws` ~> 6.0 (current at authoring: 6.74.0)
- `terraform-aws-modules/vpc/aws` ~> 6.0 (current at authoring: 6.9.0)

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
terraform apply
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

# 4. STACK 3 — cluster network (needs the same backend.hcl pattern)
cd cluster
cp backend.hcl.example backend.hcl
# edit backend.hcl: replace <ACCOUNT_ID>
terraform init -backend-config=backend.hcl
terraform apply
cd ..
```

Outputs to record from `persistent`:
- `ecr_backend_repository_url`, `ecr_frontend_repository_url` → image repos
- `github_ci_role_arn` → GitHub repo *variable* `AWS_ROLE_ARN`
(from `persistent`, see also the CI workflow's `vars.AWS_REGION`)

Outputs to record from `cluster`:
- `vpc_id`, `private_subnet_ids`, `public_subnet_ids`, `vpc_cidr_block`,
  `cluster_name`
- **`vpc_cidr_block` must equal `networkPolicy.albCidr` in
  `helm/chat-app/values-eks.yaml`** (default `10.0.0.0/16`), otherwise the
  ALB→pod traffic is dropped by the NetworkPolicies.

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

Only `cluster` is destroyed between demo sessions; `bootstrap` and
`persistent` are long-lived (ECR images and the CI role are not per-session).

```bash
cd cluster
# BEFORE destroy in phase 2+: delete any load balancers / target groups the
# EKS cluster created (ALBs, NLBs, their security groups), otherwise the VPC
# cannot be torn down. (Phase 1 has none.)
terraform destroy -backend-config=backend.hcl
```

Never destroy `bootstrap` while the other stacks still have state in it
(`prevent_destroy` guards it, but do not try).

## Cost note

The only always-on cost in phase 1 is the **NAT gateway: roughly 4–5 US cents
per hour (~$32–36/month)** plus data processing. The S3 state bucket, ECR
repositories (empty), OIDC provider, IAM role and budget are near zero.
Destroy `cluster` after a session to stop the NAT charge.
