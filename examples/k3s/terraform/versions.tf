# Copyright (c) 2026 GitOps Manager, S.L.
# SPDX-License-Identifier: Apache-2.0
# Terraform, and the same provider versions as the real stage
# (eksmanager-bootstrap terraform/create-cluster/4-platform), less aws and
# tls: nothing here talks to AWS. State is local, a terraform.tfstate file in
# this folder; it holds the Argo CD admin password, so keep it off git.
terraform {
  required_version = ">= 1.11.0"

  required_providers {
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = "~> 2.36"
    }
    helm = {
      source  = "hashicorp/helm"
      version = "~> 3.0"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
  }
}
