<!-- Copyright (c) 2026 GitOps Manager, S.L. SPDX-License-Identifier: Apache-2.0 -->
## What changed since v0.1.0-alpha.14

**Every cloud**

- With `install_arc` on, the deploy runner's pod never started: it waits for
  an environment map (ConfigMap `env-map` in `arc-<org>`) that nothing
  wrote. The install reported success all the same. The install now writes
  the map for this one cluster, from the stack file: `environment`,
  `dns_zone`, and the registry the cluster pulls from (`container_registry`,
  which is `example_app_registry` unless you set it). A workflow on the
  runner reads it as `$ENV_MAP`.

## Upgrading from v0.1.0-alpha.14

Run the install again. If you created `env-map` by hand to get the runner
going, delete it first, so that Argo CD creates its own:
`kubectl delete configmap env-map -n arc-<org>`.
