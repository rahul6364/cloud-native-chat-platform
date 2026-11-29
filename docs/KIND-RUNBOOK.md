# Kind on EC2 — deployment runbook

> **Status:** Running. This target is deployed and verified on the live
> single-node Kind cluster on EC2 (branch `restore-kind-gitops`). This page is
> the moved runbook for that target; the repo-level overview is in
> [README.md](../README.md) and the target design in
> [ARCHITECTURE.md](ARCHITECTURE.md).

The deployment runs on a single **AWS EC2 Ubuntu** instance hosting a [Kind](https://kind.sigs.k8s.io/) cluster, with **ArgoCD** applying everything from Git. This section is the **one-time installation** from a fresh EC2 instance. For a purely local setup, see [Quick Start (Docker Compose)](#quick-start-docker-compose).

### EC2 requirements

| Requirement | Value |
|---|---|
| OS | Ubuntu 22.04 LTS (the current instance runs Ubuntu 24.04.5) |
| Instance size | 2 vCPU / 8 GB RAM recommended (e.g. t3.large) — the full stack incl. monitoring fits comfortably; 2 vCPU / 4 GB works but is tight |
| Disk | 30 GB |
| Security group | Inbound TCP **22** (SSH), **80 + 443** (Kind maps these into the ingress controller) |
| Public IPv4 | Auto-assigned by AWS — **changes when the instance is stopped/started** (see [EC2 Restart & IP-Change Recovery](#ec2-restart--ip-change-recovery)) |

### Ubuntu prerequisites

Install Docker, kubectl, Kind and Helm. Versions this deployment was validated with: Docker 29.x, Kind v0.30, kubectl v1.33, Helm v3.22.

```bash
# Docker (engine + CLI; the Kind node runs inside Docker)
curl -fsSL https://get.docker.com | sudo sh
sudo usermod -aG docker $USER && newgrp docker

# kubectl
curl -LO "https://dl.k8s.io/release/v1.33.13/bin/linux/amd64/kubectl"
sudo install -o root -g root -m 0755 kubectl /usr/local/bin/kubectl

# Kind
[ $(uname -m) = x86_64 ] && curl -Lo ./kind https://kind.sigs.k8s.io/dl/v0.30.0/kind-linux-amd64
sudo install -o root -g root -m 0755 kind /usr/local/bin/kind

# Helm 3
curl -fsSL https://raw.githubusercontent.com/helm/helm/main/scripts/get-helm-3 | bash
```

### Create the Kind cluster

The repo Kind config maps host ports **80/443** into the cluster so NGINX Ingress serves traffic directly on the EC2 public IP — no load balancer needed:

```bash
kind create cluster --config deploy/kind/kind-config.yaml
kubectl cluster-info
kubectl get nodes
```

### Step 2: Core Infrastructure (Ingress & Secrets)

Before deploying the app, we need the "plumbing" for routing and security.

#### 1. Install Ingress-Nginx (Kind optimized)

```bash
kubectl apply -f https://raw.githubusercontent.com/kubernetes/ingress-nginx/main/deploy/static/provider/kind/deploy.yaml
# Wait for it to be ready
kubectl wait --namespace ingress-nginx --for=condition=ready pod --selector=app.kubernetes.io/component=controller --timeout=120s
```

#### 2. Install Sealed Secrets Controller (Crucial)

This project uses **Sealed Secrets** to store credentials safely in Git. Without this, your backend won't start.

```bash
helm repo add sealed-secrets https://bitnami-labs.github.io/sealed-secrets
helm install sealed-secrets sealed-secrets/sealed-secrets -n kube-system
```

### 🔐 Re-sealing Secrets for a New Cluster

Since Sealed Secrets are encrypted with a key unique to each cluster, the ciphertext in `helm/chat-app/values.yaml` (`sealedSecret.encryptedData`) will NOT work on a fresh cluster. Follow these steps to generate your own:

1. **Install the `kubeseal` CLI**:

   ```bash
   curl -Lo kubeseal-linux-amd64.tar.gz https://github.com/bitnami-labs/sealed-secrets/releases/download/v0.36.1/kubeseal-0.36.1-linux-amd64.tar.gz
   tar -xvzf kubeseal-linux-amd64.tar.gz kubeseal
   sudo install -m 755 kubeseal /usr/local/bin/kubeseal
   ```

2. **Fetch the Cluster Certificate**:

   ```bash
   kubeseal --fetch-cert --controller-name=sealed-secrets --controller-namespace=kube-system > deploy/secrets/pub-cert.pem
   ```

3. **Generate your Encrypted Manifest**:

   ```bash
   read -p "Cloudinary Cloud Name: " CLOUD_NAME
   read -p "Cloudinary API Key: " API_KEY
   read -p "Cloudinary API Secret: " API_SECRET
   JWT_SECRET=$(python3 -c "import secrets; print(secrets.token_hex(32))")

   kubectl create secret generic backend-secrets \
     --from-literal=cloudinary-cloud-name="$CLOUD_NAME" \
     --from-literal=cloudinary-api-key="$API_KEY" \
     --from-literal=cloudinary-api-secret="$API_SECRET" \
     --from-literal=jwt-secret="$JWT_SECRET" \
     --namespace chat-app \
     --dry-run=client -o json | \
     kubeseal --format yaml --cert deploy/secrets/pub-cert.pem > /tmp/backend-sealed.yaml
   ```

4. **Copy encrypted values into Helm**:
   Open `/tmp/backend-sealed.yaml`, copy the `encryptedData` fields into `helm/chat-app/values.yaml` under `sealedSecret.encryptedData` (keys: `cloudinaryApiKey`, `cloudinaryApiSecret`, `cloudinaryCloudName`, `jwtSecret`), then commit and push.

---

### Step 3: Option A - Helm Deployment

Recommended way using the Helm chart in `helm/chat-app`.

1. **Install/Upgrade chart**:

   ```bash
   helm upgrade --install chat-app ./helm/chat-app --create-namespace --namespace chat-app
   ```

2. **Render manifests (optional validation)**:

   ```bash
   helm template chat-app ./helm/chat-app --namespace chat-app
   ```

3. **Customize values (optional)**:
   Edit `helm/chat-app/values.yaml` for image tags, ingress host, and resource settings, then run the same `helm upgrade --install` command again.

### Step 3b: HPA, PDB, and Network Policies

The chart enables these by default in `helm/chat-app/values.yaml`:

| Feature | Components | Purpose |
|---------|------------|---------|
| **Resource requests/limits** | frontend, backend, mongodb | Stable scheduling and CPU/memory caps |
| **HPA** | frontend, backend | Scale 2–5 pods on CPU (~70% target) |
| **PodDisruptionBudget** | frontend, backend, mongodb | Safer node drains / upgrades |
| **NetworkPolicy** | frontend, backend, mongodb | Restrict traffic to expected paths only |

**Install metrics-server** (required for HPA on Kind):

```bash
kubectl apply -f https://github.com/kubernetes-sigs/metrics-server/releases/latest/download/components.yaml
kubectl patch deployment metrics-server -n kube-system --type='json' \
  -p='[{"op":"add","path":"/spec/template/spec/containers/0/args/-","value":"--kubelet-insecure-tls"}]'
kubectl rollout status deployment/metrics-server -n kube-system --timeout=120s
```

**Verify after sync:**

```bash
kubectl get hpa,pdb,networkpolicy -n chat-app
kubectl top pods -n chat-app
```

**Disable for local debugging** (in `values.yaml`):

```yaml
frontend:
  autoscaling:
    enabled: false
  replicas: 1
backend:
  autoscaling:
    enabled: false
  replicas: 1
networkPolicy:
  enabled: false
```

> **Note:** Kind's default CNI does not enforce NetworkPolicies. They still apply in production clusters (EKS, GKE, AKS with a policy-aware CNI). For local policy testing, use Kind with [Calico](https://docs.tigera.io/calico/latest/getting-started/kubernetes/kind) or another CNI that supports them.

---

### Step 4: Option B - GitOps Deployment (ArgoCD)

The modern way. ArgoCD will monitor your repository and automatically sync changes.

1. **Install ArgoCD**:

   ```bash
   kubectl create namespace argocd
   kubectl apply -n argocd -f https://raw.githubusercontent.com/argoproj/argo-cd/stable/manifests/install.yaml
   kubectl -n argocd rollout status deployment/argocd-server --timeout=180s
   ```

2. **Access ArgoCD UI**:

   ```bash
   kubectl port-forward svc/argocd-server -n argocd 8081:443
   ```

   Login at `https://localhost:8081` (Username: `admin`).

3. **Get Admin Password**:

   ```bash
   kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath="{.data.password}" | base64 -d && echo
   ```

4. **Connect the Applications**:
   Apply the ArgoCD Application manifests. The live deployment tracks the `restore-kind-gitops`
   branch and renders the Helm chart with `helm/chat-app/values-ec2.yaml` (EC2-specific ingress
   host, image tags, autoscaling-off):

   ```bash
   kubectl apply -f deploy/argocd/chat-app.yaml
   kubectl apply -f deploy/argocd/monitoring.yaml
   kubectl apply -f deploy/argocd/loki.yaml
   kubectl apply -f deploy/argocd/alloy.yaml
   kubectl apply -f deploy/argocd/grafana-secret.yaml
   ```

5. **Apply the public ingresses** (ChatApp's ingress comes from the Helm chart; Grafana and
   ArgoCD ingresses are plain manifests — hostnames must match the current EC2 IP, which
   `scripts/update-ec2-endpoints.sh` sets for you):

   ```bash
   kubectl apply -f deploy/ingress/grafana-ingress.yaml
   kubectl apply -f deploy/ingress/argocd-ingress.yaml
   ```

6. **If the repo is private**, register credentials in ArgoCD once:

   ```bash
   argocd repo add https://github.com/rahul6364/cloud-native-chat-platform.git \
     --username <github-username> --password <github-pat>
   ```

   Or add the repo in the ArgoCD UI under **Settings → Repositories**.

7. **Refresh and sync** in the ArgoCD UI (or CLI):

   ```bash
   argocd app get chat-app
   argocd app sync chat-app
   argocd app sync monitoring-stack
   argocd app sync loki
   argocd app sync alloy
   ```

*ArgoCD pulls from `https://github.com/rahul6364/cloud-native-chat-platform.git` and deploys the Helm chart at `helm/chat-app`.*

### ArgoCD troubleshooting

| Error | Fix |
|-------|-----|
| `unable to resolve 'helm-migration' to a commit SHA` | Branch was never pushed; use `targetRevision: main` in `deploy/argocd/chat-app.yaml` and re-apply. |
| `repository not accessible` | Add GitHub PAT in ArgoCD if the repo is private. |
| SealedSecret sync failed | Re-seal secrets for your cluster (see [Re-sealing Secrets](#-re-sealing-secrets-for-a-new-cluster)). |
| Socket.io `400 Bad Request` / WebSocket closed | Ensure `transports: ["websocket"]` is enabled, Redis (`redis:6379`) is healthy, and ingress WebSocket upgrade headers are intact. |

### Socket.io with multiple backend replicas

Socket.IO uses `@socket.io/redis-adapter` (connected to the in-cluster Redis instance) so backend replicas share room and socket state, and uses `websocket`-only transport (`transports: ["websocket"]`). Because state is shared in Redis and there is no HTTP long-polling handshake across pods, sticky sessions (ingress cookie affinity / `sessionAffinity: ClientIP`) are not needed and are not configured.

### Routine updates

| Change | What to do |
|---|---|
| **New app version** | CI builds images tagged with the commit SHA on every push. Update `backend.tag` / `frontend.tag` in `helm/chat-app/values-ec2.yaml`, commit + push → ArgoCD rolls out automatically. |
| **Helm values change** (resources, replicas, ingress) | Edit `helm/chat-app/values-ec2.yaml`, commit + push → ArgoCD auto-sync (self-heal keeps the cluster in sync with Git). |
| **Monitoring stack** (dashboards, datasources, retention) | Edit the relevant `deploy/argocd/*.yaml` or `deploy/monitoring/dashboards/` manifests, commit + push. For chart apps with inline values (`loki`, `alloy`, `monitoring-stack`), also `kubectl apply -f deploy/argocd/<app>.yaml` to update the Application spec immediately. |
| **Emergency manual change** | Possible but will be reverted by ArgoCD self-heal unless the matching Git change is committed. |

### EC2 Restart & IP-Change Recovery

The EC2 public IP is **not stable** — it changes when the instance is stopped and started again.
All public hostnames are `<subdomain>.<PUBLIC_IP>.nip.io` wildcards, so after a restart the
ingress hostnames must be updated to the new IP. Recovery flow:

```
EC2 restarted  →  new public IP detected (curl -s https://checkip.amazonaws.com)
      →  scripts/update-ec2-endpoints.sh updates the 3 hostname sources
      →  ingress resources re-applied / ArgoCD syncs
      →  ChatApp / Grafana / ArgoCD verified
```

```bash
bash scripts/update-ec2-endpoints.sh          # update files + apply live, print URLs
bash scripts/update-ec2-endpoints.sh --push   # also commit + push so ArgoCD converges (chat-app ingress is GitOps-managed)
```

What the script covers vs. what needs GitHub:

- **Local only (no push needed):** Grafana and ArgoCD ingress hostnames (their manifests are not ArgoCD-managed), and the immediate live patch of the ChatApp ingress.
- **Requires commit + push:** `helm/chat-app/values-ec2.yaml` (ChatApp ingress host) — ArgoCD's self-heal pulls this from GitHub, so without a push it will revert the live change to the old hostname.
- `deploy/kind/kind-config.yaml` (port maps) survives a restart because the Kind **cluster must be recreated** after an EC2 restart (Kind clusters are not persistent). If that happens, re-run the one-time setup from [Step 2](#step-2-core-infrastructure-ingress--secrets) onward, then the script above. MongoDB data survives via the host-bound PVC only if the cluster is recreated with the same `local-path-provisioner` storage layout — otherwise re-seal secrets and accept data loss (this is a demo environment; for durability use a real cluster or an Elastic IP + stable storage).

> **Elastic IP alternative:** associating an AWS Elastic IP removes the whole problem (IP stays across stop/start). AWS charges ~$0.005/hour for *any* in-use public IPv4 address (your auto-assigned IP already accrues this); an Elastic IP attached to a running instance costs the same, so it is roughly cost-neutral — but it is a manual AWS change and is intentionally not part of the automation.

---

## Load Testing & Autoscaling Validation

HPA behavior was validated using **[k6](https://k6.io/)** load testing against the backend health endpoint.

> **Optional / local only.** This validation was done on a local Kind cluster with HPA enabled.
> The EC2 deployment runs with autoscaling disabled (single 2 vCPU node — see `values-ec2.yaml`),
> so the commands below apply only if you re-enable HPA.

### Prerequisites

```bash
# Install k6 (Linux/WSL)
sudo gpg -k
sudo gpg --no-default-keyring --keyring /usr/share/keyrings/k6-archive-keyring.gpg \
  --keyserver hkp://keyserver.ubuntu.com:80 --recv-keys C5AD17C747EF1D5A369A0D0D692B4735643FAE3
echo "deb [signed-by=/usr/share/keyrings/k6-archive-keyring.gpg] https://dl.k6.io/deb stable main" | \
  sudo tee /etc/apt/sources.list.d/k6.list
sudo apt-get update && sudo apt-get install k6

# Ensure metrics-server is running (see Step 3b above)
kubectl top pods -n chat-app
```

### Example test configuration

The repo includes `load.js` at the project root:

```javascript
import http from "k6/http";

export const options = {
  vus: 10,        // 10 virtual users
  duration: "30s",
};

export default function () {
  http.get("http://localhost:5001/health");
}
```

### Run the test

In one terminal, port-forward the backend service:

```bash
kubectl port-forward -n chat-app svc/backend 5001:5001
```

In another terminal, watch HPA and pods scaling in real time:

```bash
kubectl get hpa -n chat-app -w
kubectl get pods -n chat-app -w
kubectl top pods -n chat-app
```

Run k6:

```bash
k6 run load.js
```

### Observed HPA behavior

| Observation | Result |
|-------------|--------|
| Initial backend replicas | 2 (HPA `minReplicas: 2`) |
| CPU threshold | 70% average utilization |
| Under load | Backend CPU rose above threshold |
| Autoscaling action | HPA scaled backend from **2 → 3 replicas** |
| After load stopped | Replicas scaled back down after stabilization window |

```bash
# Verify HPA status
kubectl get hpa -n chat-app

# Example output:
# NAME             REFERENCE           TARGETS         MINPODS   MAXPODS   REPLICAS
# backend-hpa      Deployment/backend  85%/70%         2         5         3
# frontend-hpa     Deployment/frontend 45%/70%         2         5         2
```

---

## 🌐 Accessing the Services (ChatApp / Grafana / ArgoCD)

All services are exposed through the NGINX ingress controller using **nip.io** wildcards — a free
service that resolves `<anything>.<PUBLIC_IP>.nip.io` to `<PUBLIC_IP>`. Because the hostnames are
derived from the EC2 public IP, no hosts-file edits, DNS setup or TLS certificates are required.
Kind maps host ports 80/443 into the ingress controller, so the hostnames work from anywhere
that can reach the EC2 instance.

Get the current IP with `curl -s https://checkip.amazonaws.com`, then:

| Service | URL (HTTP) | Namespace / resource |
|---|---|---|
| **ChatApp** | `http://chat.<PUBLIC_IP>.nip.io` | `chat-app/chat-app` ingress (Helm-managed) |
| **Grafana** | `http://grafana.<PUBLIC_IP>.nip.io` | `monitoring/grafana-ingress` |
| **ArgoCD** | `http://<PUBLIC_IP>.nip.io` | `argocd/argocd-ingress` |

Credentials:

- **ChatApp** — register a user in the UI (JWT auth).
- **Grafana** — credentials from sealed secret `grafana-admin-credentials`:
  ```bash
  kubectl -n monitoring get secret grafana-admin-credentials \
    -o jsonpath='{.data.admin-user}'     | base64 -d; echo
  kubectl -n monitoring get secret grafana-admin-credentials \
    -o jsonpath='{.data.admin-password}' | base64 -d; echo
  ```
- **ArgoCD** — `admin` + `kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d` (delete the initial secret after first login).

If the URLs stop resolving after an EC2 stop/start, the public IP changed — run
[EC2 Restart & IP-Change Recovery](#ec2-restart--ip-change-recovery).

**Optional troubleshooting access** (when ingress is broken): port-forwarding is still available as
a fallback, e.g. `kubectl port-forward -n monitoring svc/monitoring-stack-grafana 3000:80`.
It is not the primary access method on EC2.

---

## 📊 Monitoring & Observability

Full stack: **Prometheus** (metrics), **Loki** (logs), **Grafana Alloy** (log collection), **Grafana** (UI). The backend exposes **`/metrics`** via [prom-client](https://github.com/siimon/prom-client).

| Component | ArgoCD manifest | Role |
|-----------|-----------------|------|
| Prometheus + Grafana | `deploy/argocd/monitoring.yaml` | Metrics, dashboards, alerts |
| Loki | `deploy/argocd/loki.yaml` | Centralized log storage (single binary, 7-day retention) |
| Grafana Alloy | `deploy/argocd/alloy.yaml` | Log collection DaemonSet — ships pod logs to Loki |
| App metrics | `helm/chat-app` + `ServiceMonitor` | Scrapes `backend:5001/metrics` |

### Deploy observability (ArgoCD)

```bash
kubectl apply -f deploy/argocd/monitoring.yaml
kubectl apply -f deploy/argocd/loki.yaml
kubectl apply -f deploy/argocd/alloy.yaml
```

Wait until `monitoring-stack`, `loki` and `alloy` are **Synced** / **Healthy**, then:

```bash
kubectl get pods -n monitoring
kubectl get servicemonitor -n chat-app
```

### Application metrics (`/metrics`)

Custom metrics implemented in `backend/src/lib/metrics.js` and exposed at `GET /metrics`:

| Metric | Type | Labels | Description |
|--------|------|--------|-------------|
| `chatapp_http_requests_total` | Counter | `method`, `route`, `status_code` | Total HTTP requests handled by the API |
| `chatapp_http_request_duration_seconds` | Histogram | `method`, `route`, `status_code` | Request latency distribution (buckets: 5 ms – 5 s) |
| `chatapp_socket_connections_active` | Gauge | — | Current number of active Socket.io connections |
| `chatapp_active_users` | Gauge | — | Users with an active socket session (online presence map) |

Additional default Node.js metrics are exported with the `chatapp_` prefix via `prom-client`'s `collectDefaultMetrics`.

**Local check:**

```bash
kubectl port-forward -n chat-app svc/backend 5001:5001
curl -s http://localhost:5001/metrics | grep chatapp_
```

**Grafana → Explore → Prometheus** example queries:

```promql
# Request rate by route
sum(rate(chatapp_http_requests_total[5m])) by (route)

# 95th percentile latency
histogram_quantile(0.95, sum(rate(chatapp_http_request_duration_seconds_bucket[5m])) by (le))

# Real-time online users and socket connections
chatapp_active_users
chatapp_socket_connections_active

# Error rate
sum(rate(chatapp_http_requests_total{status_code=~"5.."}[5m]))
```

### Centralized logs (Loki + Grafana Alloy)

Grafana Alloy runs as a DaemonSet on every node, discovers pods through the Kubernetes API, tails
their log files under `/var/log/pods`, and ships every line to Loki with Kubernetes metadata labels
(`namespace`, `pod`, `container`, `app`, `node`, `stream`). No application code changes are
required — `console.log` and stderr output are collected, including from pods that are not Ready.
Read positions are persisted on the node (`/var/lib/alloy`), so container restarts never re-ingest
or duplicate logs.

**Grafana → Explore → Loki** (datasource pre-configured in `monitoring.yaml`). All queries below
are validated against live data:

```logql
# All backend logs
{namespace="chat-app", app="backend"}

# Backend errors — the app logs plain text, so stream is the reliable signal
{namespace="chat-app", app="backend", stream="stderr"}

# All chat-app logs, and log volume per app
{namespace="chat-app"}
sum by (app) (count_over_time({namespace="chat-app"}[5m]))

# Frontend logs (nginx access logs)
{namespace="chat-app", app="frontend"}

# MongoDB logs (JSON lines — parse fields with | json)
{namespace="chat-app", app="mongodb"} | json

# Redis logs (Redis only logs at startup — widen the time range if empty)
{namespace="chat-app", app="redis"}

# Ingress-nginx access logs
{namespace="ingress-nginx", container="controller"}

# Socket.io connection events
{namespace="chat-app", app="backend"} |= "connected"

# By pod pattern — survives pod restarts (pod names change, app/container labels don't)
{pod=~"backend-.*"}
```

Enable **Live** mode in Explore to tail logs in real time while testing.

### Access Grafana

**Via ingress (EC2):** http://grafana.<PUBLIC_IP>.nip.io

**Or port-forward locally:**

```bash
kubectl port-forward -n monitoring svc/monitoring-stack-grafana 3000:80
```

- **URL**: http://localhost:3000
- **Credentials**: from sealed secret `grafana-admin-credentials` (re-seal, don't commit plaintext):
  ```bash
  kubectl -n monitoring get secret grafana-admin-credentials \
    -o jsonpath='{.data.admin-user}'     | base64 -d; echo
  kubectl -n monitoring get secret grafana-admin-credentials \
    -o jsonpath='{.data.admin-password}' | base64 -d; echo
  ```

Import dashboard **315** (Kubernetes cluster) or build panels from the PromQL / LogQL queries above.

### Access Prometheus

```bash
kubectl port-forward -n monitoring svc/monitoring-stack-kube-prom-prometheus 9090:9090
```

- **URL**: http://localhost:9090

Search for `chatapp_` in the Prometheus query UI to verify custom metrics are being scraped.

> If service names differ: `kubectl get svc -n monitoring`

---

## Validation Checklist

- [ ] **Cluster Health**: `kubectl get nodes` (Ready)
- [ ] **ArgoCD Apps**: `chat-app`, `monitoring-stack`, `loki`, `alloy` — Synced & Healthy
- [ ] **Namespace**: `kubectl get pods -n chat-app` (All Running)
- [ ] **Ingress**: `kubectl get ingress -A` (hosts are `<name>.<PUBLIC_IP>.nip.io`)
- [ ] **Browser access** at `http://chat.<PUBLIC_IP>.nip.io`
- [ ] **HPA**: `kubectl get hpa -n chat-app` (targets visible, minReplicas: 2)
- [ ] **Monitoring**: `kubectl get pods -n monitoring` (All Running)
- [ ] **Grafana**: Accessible at `http://grafana.<PUBLIC_IP>.nip.io` (Loki + Prometheus datasources)
- [ ] **Backend metrics**: `curl localhost:5001/metrics` shows `chatapp_*` metrics; Prometheus targets show `backend` ServiceMonitor UP
- [ ] **Loki logs**: Grafana Explore → `{namespace="chat-app"}` returns backend/frontend lines
- [ ] **Log collection**: `kubectl get pods -n monitoring -l app.kubernetes.io/name=alloy` Running; new pods' logs appear in Loki automatically
- [ ] **Load test**: k6 run causes backend HPA to scale above `minReplicas` under CPU load

---

## Troubleshooting

Runbook items for the live EC2 + Kind deployment. "Issues Faced and Fixes" at the bottom of this
section documents problems hit during development and how they were solved.

### EC2 public IP changed (hostnames stopped working)

```bash
NEW_IP=$(curl -s https://checkip.amazonaws.com) && echo "new IP: $NEW_IP"
bash scripts/update-ec2-endpoints.sh            # updates files + applies ingresses, prints URLs
# ChatApp's ingress is GitOps-managed — to stop ArgoCD reverting it, commit + push:
bash scripts/update-ec2-endpoints.sh --push
```

### Pods not starting / CrashLoopBackOff / ImagePullBackOff

```bash
kubectl get pods -A | grep -v Running           # find offenders
kubectl describe pod <pod> -n <ns>              # see events (scheduling, probes, image)
kubectl logs <pod> -n <ns> --previous           # logs of the crashed container
kubectl get events -A --sort-by=.lastTimestamp | tail -20
```

- `ImagePullBackOff` → image tag doesn't exist in Docker Hub (CI not run / typo in `values-ec2.yaml`). Check `https://hub.docker.com/u/rahul6364` or run the CI publish job.
- `CrashLoopBackOff` → usually missing/invalid secrets (see re-sealing section) or app errors in `--previous` logs.
- `Insufficient cpu` in events → node is at its CPU request budget (2 vCPU); scale down non-essential workloads or lower requests.

### ArgoCD OutOfSync / unhealthy

```bash
kubectl -n argocd get applications              # expected: all Synced + Healthy
argocd app diff chat-app                        # or: kubectl -n argocd describe app chat-app
```

- OutOfSync right after a manual `kubectl` change → expected (self-heal will revert it; make the change in Git instead).
- Stale sync after editing an Application manifest → `kubectl -n argocd annotate application <app> argocd.argoproj.io/refresh=hard --overwrite`.
- Progressing forever → check pod status in the target namespace (usually a stuck rollout behind the scenes).

### Ingress 502 / 503

```bash
kubectl get ingress -A                          # confirm hosts + endpoints
kubectl -n chat-app get endpoints backend frontend   # must have pod IPs; empty = selector/label problem
kubectl -n chat-app logs deploy/backend --tail=20
```

502 usually means the backend pods are restarting (probe failures / secrets) or the service
selector doesn't match the pod labels.

### Grafana datasource failures

```bash
kubectl -n monitoring get pods                  # grafana, prometheus, loki all Running?
curl -s http://loki.monitoring.svc.cluster.local:3100/ready   # from the grafana pod:
kubectl -n monitoring exec deploy/monitoring-stack-grafana -c grafana -- curl -s http://loki.monitoring.svc.cluster.local:3100/ready
```

Datasources are provisioned from `deploy/argocd/monitoring.yaml` (`additionalDataSources`).
Health-check endpoints: Grafana → **Connections → Data sources → (Prometheus/Loki) → Save & test**.

### Loki ingestion failures / no logs in Explore

```bash
kubectl -n monitoring logs loki-0 --tail=50 | grep -iE 'level=(error|warn)'
kubectl -n monitoring logs -l app.kubernetes.io/name=alloy -c alloy --tail=50 | grep -iE 'level=(error|warn)'
```

- Alloy `timestamp too old` 400s right after startup → expected one-time bootstrap noise when
  positions are reset (Loki rejects samples older than the 168h retention window); they stop as
  soon as the tailer reaches the present.
- No logs at all → check Alloy discovery: `kubectl -n monitoring logs -l app.kubernetes.io/name=alloy -c alloy | grep -c 'start tailing file'`.

### Alloy failures

```bash
kubectl -n monitoring get pods -l app.kubernetes.io/name=alloy
kubectl -n monitoring logs -l app.kubernetes.io/name=alloy -c alloy --tail=50
# Config errors usually show as "could not perform the initial load successfully" — check
# deploy/argocd/alloy.yaml (only generally-available Alloy components are enabled by the chart).
```

### Persistent volume issues

```bash
kubectl get pvc -A                              # mongo-data-mongodb-0 (chat-app), storage-loki-0 (monitoring)
kubectl -n chat-app describe pvc mongo-data-mongodb-0
```

Kind uses the bundled `local-path-provisioner` (StorageClass `standard`). A `Lost`/`Failed` PVC on
Kind usually means the backing path disappeared after an EC2 restart with cluster recreation.
**Never delete PVCs** — MongoDB data lives in `mongo-data-mongodb-0`.

### Issues Faced and Fixes

#### 1) Ingress hostname mismatch

* **Fix:** hosts are nip.io-based — `ingress.host` in `helm/chat-app/values-ec2.yaml` must be `chat.<PUBLIC_IP>.nip.io`. After an EC2 IP change run `scripts/update-ec2-endpoints.sh` (see [recovery](#ec2-restart--ip-change-recovery)).

#### 2) Auth 401 on protected APIs after login

* **Fix:** set `backend.env.nodeEnv: development` in `helm/chat-app/values.yaml` for local Kind HTTP testing (cookies `secure: false`).

#### 3) Empty JWT secret causing 500 errors

* **Fix:** regenerate and apply the secret with a non-empty random value.

#### 4) MongoDB pods not becoming ready after migration

* **Fix:** delete old Deployment and ClusterIP service before applying StatefulSet and headless service.

#### 5) Socket.io 400 / WebSocket closed with multiple backend replicas

* **Problem:** Socket.io session state was isolated per pod during multi-replica scaling.
* **Fix:** configured `@socket.io/redis-adapter` backed by Redis and `websocket`-only transport so replicas share state without needing sticky sessions.

#### 6) Prometheus showed no custom application metrics

* **Problem:** Grafana/Prometheus had no `chatapp_*` series despite `/metrics` working via port-forward.
* **Root cause:** the backend Service lacked metadata labels required by the ServiceMonitor selector (`app: backend`).
* **Fix:** added `metadata.labels.app: backend` to `helm/chat-app/templates/backend-service.yaml` so Prometheus ServiceMonitor discovery could find and scrape the metrics endpoint. Also named the Service port `http` to match the ServiceMonitor `endpoints.port` field.

#### 7) Loki datasource health-check warning in Grafana

* **Problem (historical):** Grafana showed a warning on the Loki datasource health check when Loki came from the old `loki-stack` chart.
* **Resolution:** fixed by the `loki` Helm chart 7.x single-binary deployment — the datasource health endpoint now returns `"Data source successfully connected"`. Query logs via **Grafana → Explore → Loki**, e.g. `{namespace="chat-app"}`.

---

## CI/CD Status

This repository has a production-grade GitHub Actions pipeline in `.github/workflows/cicd.yml`.

### Pipeline stages

| Stage | Tool | Purpose |
|-------|------|---------|
| Secret scan | Gitleaks | Prevent credential leaks in Git |
| Lint | ESLint | Frontend code quality |
| Static analysis | CodeQL | Security vulnerability detection |
| Build | Docker Buildx | Multi-stage frontend + backend images |
| Container scan | Trivy | CRITICAL/HIGH CVE detection (SARIF → GitHub Security tab) |
| Push | Docker Hub | SHA tag + `latest` |
| GitOps update | Python script | Bumps `helm/chat-app/values-ec2.yaml` image tags on `restore-kind-gitops` (and `values-eks.yaml` on `main` after the ECR push) |
| Deploy | ArgoCD | Auto-sync rolls out new pods |

---

## Project Achievements

* Migrated raw Kubernetes manifests to a structured **Helm chart** with parameterized values.
* Implemented a **GitOps deployment model** using ArgoCD with automated sync and self-heal.
* Implemented **centralized logging** using Loki and Grafana Alloy — logs from all pods searchable in Grafana, validated end-to-end including automatic discovery of restarted pods.
* Implemented **application observability** using Prometheus and Grafana with custom `prom-client` metrics.
* Implemented **autoscaling (HPA)** and validated it through **k6 load testing** (backend scaled 2 → 3 replicas under load).
* Secured secrets using **Bitnami Sealed Secrets** — credentials safe to commit in a public repository.
* Hardened workloads using **Pod Disruption Budgets**, **Network Policies**, and **resource requests/limits**.
* Migrated MongoDB to a **StatefulSet** architecture with persistent storage and stable DNS.
* Built a full **CI/CD pipeline** with Trivy scanning, Docker Hub publishing, and automated Helm tag updates.
* Resolved production issues including Socket.io multi-replica state sharing (Redis adapter) and Prometheus ServiceMonitor discovery.
