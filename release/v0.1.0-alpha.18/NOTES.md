<!-- Copyright (c) 2026 GitOps Manager, S.L. SPDX-License-Identifier: Apache-2.0 -->
## What changed since v0.1.0-alpha.17

Nothing in this repo. The tag exists so that the number matches
`gkemanager-bootstrap` `v0.1.0-alpha.18`, which it is tested with.

One fix outside this repo reaches every install, at this tag and at
alpha.17 alike, because the example app calls `k8s-deploy` at `@main`:

**Google Cloud**

- With `install_example_app` on, the install failed at its last job,
  `example-app / deploy`. alpha.17 renamed the secrets in Google Secret
  Manager, and `k8s-deploy` still asked for the CD App and Argo CD's
  password under their old names. It now reads
  `gkemanager-global-cd-repo-secret` and
  `gkemanager-<cluster>-argocd-admin-secret`.
- A deploy that stops early no longer logs three template errors after the
  real one.

## Upgrading from v0.1.0-alpha.17

Nothing is needed. If the install failed at `example-app / deploy`, run it
again.

## Not yet proven

The example app's deploy has not run on Google Cloud since the fix.

## Thanks

To @lokesh190460-a11y, whose alpha.17 run on GKE found the failed deploy.
