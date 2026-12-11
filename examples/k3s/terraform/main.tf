# Copyright (c) 2026 GitOps Manager, S.L.
# SPDX-License-Identifier: Apache-2.0
# -----------------------------------------------------------------------------
# What a local k3s test cluster needs before Argo CD takes over: stage 4 of
# the real create (eksmanager-bootstrap terraform/create-cluster/4-platform),
# with the cluster's own namespace gom-local-secrets in place of Secrets
# Manager.
#
#   StorageClasses and namespaces   as the real create leaves them
#   the Argo CD admin password       per cluster, in the local secret store
#   Argo CD itself                   from core-stack's argo-cd component
#
# No LBC webhook certificate: there is no AWS Load Balancer Controller here.
#
# After this, core-stack.yml installs everything else through Argo CD,
# starting with the External Secrets Operator; once it runs, the argo-cd
# component's ExternalSecrets take over the secrets written directly here.
# -----------------------------------------------------------------------------

locals {
  # The store keys, as the real create names them, without the /EKSManager/
  # prefix: here a key is the name of a Secret in the store's namespace.
  admin_secret_name   = "${var.cluster_name}-argocd-admin-secret"
  cd_repo_secret_name = "global-cd-repo-secret"

  # argocd is always created here: Argo CD is installed into it below.
  namespaces = setunion(toset(var.namespaces), toset(["argocd"]))
}

# ----------------------------------------------------------- StorageClasses
# Both on k3s's own local-path provisioner (a folder on the node), neither
# the default class (k3s's local-path is left alone). It cannot grow a
# volume, and takes no parameters. StorageClass fields are immutable, so
# these stay the same as core-stack's eck-operator renders default-retain on
# a local cluster (global.gom.local).

resource "kubernetes_storage_class_v1" "this" {
  for_each = {
    "default-retain" = "Retain"
    "default"        = "Delete"
  }

  metadata {
    name = each.key
  }
  storage_provisioner    = "rancher.io/local-path"
  reclaim_policy         = each.value
  volume_binding_mode    = "WaitForFirstConsumer"
  allow_volume_expansion = false

  # Created here, then left alone. core-stack's eck-operator renders
  # default-retain too, so Argo CD adopts it and adds its own annotations and
  # labels. Without this, every later apply would strip them and Argo CD
  # would put them back.
  lifecycle {
    ignore_changes = [metadata[0].annotations, metadata[0].labels]
  }

  depends_on = [data.kubernetes_server_version.this]
}

# --------------------------------------------------------------- namespaces

resource "kubernetes_namespace_v1" "this" {
  for_each = local.namespaces

  metadata {
    name = each.value
  }

  # Removing a namespace from the list must never delete it (and everything
  # in it): the plan fails instead, and the namespace is removed
  # deliberately, by hand, if that is really meant.
  lifecycle {
    prevent_destroy = true
    ignore_changes  = [metadata[0].labels, metadata[0].annotations]
  }

  depends_on = [data.kubernetes_server_version.this]
}

# The local secret store's namespace. Not made here: the setup script
# (examples/k3s/create-app.py) creates it and puts global-cd-repo-secret in
# it before this runs, and nothing here may ever delete it.
data "kubernetes_namespace_v1" "local_secrets" {
  metadata {
    name = var.local_secrets_namespace
  }

  lifecycle {
    postcondition {
      condition     = try(length(self.metadata[0].uid), 0) > 0
      error_message = "The namespace \"${var.local_secrets_namespace}\" does not exist on this cluster. It is the local secret store; run examples/k3s/create-app.py first, which creates it and global-cd-repo-secret in it."
    }
  }

  depends_on = [data.kubernetes_server_version.this]
}

# ------------------------------------------------- Argo CD admin password

resource "random_password" "argocd_admin" {
  length  = 32
  special = false
}

# The agent's format, so everything that reads it (the argo-cd component's
# ExternalSecret) is unchanged: {"data":{"password":"<base64>"}} becomes one
# key, literally named data.password, holding the same base64 text; the
# ExternalSecret's property: data.password and decodingStrategy: Base64 read
# it as they read the JSON. Creating a Secret that already exists fails
# rather than overwriting it.
resource "kubernetes_secret_v1" "argocd_admin" {
  metadata {
    name      = local.admin_secret_name
    namespace = data.kubernetes_namespace_v1.local_secrets.metadata[0].name
  }
  data = {
    "data.password" = base64encode(random_password.argocd_admin.result)
  }

  # Created, then forgotten: a new value may be set later, by hand.
  lifecycle {
    ignore_changes = all
  }
}

# ----------------------------------------------------- Argo CD's secrets
# Written directly, once: the External Secrets Operator is not installed
# yet, so the component's ExternalSecrets cannot. Once it is, they take
# these over (same names), and these resources leave them alone.

# The CD repo's credentials, from the key the GitHub App install writes
# (here examples/k3s/create-app.py): the keys data.githubAppID,
# data.githubAppInstallationID and data.githubAppPrivateKey, each holding
# the base64 text of the real value.
data "kubernetes_secret_v1" "cd_repo" {
  metadata {
    name      = local.cd_repo_secret_name
    namespace = data.kubernetes_namespace_v1.local_secrets.metadata[0].name
  }

  lifecycle {
    postcondition {
      condition = alltrue([
        for k in ["data.githubAppID", "data.githubAppInstallationID", "data.githubAppPrivateKey"] :
        contains(keys(coalesce(self.data, {})), k)
      ])
      error_message = "The Secret \"${local.cd_repo_secret_name}\" in the namespace \"${var.local_secrets_namespace}\" is missing, or lacks one of the keys data.githubAppID, data.githubAppInstallationID, data.githubAppPrivateKey. Run examples/k3s/create-app.py first."
    }
  }
}

