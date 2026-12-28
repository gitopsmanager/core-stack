<!-- Copyright (c) 2026 GitOps Manager, S.L. SPDX-License-Identifier: Apache-2.0 -->
## What changed since v0.1.0-alpha.9

**Google Cloud**

- GKE node pools are now patched by GKE. A pool is created with node
  auto-upgrade on and no version of its own, so it follows the cluster's
  release channel. Before, a pool stayed at the version it was created with.

**Headlamp, on every cloud**

- Headlamp signs people in through Entra ID. With `install_headlamp` on (the
  default), the install now looks for that sign-in before it installs
  anything, and stops there when it is missing or cannot be looked for. The
  message says the two ways on: run the identity bootstrap's
  `create-headlamp-app`, or set `install_headlamp` to `false` in the stack
  file. Before, the install ran to the end and then failed on Headlamp.
- The example stack files for AWS, Azure and Google Cloud now show
  `install_headlamp` and say what it needs.

## Upgrading from v0.1.0-alpha.9

This release is for new clusters. Nothing is needed to move from alpha.9.

## Thanks

To @lokesh190460-a11y, whose run of alpha.9 on GKE from nothing found the
Headlamp failure and led to the node pool change.
