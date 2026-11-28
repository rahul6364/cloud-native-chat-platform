output "argocd_port_forward_command" {
  description = "Port-forward command to reach the Argo CD UI (server is ClusterIP-only)."
  value       = "kubectl -n argocd port-forward svc/argocd-server 8080:443"
}

output "argocd_admin_password_command" {
  description = "Command that prints the initial Argo CD admin password (run it yourself; we do not print secrets)."
  value       = "kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath=\"{.data.password}\" | base64 -d"
}
