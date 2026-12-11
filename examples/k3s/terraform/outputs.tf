# Copyright (c) 2026 GitOps Manager, S.L.
# SPDX-License-Identifier: Apache-2.0
output "argocd_url" {
  description = "The Argo CD web address. It answers only after Traefik is installed and Argo CD has synced itself: the web UI routes are not part of this install."
  value       = "https://${var.cluster_name}-argocd-argocd-web-ui.${var.dns_zone}"
}

output "argocd_admin_secret" {
  description = "Name of the Secret, in the local secret store's namespace, that holds the cluster's Argo CD admin password."
  value       = kubernetes_secret_v1.argocd_admin.metadata[0].name
}

output "argocd_admin_password_command" {
  description = "Prints the Argo CD admin password (user admin). Decoded twice: once because Kubernetes shows every Secret value as base64, and once because the stored value is itself the base64 text of the password, as the agent wrote it."
  value       = "kubectl --kubeconfig \"${local.kubeconfig}\" -n ${var.local_secrets_namespace} get secret ${kubernetes_secret_v1.argocd_admin.metadata[0].name} -o jsonpath='{.data.data\\.password}' | base64 -d | base64 -d"
}
