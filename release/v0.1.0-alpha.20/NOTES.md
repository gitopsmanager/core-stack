<!-- Copyright (c) 2026 GitOps Manager, S.L. SPDX-License-Identifier: Apache-2.0 -->
## What changed since v0.1.0-alpha.19

**Google Cloud**

- **A node pool from the CD repo no longer stops updating.** About ten
  minutes after a pool became Ready, Config Connector reported it
  `UpdateFailed` with `already exists`, and from then on no change to the
  pool in the CD repo reached Google Cloud. v0.1.0-alpha.19 did not cure
  it: the starting size was not the cause. The cause is how the pool named
  its cluster. We wrote the cluster's full path
  (`projects/<project>/locations/<location>/clusters/<cluster>`), and
  Config Connector builds the id it looks a pool up by as
  `project/location/cluster/pool`. With a path in the cluster's place that
  id is read wrongly, the pool is "not found", and the next reconcile tries
  to create it again. The pool now names its cluster by the bare name; the
  project and the location were already in the pool's own fields.
- **`dns_zone_type: public` is refused.** The stack's load balancer on
  Google Cloud is internal, so `public` could only put private addresses
  into a public zone; and with a private zone of the same name attached to
  the network, everything inside it, the runner too, is answered by the
  private zone, which would not have the records (the example app's deploy
  then fails with `curl` exit code 6). The public zone is for Let's Encrypt
  only. `private` is the default, so a stack file that does not set
  `dns_zone_type` is unaffected. Azure keeps both values.

**Every cloud, and k3s**

- **Traefik's wait is back to 10 minutes**, as for every other component.
  The 20 minutes of v0.1.0-alpha.19 answered the wrong question: the
  install that ran out of time was waiting for a Traefik pod that could
  never start, on a bootstrap node with no CPU left. With room to start,
  Traefik was healthy in just over a minute. The size that leaves room is
  now checked by gkemanager-bootstrap `v0.1.0-alpha.20`.

## Upgrading from v0.1.0-alpha.19

Google Cloud:

- **A stack file with `dns_zone_type: public`** must say `private`, or leave
  the field out. If external-dns already wrote records to the public zone,
  remove them there: they hold the load balancer's private address.
- **A cluster whose pools were made by an earlier release** keeps the old
  cluster reference on each pool object, and Config Connector does not let
  it be edited there. A new cluster is the simple way. To keep the
  cluster: put the annotation
  `cnrm.cloud.google.com/deletion-policy: abandon` on the
  `ContainerNodePool`, delete that object (the pool and its nodes stay in
  Google Cloud), and sync the `nodepools` application: the new object takes
  over the pool it finds. This path has not been run.
- Use it with gkemanager-bootstrap `v0.1.0-alpha.20`.

Nothing is needed on AWS, Azure or k3s.

## Not yet proven

None of this has run on Google Cloud.

- That the bare cluster name ends the `already exists` report. It follows
  from reading Config Connector's source and the Terraform provider inside
  it, not from a run. A pool that is still `UpToDate` half an hour after it
  became Ready, and a change of `Count` that reaches Google Cloud, would
  prove it.
- The upgrade path for a pool object made by an earlier release.

## Thanks

To @lokesh190460-a11y, whose alpha.19 run on GKE, with a delegated public
zone and real Let's Encrypt certificates, was the first to prove the
certificate path end to end. The audit log timeline in his report (one
create call, then the failure on the next reconcile with nothing changed)
is what pointed at the lookup and away from the pool's size. He also showed
that the Traefik wait was a full node and not slowness, and found the
`public` zone trap.
