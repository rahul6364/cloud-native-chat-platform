# App-of-apps child Applications

The **root** Application (installed by the `platform` Terraform stack via the
`argocd-apps` chart) watches this directory in
`rahul6364/cloud-native-chat-platform`, branch `eks`, and syncs every
Application manifest found here — the classic
[app-of-apps](https://argo-cd.readthedocs.io/en/stable/operator-manual/declarative-setup/#app-of-apps)
pattern.

To add a workload: commit an Application manifest in this directory. Argo CD
picks it up automatically; no Terraform change is required.

## Applications, sync waves and dependencies

| Wave | App | Source | Notes |
|---|---|---|---|
| 0 | `external-secrets` | external-secrets chart 2.15.0 | installCRDs true; SA `external-secrets` — its Pod Identity association is created by the `platform` Terraform stack |
| 0 | `metrics-server` | metrics-server chart 3.14.0 | no `--kubelet-insecure-tls` (EKS kubelet certs verify against the cluster CA); required by the backend HPA |
| 0 | `argo-rollouts` | argo-rollouts chart 2.43.12 | dashboard ClusterIP; controller metrics + ServiceMonitor labelled `release: monitoring-stack` |
| 1 | `secret-store` | path `deploy/eks/secret-store` | ClusterSecretStore `aws-secrets-manager` (Pod Identity, no static creds) and the `grafana-admin-credentials` ExternalSecret in namespace `monitoring` (remote key `chatapp/grafana`) — synced **before** monitoring-stack so Grafana can start |
| 2 | `monitoring-stack` | kube-prometheus-stack 94.2.0 | Prometheus retention 3d on 5Gi gp3; grafana ClusterIP with admin creds from the `grafana-admin-credentials` Secret created in wave 1; Loki datasource; alertmanager enabled, no receivers yet; nodeExporter on. **Depends on wave 1 (store + Secret) and wave 0 (metrics-server for the dashboards' kube-state-metrics data)** |
| 2 | `loki` | loki chart 7.7.0 | single binary, filesystem, 5Gi gp3, 72h retention |
| 2 | `alloy` | alloy chart 1.16.0 | same pipeline as the Kind `deploy/argocd/alloy.yaml` (per-container targets, CRI stage, no self-logs) |
| 3 | `prometheus-rules` | path `deploy/eks/monitoring/rules` | SLO burn-rate and rollout alerts (`PrometheusRule`, labelled `release: monitoring-stack`). **Depends on wave 2 (Prometheus Operator CRDs)** |
| 3 | `dashboards` | path `deploy/monitoring/dashboards` | grafana sidecar picks up dashboard ConfigMaps. **Depends on wave 2 (Grafana)** |
| 4 | `chat-app` | path `helm/chat-app`, values `values.yaml` + `values-eks.yaml` | Rollout/AnalysisTemplate enabled; backend-secrets and mongodb-credentials ExternalSecrets reference the `aws-secrets-manager` ClusterSecretStore from wave 1. **Depends on wave 0 (Rollouts + ESO + metrics-server), wave 1 (store exists) and wave 3 (rules)** |

Waves gate deployment order (Argo CD syncs lower waves first). The app-of-apps
root Application itself is created by `terraform apply` of the `platform`
stack.
