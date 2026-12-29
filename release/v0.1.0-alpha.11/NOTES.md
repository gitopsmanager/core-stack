<!-- Copyright (c) 2026 GitOps Manager, S.L. SPDX-License-Identifier: Apache-2.0 -->
## What changed since v0.1.0-alpha.10

**Every cloud**

- The Elastic stack now reaches Synced in Argo CD. Before, Elasticsearch,
  Kibana and the APM server ran green, but their Argo CD app stayed
  OutOfSync and the install failed after 40 minutes waiting for it. The
  cause was a CPU limit written as `1000m`: the ECK operator saves it as
  `1`, and Argo CD compares those fields as text.
- The render now writes every size under `resources.requests` and
  `resources.limits` in the form Kubernetes saves (`1000m` becomes `"1"`,
  `1024Mi` becomes `1Gi`), so the same fault cannot come back through
  another component or a value of your own. The amount is the same; only
  the spelling changes. Each rewrite is a `quantity:` line in the render
  step's log.

**k3s on your own computer**

- `setup.sh --replace-app` now also updates Argo CD's own copy of the GitHub
  App. Before, the secret store got the new App and Argo CD kept the old
  one, so Argo CD could not read the CD repo until the stack was installed.

## Upgrading from v0.1.0-alpha.10

Nothing is needed. On a cluster where the Elastic stack shows OutOfSync,
run the install again at this release.
