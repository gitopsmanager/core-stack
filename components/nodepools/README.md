<!-- Copyright (c) 2026 GitOps Manager, S.L. SPDX-License-Identifier: Apache-2.0 -->
# Node pools from the CD repo

A cluster's node pools as a file: each pool becomes a resource that its node
pool operator acts on, an ACK `Nodegroup` on EKS, an Azure Service Operator
`ManagedClustersAgentPool` on AKS, or a Config Connector `ContainerNodePool` on
GKE.

**Not yet tested.** This has not run against a real cluster. Try it on a
cluster you can afford to lose first.

## Before the first run

1. **The operator's identity:**
   - **EKS:** eksmanager-bootstrap's create makes it. For a cluster made another
     way, run its `bootstrap-cluster-identities.yml`.
   - **AKS:** run aksmanager-bootstrap's `bootstrap-cluster-identities.yml` with
     identity `aso`. It also writes the client ID to the vault, where the operator
     reads it.
   - **GKE:** gkemanager-bootstrap's create makes it (`cnrm-<cluster>`). For a
     cluster made before that, run its `bootstrap-cluster-identities.yml` with
     identity `cnrm`.
2. **The operator:** set `install_node_pool_operator` to `true` in
   `stacks/<cluster>.json`.

## The file

`components/nodepools/values.<cluster>.yaml`, in your copy of this repo. List
only the pools this file should own. Any other pool on the cluster is left
alone.

On EKS:

```yaml
pools:
  - Name: general
    VMSize: m6i.large
    Min: 2
    Max: 6
  - Name: gpu
    VMSize: g5.xlarge
    Min: 0
    Max: 4
    Spot: true
    ExtraLabels: "team:ml"
```

On AKS:

```yaml
pools:
  - Name: general
    VMSize: Standard_D4s_v5
    Min: 2
    Max: 6
    AutoScale: true
    NodeZones: "1,2,3"
```

### Fields on both clouds

| Field | Required | Meaning |
|---|---|---|
| `Name` | Yes | The pool's name. On AKS, the name with its suffixes must be lower-case letters and digits, start with a letter, and be at most 12 characters |
| `VMSize` | Yes | The instance type or VM size |
| `Min`, `Max` | Yes | `0 <= Min <= Max`, and `Max` at least 1 |
| `Spot` | | `true` for spot capacity. Adds an `s` to the pool's cloud name |
| `System` | | `true` for a system pool, tainted `CriticalAddonsOnly=true:NoSchedule` |
| `ExtraLabels`, `ExtraTaints` | | `"key:value, key:value"`, with `:` between a key and its value (not `=`). Extra taints are `NoSchedule`, and AKS system pools ignore them |
| `DiskSize` | | In GB. EKS defaults to 80 and can't change it after creation. AKS uses it only with `DiskType: Ephemeral` |
| `NodegroupName` | | Use exactly this cloud name instead of working one out, for example to take over an existing pool |

A field that is not in these tables, or not one of this cloud's own fields below, stops the render with an error that names it, so a misspelt field (or `Labels` instead of `ExtraLabels`) is not quietly ignored. `Sku` and `Count` are accepted on every cloud, also where that cloud's pools do not use them.

Every pool is labelled `sku=<sku>`. A pool is also tainted `sku=<sku>:NoSchedule`,
except an AKS system pool, so workloads need a matching toleration.

### EKS only

| Field | Default | Meaning |
|---|---|---|
| `Sku` | `Name` | The value of the `sku` label and taint |
| `Subnets` | The cluster's subnets | Comma separated. A pool whose `Name` equals its `Sku`, on only some subnets, gets the zones added to its cloud name |
| `AmiType` | Chosen from `VMSize` | An Amazon Linux 2023 type for x86, Arm or NVIDIA GPU instances |

The cluster autoscaler owns the node count. `Min` is only the starting size.

### AKS only

| Field | Default | Meaning |
|---|---|---|
| `AutoScale` | `false` | `true` uses `Min` and `Max`. Otherwise the pool holds `Count` nodes |
| `Count` | `Min`, or 1 | The fixed size when `AutoScale` is off |
| `NodeZones` | None | `"1,2,3"`. Adds `z123` to the pool's cloud name |
| `DiskType` | `Managed` | `Managed` or `Ephemeral` |
| `MaxIPs` | 40 | Maximum pods per node |
| `SpotPrice` | -1 | Maximum spot price. -1 means up to the on-demand price |
| `SubnetId` | None | The subnet's ARM ID |
| `noGpu` | `false` | Skip the GPU driver install |

