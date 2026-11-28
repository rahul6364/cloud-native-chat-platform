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
| 1 | `monitoring-stack` | kube-prometheus-stack 94.2.0 | Prometheus retention 3d on 5Gi gp3; grafana ClusterIP with admin creds from the `grafana-admin-credentials` Secret (ExternalSecret → chatapp/grafana); Loki datasource; alertmanager enabled, no receivers yet; nodeExporter on. **Depends on wave 0 (rollouts CRD for the dashboards) and the `grafana-admin-credentials` Secret from wave 0** |
| 1 | `loki` | loki chart 7.7.0 | single binary, filesystem, 5Gi gp3, 72h retention |
| 1 | `alloy` | alloy chart 1.16.0 | same pipeline as the Kind `deploy/argocd/alloy.yaml` (per-container targets, CRI stage, no self-logs) |
| 2 | `prometheus-rules` | path `deploy/eks/monitoring/rules` | SLO burn-rate and rollout alerts (`PrometheusRule`, labelled `release: monitoring-stack`). **Depends on wave 1 (Prometheus Operator CRDs)** |
| 2 | `dashboards` | path `deploy/monitoring/dashboards` | grafana sidecar picks up dashboard ConfigMaps. **Depends on wave 1 (Grafana)** |
| 3 | `chat-app` | path `helm/chat-app`, values `values.yaml` + `values-eks.yaml` | Rollout/AnalysisTemplate/ExternalSecrets enabled. **Depends on wave 0 (Rollouts + ESO + metrics-server), wave 2 (rules), and the Secrets from wave 0** |

Waves gate deployment order (Argo CD syncs lower waves first). The app-of-apps
root Application itself is created by `terraform apply` of the `platform`
stack.
