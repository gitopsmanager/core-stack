<!-- Copyright (c) 2026 GitOps Manager, S.L. SPDX-License-Identifier: Apache-2.0 -->
## What changed since v0.1.0-alpha.16

**Google Cloud**

- The secrets the stack reads from Secret Manager have new names, with the
  product's name in front as `/EKSManager/` and `/EKSManagerZones/` are on
  AWS: `gkemanager-<name>`, and `gkemanagerzones-<zone_prefix>-dns-zone-certs`
  for a zone's certificate. With gkemanager-bootstrap `v0.1.0-alpha.17`,
  which writes them under those names, a cluster's External Secrets can
  read only those and its own zone's certificate, and no longer every
  secret in the shared services project.

  | Before | Now |
  |---|---|
  | `global-cd-repo-secret` | `gkemanager-global-cd-repo-secret` |
  | `global-arc-global-arc-runner-<org>` | `gkemanager-global-arc-global-arc-runner-<org>` |
  | `<cluster>-argocd-admin-secret` | `gkemanager-<cluster>-argocd-admin-secret` |
  | `global-headlamp-oidc` | `gkemanager-global-headlamp-oidc` |
  | `<zone_prefix>-dns-zone-certs` | `gkemanagerzones-<zone_prefix>-dns-zone-certs` |

  The three checks before the install look under the new names too.
- A secret of your own that an ExternalSecret reads from that project is
  now named `gkemanager-<name>`.

Nothing changed for AWS, Azure or k3s.

## Upgrading from v0.1.0-alpha.16

Google Cloud only: use it with gkemanager-bootstrap `v0.1.0-alpha.17`, whose
notes say how to move a project that was set up before. A setup from
nothing needs nothing more.

## Thanks

To @lokesh190460-a11y, who pointed out that External Secrets could read
more than it needs.
