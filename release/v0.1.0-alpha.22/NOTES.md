<!-- Copyright (c) 2026 GitOps Manager, S.L. SPDX-License-Identifier: Apache-2.0 -->
## What changed since v0.1.0-alpha.21

**AWS**

- **External Secrets can read the secrets in the cluster's own account.**
  Until now the secret store always assumed a second role,
  `secrets_role_arn`, in a shared services account. That is right when the
  secrets are in another account than the cluster, and it stays the way
  for that case. When the cluster and its secrets are in one account,
  `secrets_role_arn` can now be left out of the stack file: the store
  assumes nothing, and External Secrets' own role reads `/EKSManager/*`
  and `/EKSManagerZones/*` itself. This needs `platform_identities: true`,
  because that is what gives the role the read.
- **A stack file with no `secrets_role_arn` and no `platform_identities`
  is refused when the settings are resolved.** It used to be refused later,
  by the chart; with the setting now optional it would have installed a
  store that can read nothing. The message says which of the two to set.
- **The IRSA option is removed.** Every component gets its AWS role
  through EKS Pod Identity, which was already the default and the only
  way the clusters are built. Five settings are gone with it:
  `aws_identity`, `eso_role_arn`, `lbc_role_arn`, `external_dns_role_arn`
  and `cluster_autoscaler_role_arn`, together with the
  `global.gom.aws.identity` value and the role values of External Secrets,
  the AWS Load Balancer Controller, external-dns and cluster-autoscaler.

Nothing changed for Azure, Google Cloud or k3s.

## Upgrading from v0.1.0-alpha.21

- **AWS: remove the five settings above from each cluster's stack file**
  (`stacks/<cluster>.json`), if it has any of them. A file that still has
  one is refused with "is not a core-stack.yml input", also when the value
  was the default, `"aws_identity": "podIdentity"`.
- **AWS: a values file or patch of your own** that sets
  `global.gom.aws.identity` or one of the role values can drop it. Leaving
  it does no harm: the value is no longer read.
- A stack file that has `secrets_role_arn` works as before, and what it
  renders is unchanged.

## Not yet proven

- Nothing here has run on an AWS cluster. The store with and without the
  role, and the two forms of External Secrets' policy, were rendered and
  compared; the refusal was tested with stack files.
- Both points alpha.21 listed for Google Cloud are still open: that Google
  Cloud accepts the provisioning-model label and the repeated updates
  stop, and the field check against node pool files that exist today.
