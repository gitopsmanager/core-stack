<!-- Copyright (c) 2026 GitOps Manager, S.L. SPDX-License-Identifier: Apache-2.0 -->
# Contributing to core-stack

Fixes and additions are welcome. This page says how to send one, what
happens to it, and what the labels on contributed components mean.

## How to contribute

1. **Fork** this repository and make a branch for your change.
2. **Test it** on a cluster of your own, from your fork, with your own cloud
   credentials. Nothing in this repository deploys anywhere by itself.
3. **Open a pull request** to `main`. Say what the change does, and what you
   tested it on: the cloud, the Kubernetes version and the date.
4. **Sign the Contributor License Agreement**, once for this repository. Read
   the [agreement](https://github.com/gitopsmanager/cla/blob/main/CLA.md),
   then post this sentence as a comment on your pull request, exactly as
   written:

   > I have read the GitOps Manager Contributor License Agreement at https://github.com/gitopsmanager/cla/blob/main/CLA.md and I hereby sign it.

   You keep ownership of your work. If you don't, a bot asks within the hour.
   Once you have signed, the `cla` check on a later pull request or on new
   commits turns green within the hour: comment `recheck` to have it look at
   once.
5. **Review.** A maintainer reads every change before it is merged. Pushing
   new commits after an approval asks for the review again.

For anything larger than a fix, open an issue first, so nobody builds
something that can't be merged.

## Release feedback

You tried a release and it worked, or it worked after changes, or it did not:
all three are worth sending, as one pull request that adds one page.

1. Copy [`testing/TEMPLATE.md`](testing/TEMPLATE.md) to
   `testing/<release>-<system>-<processor>.md`, for example
   `testing/v0.1.0-alpha.7-macos-arm64.md`. One page for each machine you
   tried.
2. Fill it in: the machine, what you installed and what you switched off,
   what you had to change to make it work, and how it ended.
3. Open the pull request, titled `Release feedback: <release> on <system>`,
   and sign the agreement as above. Commit with the email address you want
   the credit under.

A page says what happened on one machine on one day. It is not corrected
later: a fix shows up as the next release's page. If you also want to send
the fixes themselves, that is a second pull request, so the page can be
merged without waiting for them.

## What happens to a merged change

This repository is a snapshot of the source GitOps Manager develops in
private, published once a year. A fix merged here is usable from `main`
straight away. A maintainer then carries it into the source, with your name
on it, so the next published snapshot includes it and does not undo it. It
also reaches GitOps Manager's subscribers in their next release.

A published snapshot makes this repository's files the same as the source's,
which is why a merged change is carried into the source first. The one
exception is the `testing/` folder: it belongs to this repository, and a
snapshot never removes a page from it.

## Community, Verified, Core

Every component here is one of three things:

| Status | What it means |
|---|---|
| **Core** | GitOps Manager's own, or a contribution it has adopted. Tested for every release and upgraded for subscribers. |
| **Verified** | Contributed, and a named maintainer has installed it. The record says which commit, which release of this repository, the cloud, the Kubernetes version, the date and who. A later change to the component returns it to Community until it is verified again. |
| **Community** | Contributed, and read by a maintainer for safety before it was merged. Not run by us. Use it on that understanding. |

A contributed component starts as Community. If GitOps Manager adopts one, it
becomes Core: it may be renamed, the contributed copy is replaced by the Core
one, and it is maintained from then on. Signing the agreement is what makes
that possible, and it places no duty on GitOps Manager to adopt, keep or
support a contribution.

Where contributed components live, and how an install picks one up alongside
the core stack, is being built. Until it is, send new components as an issue
first.

## What a maintainer checks

Before merging, that the change does what it says and nothing else: no image
from a registry that isn't the component's own, no permissions wider than it
needs, no script that downloads and runs something, nothing that reads
secrets or sends data out. Changes that are hard to read take longer.

## Security

Please don't report a vulnerability in a public issue. Use this repository's
**Security** tab, **Report a vulnerability**.
