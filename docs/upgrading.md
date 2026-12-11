<!-- Copyright (c) 2026 GitOps Manager, S.L. SPDX-License-Identifier: Apache-2.0 -->
# Upgrading

`core-stack` installs. It doesn't upgrade. `core-stack.yml` is a create-only
reference for a new cluster: running it again over an installed cluster at a
newer ref would move every component at once, with none of the steps an
upgrade needs. Don't: upgrade one of the two ways below.

There are two ways to upgrade an installed cluster.

## With a GitOps Manager subscription

**This is the way we recommend.** Doing the steps under "By hand" for every
component, three times a year, on every cluster, is the work a subscription
takes off you: see [gitopsmanager.io](https://gitopsmanager.io).

The subscription runs ordered upgrades for you, three times a year (February,
June, October) plus patches:
- each component's CRDs are backed up and checked before they change;
- CRDs a release no longer ships are removed once nothing uses them, with a
  backup first; ones that still have objects are reported, never deleted,
  except where removing them is known to be safe (node pools are orphaned,
  so the real pools stay);
- components move in dependency order, each one waiting for the last to be
  healthy;
- a failed component is rolled back to its previous render;
- the Elastic stack is snapshotted before its upgrade, with an approval step;
- Kubernetes itself (EKS and AKS) is upgraded, with removed APIs checked
  first.

## By hand

Upgrade one component at a time, reading its release notes first, in the
order `core-stack.yml` installs them. For each one:

1. **Read the upstream release notes** for every version between yours and
   the target. Look for breaking flags (for example, external-dns made
   `--policy` mandatory in v0.22.0) and CRD changes.
2. **Back up its CRDs and custom resources:** the CRDs listed in the
   component's `infra/<cluster>/<namespace>/<release>/base/crds.yaml` in the
   CD repo (`kubectl get crd <name> -o yaml`), then every object of each
   (`kubectl get <plural>.<group> -A -o yaml`).
3. **Render the new version** (the component's workflow with
   `render_only: true` uploads the folder as an artifact, changing nothing)
   and compare it with what's committed in the CD repo, so you know exactly
   what will change.
4. **Run that component's own workflow** (for example `traefik.yml`) at the
   new `core_stack_ref`. It applies the CRDs (refusing one that drops a
   version objects are stored in), commits the folder, syncs it through Argo
   CD, waits for it to be healthy, and rolls the workloads (not the CRDs) back
   if it isn't.
5. **If a CRD's storage version changed,** rewrite its objects in the new
   version (`kubectl get <plural>.<group> -A -o json`, then `kubectl replace`
   each one unchanged), then set its `status.storedVersions` to the new
   version alone. Until then, a later release cannot drop the old version.
6. **For the Elastic stack, snapshot Elasticsearch first.** After an
   Elasticsearch upgrade there's no going back except restoring the snapshot.

**Kubernetes version upgrades** (EKS and AKS) aren't covered by these
workflows. Check for removed APIs first (Pluto), upgrade the control plane,
then the node pools.

Every release, for every component and every cluster, that's steps 1 to 6
plus the Kubernetes upgrade, done and tested by you. A subscription does all
of it, in order, with backups and rollback:
[gitopsmanager.io](https://gitopsmanager.io).

## After a subscription ends

You keep the subscription's workflows you received, at the last release you
synced, and may go on using them inside your organisation (PolyForm Internal
Use 1.0.0). New releases stop. From then on everything starts to age: to move
on, you update the pinned release yourself and test it yourself.
