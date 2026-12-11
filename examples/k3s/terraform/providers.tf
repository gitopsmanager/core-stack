# Copyright (c) 2026 GitOps Manager, S.L.
# SPDX-License-Identifier: Apache-2.0
# One cluster, no cloud: the k3s cluster the kubeconfig file names (its
# current context). The same file is handed to apply-infra-project.sh.
locals {
  kubeconfig = pathexpand(var.kubeconfig)
}

provider "kubernetes" {
  config_path = local.kubeconfig
}

provider "helm" {
  kubernetes = {
    config_path = local.kubeconfig
  }
}

# The guard: this folder is for a local k3s test cluster and nothing else.
# A kubeconfig that points at any other cluster (a real EKS or AKS cluster
# whose file happened to be at hand) stops the plan here, before anything is
# planned against it. k3s reports itself in the server's version, e.g.
# v1.33.5+k3s1.
data "kubernetes_server_version" "this" {
  lifecycle {
    postcondition {
      condition     = strcontains(self.git_version, "+k3s")
      error_message = "The cluster in the kubeconfig is not k3s: its version is \"${self.git_version}\", which has no \"+k3s\" in it. This folder is only for a local k3s test cluster; nothing was changed."
    }
  }
}
