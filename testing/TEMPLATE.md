<!-- Copyright (c) 2026 GitOps Manager, S.L. SPDX-License-Identifier: Apache-2.0 -->
# <release> on <system>, <processor>

- **Release:** the tag you ran, for example `v0.1.0-alpha.7`
- **Date:**
- **By:** your name or GitHub handle
- **Where:** k3s on your own PC, or EKS, AKS, GKE, or your own cluster

## The machine

The system and its version, the processor (amd64 or arm64), the memory, and
for k3s how much of it podman was given.

## What was installed

Which parts of the stack: all of it, or what you switched off in the stack
file and why (for example `"install_eck": false` on a 16 GB laptop).

## What had to be changed

Each thing you had to change to make it work, in the order you met it: what
happened, and what you did about it. Say "nothing" if nothing.

## How it ended

What came up and what did not: the workflow run (a link if the repo is
public), the Argo CD applications, the pods, the addresses that answered.

## Not tried

What this run did not cover.
