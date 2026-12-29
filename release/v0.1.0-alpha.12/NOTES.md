<!-- Copyright (c) 2026 GitOps Manager, S.L. SPDX-License-Identifier: Apache-2.0 -->
## What changed since v0.1.0-alpha.11

**Runners on the cluster, on every cloud**

- `install_arc` (on by default) installs the GitHub Actions runner controller
  and one deploy runner set for the stack file's `github_org`. A workflow in
  that organisation runs on the cluster with
  `runs-on: <cloud>-linux-self-hosted-deploy-runner`. The build runner set,
  which builds container images on the cluster, is a paid feature of GitOps
  Manager and is not installed.
- A runner set registers on GitHub as a GitHub App, read from the cloud's
  secret store. The install now looks for that App before it installs
  anything, and stops there when it is missing or cannot be looked for. The
  message says the ways on: store an App (the Google Cloud bootstrap does
  it for you), or set `install_arc` to `false`. Before, the install ran for
  20 minutes and then failed on the runner set, before the example app.
- The deploy runner set now runs on the `general` node pool. Before, it was
  placed on a pool for runners that a from-nothing cluster does not have, so
  its pods would never have started.
- `stacks/README.md` says how to store an App of your own.

**Google Cloud**

- gkemanager-bootstrap's `create-apps.sh` stores its runner App where the
  runner set reads it, so a from-nothing install gets a working deploy
  runner. For Apps made before this, run it once with `--arc-secret-only`:
  no new App, and no browser.
- `stacks/example-gcp.json` shows `install_arc` and says what it needs.

**k3s on your own computer**

- Runners stay off by default. For an organisation they can be turned on:
  the App the setup creates also asks for the permission to register
  runners, and the setup stores it for the runner set and says what to put
  in the stack file. See `examples/k3s/README.md`.

## Upgrading from v0.1.0-alpha.11

This release is for new clusters. On AWS and Azure, where no bootstrap
stores the runners' App yet, store one of your own or set `install_arc` to
`false`; otherwise the install stops at the new check.

## Thanks

To @lokesh190460-a11y, whose run of alpha.10 on GKE from nothing found that
the runner set could not install.
