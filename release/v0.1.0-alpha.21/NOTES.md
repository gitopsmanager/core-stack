<!-- Copyright (c) 2026 GitOps Manager, S.L. SPDX-License-Identifier: Apache-2.0 -->
## What changed since v0.1.0-alpha.20

**Google Cloud**

- **A node pool from the CD repo is no longer updated on every reconcile.**
  GKE puts a label of its own on every node pool,
  `goog-gke-node-pool-provisioning-model`, with the value `on-demand` or
  `spot`. Our pool objects did not have it, so Config Connector saw one
  label more in Google Cloud than in the file and sent an update each time
  it looked: 18 updates of one pool in 25 minutes in the alpha.20 test. The
  pool object now carries the label as GKE sets it, so the two match. Found
  and fixed by @lokesh190460-a11y (#8).
- **The `external-dns` workflow refuses `dns_zone_type: public` when run on
  its own.** `install-core-stack` already refused it; starting the
  component's own workflow did not. By @lokesh190460-a11y (#9).

**Every cloud**

- **A mistake in a node pool file stops the render, and says what it is.**
  Two mistakes used to pass without a word:
  - A field the renderer does not know, such as `Labels` or `Taints` for
    `ExtraLabels` or `ExtraTaints`, or a misspelt name, was ignored. It now
    stops the render with the pool, the field, a suggestion where there is
    one, and the fields that cloud accepts.
  - `ExtraLabels` or `ExtraTaints` written with `=` (`tier=day2`) became a
    label named `tier=day2` with no value, which the cloud then refused.
    It now stops the render with the right form, `tier:day2`.

  `Sku` and `Count` are accepted on every cloud, and `Version` in an older
  file is still accepted and ignored. By @lokesh190460-a11y (#9), with the
  list of accepted fields widened to what GitOps Manager writes.
- **Node pools README:** `:` goes between a key and its value; unknown
  fields stop the render; on Google Cloud `Min` and `Max` are needed on
  every pool, also a fixed-size one that uses `Count`.

## Upgrading from v0.1.0-alpha.20

- **Check each cluster's node pool file**
  (`components/nodepools/values.<cluster>.yaml`) for fields outside the
  lists in `components/nodepools/README.md`. A file with one rendered
  before and is refused now, until the field is removed or corrected.
  Nothing in the cloud changes when a render is refused.
- **Google Cloud:** the next render adds the new label to each pool
  object. That is one more update of each pool, and then none.
- Use it with gkemanager-bootstrap `v0.1.0-alpha.21`.

Nothing is needed on k3s.

## Proven by the v0.1.0-alpha.20 run

Both points alpha.20 listed as not yet proven passed on GKE:

- The bare cluster name ends the `already exists` report. With the
  reconcile interval at 60 seconds, a pool with the bare name stayed
  `UpToDate` for over 31 minutes with one create call, while a control
  pool with the old full path failed 60 seconds after it became Ready. A
  change of `Count` from 1 to 2 and back reached Google Cloud both times.
- The upgrade path for a pool made by an earlier release: abandon, delete
  the object, sync. The pool was taken over and its node was not touched.

The install also passed 22 of 22 jobs on the first try, Traefik included.

## Not yet proven

- That Google Cloud accepts the provisioning-model label when we set it,
  and that the repeated updates stop. The label was rendered and compared,
  not run on a cluster.
- The field check against node pool files that exist today. It was run
  with every field GitOps Manager writes for AWS and Azure, and the
  rendered output there is unchanged.

## Thanks

To @lokesh190460-a11y, for the two fixes and for the alpha.20 run on GKE.
His control pool, old path beside new on the same cluster, is what turned
"we think this is the cause" into proof; and the audit log count of 18
updates is how the label was found at all.
