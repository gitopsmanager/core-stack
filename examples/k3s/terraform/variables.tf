# Copyright (c) 2026 GitOps Manager, S.L.
# SPDX-License-Identifier: Apache-2.0
# The real stage takes two objects (cluster, runtime) written by
# scripts/create_cluster.py from the cluster file. There is no cluster file
# here, so the few values this stage reads are plain variables.

variable "kubeconfig" {
  description = "Path to the kubeconfig file of the k3s cluster. Its current context is used."
  type        = string
}

variable "cluster_name" {
  description = "The cluster's name, as the env map and the CD repo have it."
  type        = string
}

variable "cd_repo_url" {
  description = "The CD repo's URL exactly as Applications name it: https://github.com/<owner>/<name>.git"
  type        = string
}

variable "core_stack_dir" {
  description = "Path to a checkout of the core-stack repo. The default is this repo, when Terraform is run from this folder."
  type        = string
  default     = "../../.."
}

variable "namespaces" {
  description = "Namespaces created here (the cluster file's global_namespaces). argocd is always added. Removing one later is refused, never a delete."
  type        = list(string)
  default     = ["argocd", "monitoring"]
}

variable "local_secrets_namespace" {
  description = "The namespace that stands in for the cloud secret store: each store key is a Secret in it. Made by the setup script, not here."
  type        = string
  default     = "gom-local-secrets"
}

variable "dns_zone" {
  description = "The zone's subdomain (the cluster file's dns_zone): the Argo CD web UI is <cluster_name>-argocd-argocd-web-ui.<dns_zone>."
  type        = string
  default     = "k3s.localhost"
}

variable "zone_prefix" {
  description = "The zone's prefix (the cluster file's zone_prefix)."
  type        = string
  default     = "k3s"
}
