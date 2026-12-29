<!-- Copyright (c) 2026 GitOps Manager, S.L. SPDX-License-Identifier: Apache-2.0 -->
## What changed since v0.1.0-alpha.12

**Every cloud**

- The install now looks for the zone's certificate before it installs
  anything, and stops there when it is not in the secret store
  (`<zone_prefix>-dns-zone-certs`). The message says the two ways on: run
  the bootstrap's Let's Encrypt job for the environment, or store a
  certificate of your own. Before, an install without one ran for ten
  minutes and then failed at Argo CD. When the install's identity may not
  look at that entry, it warns and goes on.

**k3s on your own computer**

- With `install_arc` on, the runner set's first job could not reach the CD
  repo on a local cluster and the install failed there. It now reads the
  GitHub App from the cluster's own secret store, as every other component
  does.
- When the runners' GitHub App is not stored, the check's message now also
  names the k3s way on: `setup.sh --replace-app`.

## Upgrading from v0.1.0-alpha.12

Nothing is needed.

## Thanks

To @lokesh190460-a11y, whose run of alpha.10 on GKE found the missing
certificate the hard way.
