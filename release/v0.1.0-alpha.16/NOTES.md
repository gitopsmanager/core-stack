<!-- Copyright (c) 2026 GitOps Manager, S.L. SPDX-License-Identifier: Apache-2.0 -->
## What changed since v0.1.0-alpha.15

**Every cloud**

- Every container the stack installs now asks for CPU and memory
  (`resources.requests`). Before, most ran without, so they were the first
  evicted when a node ran short. Together the new requests come to about
  1 CPU and 2 GB.
- Health checks are on wherever the upstream chart offers them: Argo CD
  (application controller, ApplicationSet, notifications, Redis), Argo
  Workflows' server, External Secrets (all three), and RedisInsight.
- No limits were added. `docs/components.md` says why, and where to set
  your own.

## Upgrading from v0.1.0-alpha.15

Run the install again. The pods of the components above restart once, as
their settings change.

## Thanks

To @lokesh190460-a11y, who pointed out the missing requests and health
checks in his GKE report.