### GKE only

| Field | Default | Meaning |
|---|---|---|
| `Sku` | `Name` | The value of the `sku` label |
| `AutoScale` | `false` | `true` uses `Min` and `Max` only: GKE's own autoscaler owns the count between them, and no count is written. Otherwise the pool holds `Count` nodes |
| `Count` | `Min`, or 1 | The fixed size when `AutoScale` is off. Change it to resize the pool |
| `NodeZones` | The cluster's zones | `"europe-west1-b,europe-west1-c"` |

`Min` and `Max` are required on every pool, also on a fixed-size one that uses `Count`. `Count`, `Min` and `Max` are per zone. A pool is a fixed size unless
`AutoScale` is on, as on AKS. **Before v0.1.0-alpha.19 every GKE pool was
autoscaled:** a pool file written then, with `Min` and `Max` and no
`AutoScale`, now gives a fixed pool of `Min` nodes. Add `AutoScale: true` to
keep it autoscaled. `DiskSize` defaults to 100.

The pool names its cluster by the cluster's bare name, with the project and the
location in the pool's own fields. Up to v0.1.0-alpha.19 it was the cluster's
full path, and Config Connector then lost sight of the pool after making it:
`UpdateFailed`, `already exists`, and no later change reached Google Cloud. A
pool object made by an earlier release keeps the old reference (it cannot be
edited on a live object): see the v0.1.0-alpha.20 release notes.

An autoscaled pool may start with no nodes: no starting size is given, and
GKE's autoscaler adds a node only when a pod is waiting for one (`Min` stops
it scaling down; it does not bring a pool up). The install waits for a fixed
pool to have its `Count` nodes Ready, and does not count an autoscaled pool's
nodes. Pools are labelled `sku=<sku>` and, as the
create made them, not tainted with it: Config Connector's own pods take no
tolerations. A `System` pool is still tainted `CriticalAddonsOnly`. Every pool
runs as the cluster's node service account.

There is no version field. An existing pool keeps its live Kubernetes version,
and a new pool takes the cluster's. On GKE no version is rendered either: the
pools have auto-upgrade on, so GKE keeps the nodes patched in the cluster's
maintenance window (the cluster file's `maintenance`, in gkemanager-bootstrap),
and moves them with the control plane.

## Applying it

`install-core-stack` applies the file when it installs a new cluster. After
that, don't run the whole stack again. Copy `examples/client-nodepools.yml` into
`.github/workflows/` as `apply-nodepools.yml` and run that instead.

## Examples of a change

Each one starts from the EKS file above. Edit the file, commit it, then run
`apply-nodepools` from that branch.

**Scale a pool:** change the numbers and run with `removed_pools` empty.

```diff
   - Name: general
     VMSize: m6i.large
     Min: 2
-    Max: 6
+    Max: 10
```

**Add a pool:** add its entry and run with `removed_pools` empty.

```diff
+  - Name: batch
+    VMSize: c6i.xlarge
+    Min: 0
+    Max: 8
```

**Remove a pool:** delete its entry and run with `removed_pools` set to its
cloud name. `gpu` is a spot pool, so its cloud name is `gpus`.

```diff
-  - Name: gpu
-    VMSize: g5.xlarge
-    Min: 0
-    Max: 4
-    Spot: true
-    ExtraLabels: "team:ml"
```

**Change something a pool can't change in place,** such as the instance type on
EKS. This takes two commits and two runs:

1. Delete the entry and run with `removed_pools` set to its cloud name.
2. Add it back with the new setting and run with `removed_pools` empty.

## Before you change the file

- **A pool of the same name already in the cloud is taken over,** and the
  operator then applies the file's settings to it.
- **Removing a pool from the file deletes it from the cloud.** Pass its cloud
  name in `removed_pools` so the run waits until it has gone.
- **Nothing here stops you removing the last system pool.** AKS refuses it. Add
  the new pool first, then remove the old one in a second run.
- **To change something a pool can't change in place,** remove it in one run and
  add it back in the next.
- **A failed run is not rolled back:** putting the previous file back could
  delete a pool that is still coming up.
