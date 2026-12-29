<!-- Copyright (c) 2026 GitOps Manager, S.L. SPDX-License-Identifier: Apache-2.0 -->
## What changed since v0.1.0-alpha.13

**k3s on your own computer**

- With `install_arc` on, the install failed at the runner set's plan step:
  the planner did not take a local cluster (`invalid choice: 'local'`). It
  does now.

Nothing changed for AWS, Azure or Google Cloud.

## Upgrading from v0.1.0-alpha.13

Nothing is needed.
