# Demo runbook — canary promotion and aborted canary on EKS

Prerequisites (one-time, from `infra/terraform/README.md`):

1. Terraform stacks applied in order: `bootstrap` → `persistent` → `cluster` → `platform`.
2. `./scripts/seed-aws-secrets.sh` run (secrets chatapp/backend, chatapp/mongodb, chatapp/grafana exist).
3. GitHub repo variables `AWS_ROLE_ARN` and `AWS_REGION` set; ArgoCD synced all four waves (the `chat-app` Application is Synced/Healthy and the backend runs as a Rollout).

## Scenario A — successful canary

1. **Trigger a rollout** by changing backend source code (a visible UI/API change works best):
   ```bash
   # edit something visible in backend (e.g. the /health payload string)
   git commit -am "feat: demo canary change" && git push origin eks
   ```

2. **Watch CI** build/push/sign the new image and bump `helm/chat-app/values-eks.yaml`
   (`chore(eks): update image tags [skip ci]`).

3. **Watch ArgoCD** sync the chat-app Application, then watch the canary steps:
   ```bash
   kubectl -n argo-rollouts port-forward deploy/argo-rollouts-dashboard 3100:3100
   # open http://localhost:3100 → rollout backend
   # or CLI:
   kubectl argo rollouts get rollout backend -n chat-app --watch
   ```

4. **Watch traffic shift** — during each step the ALB actions annotation changes:
   ```bash
   kubectl -n chat-app get ingress chat-app -o jsonpath='{.metadata.annotations}' | tr ',' '\n' | grep actions
   kubectl -n chat-app get pods -l app=backend -L pod-template-hash
   ```
   Expected: 10% → 60s → analysis passes (3 measurements) → 30% → 60s → 60% → 60s → fully promoted; `stable RS = new RS`.

5. **Verify in Prometheus** (Grafana → Explore, datasource Prometheus):
   - `sum by (pod) (rate(chatapp_http_requests_total{namespace="chat-app",pod=~"backend-.*"}[5m]))` — traffic split during the canary, single pod after promotion.
   - `rollout_phase{namespace="chat-app",name="backend"}` — phase returns to `Completed` after promotion.

## Scenario B — aborted canary (no app code change needed)

The failure mode is induced purely by the delivery pipeline: promote an image tag
that does **not** exist in ECR. The Rollout's `progressDeadlineSeconds: 600`
expires, ArgoCD reports the app Degraded, and the Rollout aborts back to stable.

1. **Force a bad image tag** in `helm/chat-app/values-eks.yaml`:
   ```bash
   sed -i 's/\(    tag: \).*/\1 does-not-exist/' helm/chat-app/values-eks.yaml
   git commit -am "chore(demo): promote a nonexistent image tag" && git push origin eks
   ```
   (Note: if CI is active, its tag-bump job may overwrite this — for the demo,
   apply this drift via the ArgoCD UI "Edit" instead, or temporarily set the
   chat-app Application to manual sync: `kubectl -n argocd patch app chat-app -p '{"spec":{"syncPolicy":{"automated":null}}}' --type=merge`.)

2. **Watch the stall**: the new canary ReplicaSet cannot pull the image
   (`kubectl -n chat-app get pods -l app=backend -L pod-template-hash` shows
   `ErrImagePull`/`ImagePullBackOff` on the canary hash).

3. **Watch the deadline**: after 600s (`progressDeadlineSeconds: 600`) the
   Rollout is Degraded; because ALB traffic routing keeps the previous
   ReplicaSet serving, user traffic is unaffected.
   ```bash
   kubectl -n chat-app get rollout backend
   # DESIRED / CURRENT / UPDATED / AVAILABLE and status show Degraded
   ```

4. **Abort explicitly** (or let the deadline do it) and confirm the snap-back:
   ```bash
   kubectl argo rollouts abort backend -n chat-app
   kubectl -n chat-app get pods -l app=backend   # only stable-hash pods remain
   ```
   `abortScaleDownDelaySeconds: 30` keeps the failed canary pods for 30s of debugging, then removes them.

5. **Recover** by reverting the values change (`git revert` and push) or re-syncing ArgoCD with the correct tag.
6. **Alerts fired** during the demo (Grafana → Alerting → "Alert rules"):
   - `RolloutDegraded` (`rollout_phase{phase="Timeout"} == 1` for 5m)
   - `BackendSLOErrorBudgetBurnFast` only if the failing pods actually served
     5xx traffic; in the ErrImagePull scenario there is no traffic, so analysis
     and burn-rate alerts stay green — that is the "no app code change" tradeoff.
   > Note: analysis-based failure injection (e.g. a demo flag in the backend
   > returning 5xx on canary pods) will be added later; this demo uses the
   > progress-deadline path instead.

## Cleanup

```bash
kubectl -n chat-app get rollout backend           # confirm Healthy/Completed
kubectl -n argocd get applications                # all Synced
```