locals {
  cd_repo = data.kubernetes_secret_v1.cd_repo.data
}

resource "kubernetes_secret_v1" "repo" {
  metadata {
    name      = "repo-secret"
    namespace = "argocd"
    labels = {
      "argocd.argoproj.io/secret-type" = "repository"
    }
  }
  # The GitHub App's fields. (No username and token here: a local test
  # cluster is set up with an App.)
  data = {
    type                    = "git"
    url                     = var.cd_repo_url
    githubAppID             = base64decode(local.cd_repo["data.githubAppID"])
    githubAppInstallationID = base64decode(local.cd_repo["data.githubAppInstallationID"])
    githubAppPrivateKey     = base64decode(local.cd_repo["data.githubAppPrivateKey"])
  }

  lifecycle {
    ignore_changes = all
  }

  depends_on = [kubernetes_namespace_v1.this]
}

# argocd-server will not start without argocd-secret. The admin password as
# Argo CD stores it (bcrypt); Argo CD adds server.secretkey itself, and the
# ExternalSecret later merges into the same Secret.
resource "kubernetes_secret_v1" "argocd" {
  metadata {
    name      = "argocd-secret"
    namespace = "argocd"
    labels = {
      "app.kubernetes.io/name"    = "argocd-secret"
      "app.kubernetes.io/part-of" = "argocd"
    }
  }
  data = {
    "admin.password"      = bcrypt(random_password.argocd_admin.result)
    "admin.passwordMtime" = timestamp()
  }

  # bcrypt and timestamp() change on every apply; written once.
  lifecycle {
    ignore_changes = all
  }

  depends_on = [kubernetes_namespace_v1.this]
}

# ------------------------------------------------------------------ Argo CD
# core-stack's argo-cd component, from the checkout core_stack_dir names:
# the same chart and values Argo CD will manage itself with, so its first
# sync of that render changes nothing. The ExternalSecret paths are off
# until the operator is installed (see the component's values.yaml);
# argocd-secret and repo-secret come from above.
#
# Installed once. After that Argo CD manages itself from the CD repo, and a
# re-run must not pull it back to these values.
#
# Without the web UI routes and the infra project: their kinds (Traefik's
# IngressRoute, Argo CD's AppProject) do not exist when this release is
# installed, and Helm refuses a render it cannot map. The project is applied
# just after (terraform_data.infra_project); the routes come with Argo CD's
# own first sync, once Traefik is installed.
locals {
  argo_cd_chart = "${var.core_stack_dir}/components/argo-cd"

  # The component's own values files, last wins, each only if it is there:
  # the charts treat this cluster as cloud aws, plus what is local. The same
  # list is in apply-infra-project.sh.
  argo_cd_values_files = [
    for f in ["values.yaml", "values-aws.yaml", "values-local.yaml"] :
    "${local.argo_cd_chart}/${f}" if fileexists("${local.argo_cd_chart}/${f}")
  ]

  argo_cd_set = [
    { name = "global.gom.cloud", value = "aws" },
    # A local test cluster: what render-component sets on a runner with
    # GOM_LOCAL_CLUSTER=true.
    { name = "global.gom.local", value = "true" },
    { name = "global.gom.cluster", value = var.cluster_name },
    { name = "global.gom.dnsZone", value = var.dns_zone },
    { name = "global.gom.zonePrefix", value = var.zone_prefix },
    { name = "global.gom.cdRepoUrl", value = var.cd_repo_url },
    { name = "argo-cd.global.domain", value = "${var.cluster_name}-argocd-argocd-web-ui.${var.dns_zone}" },
    { name = "repoSecret.enabled", value = "false" },
    { name = "adminPassword.enabled", value = "false" },
    { name = "zoneCert.enabled", value = "false" },
  ]
}

resource "helm_release" "argo_cd" {
  name              = "argo-cd"
  namespace         = "argocd"
  chart             = local.argo_cd_chart
  dependency_update = true
  wait              = true
  timeout           = 900

  values = [for f in local.argo_cd_values_files : file(f)]

  set = concat(local.argo_cd_set, [
    { name = "webUi.enabled", value = "false" },
    { name = "project.enabled", value = "false" },
  ])

  lifecycle {
    ignore_changes = all
  }

  depends_on = [
    kubernetes_namespace_v1.this,
    kubernetes_secret_v1.repo,
    kubernetes_secret_v1.argocd,
  ]
}

resource "terraform_data" "infra_project" {
  # Once, like the release above.
  input = var.cluster_name

  provisioner "local-exec" {
    command = "bash ${path.module}/apply-infra-project.sh"
    environment = {
      KUBECONFIG = local.kubeconfig
      CHART      = local.argo_cd_chart
      SET_ARGS   = join(" ", [for s in local.argo_cd_set : "${s.name}=${s.value}"])
    }
  }

  depends_on = [helm_release.argo_cd]
}
