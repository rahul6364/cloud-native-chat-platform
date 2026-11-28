# App-of-apps child Applications

Every Application manifest in this directory is picked up by the **root**
Application that the `platform` Terraform stack installs (via the
`argocd-apps` chart). That root app watches this directory in the
`rahul6364/cloud-native-chat-platform` repository, branch `eks`, and
syncs whatever Applications it finds here — the classic
[app-of-apps](https://argo-cd.readthedocs.io/en/stable/operator-manual/declarative-setup/#app-of-apps)
pattern.

To add a workload:

1. Commit an Application manifest in this directory (e.g. `chat-app.yaml`)
   pointing at the Helm chart or manifests for that workload.
2. Argo CD picks it up automatically; no Terraform change is required.

Nothing lives here yet — the ChatApp child Application will be added as a
separate step once the platform is applied.
