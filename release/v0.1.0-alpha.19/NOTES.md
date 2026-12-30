<!-- Copyright (c) 2026 GitOps Manager, S.L. SPDX-License-Identifier: Apache-2.0 -->
## What changed since v0.1.0-alpha.18

**Google Cloud: node pools from the CD repo**

- **A pool is now a fixed size unless you ask for autoscaling**, as on AKS.
  Two new fields in a pool's entry
  (`components/nodepools/values.<cluster>.yaml`):

  | Field | Default | Meaning |
  |---|---|---|
  | `AutoScale` | `false` | `true`: GKE's autoscaler owns the count between `Min` and `Max`. Otherwise the pool holds `Count` nodes |
  | `Count` | `Min`, or 1 | The fixed size, per zone. Change it to resize the pool |

  Until now every GKE pool was autoscaled, and that could not be turned off.
- **No starting size is written for a pool any more.** Ten minutes after a
  pool became Ready, Config Connector could report it `UpdateFailed` with
  `already exists`, and from then on no change to the pool in the CD repo
  reached Google Cloud. We believe the starting size (`initialNodeCount`)
  was the cause: it cannot be changed on a pool that exists, and it stopped
  matching once the autoscaler had moved the count. A fixed pool now carries
  only its `Count`, and an autoscaled pool only `Min` and `Max`.
- **An autoscaled pool may start with no nodes.** With no starting size,
  GKE's autoscaler adds a node only when a pod is waiting for one. `Min`
  stops it scaling down; it does not bring a pool up.
- **The install waits for a fixed pool's nodes.** A pool counts as done when
  exactly `Count` of its nodes are Ready in each zone, where before it was
  enough for Google Cloud to say the pool was running. An autoscaled pool's
  nodes are not counted.

**Every cloud, and k3s**

- **The example app now deploys when the zone's certificate is self-signed
  or from a private authority.** The deploy signs in to Argo CD over HTTPS
  and refused such a certificate (`curl` exit code 60). The install now
  reads `ca.crt` from the stored certificate
  (`<zone_prefix>-dns-zone-certs`) and gives it to the deploy, which uses it
  only when it signed what Argo CD serves, and the runner's own trusted
  authorities otherwise. Checking is never switched off, and a Let's Encrypt
  certificate is treated as before. When `ca.crt` cannot be read the run
  says so and goes on as it did.
- **Traefik gets 20 minutes to become healthy**, where every other
  component gets 10. It is healthy only when the cloud has built its load
  balancer, and its pods need nodes of the general pool, which on a new
  cluster may still be starting. A first install has been seen to run out
  of the 10 minutes and pass on a re-run with nothing changed.

## Upgrading from v0.1.0-alpha.18

Google Cloud, with node pools in the CD repo:

- **A pool written before this release becomes a fixed pool.** An entry
  with `Min` and `Max` and no `AutoScale` now gives a pool of `Min` nodes
  that does not grow. Add `AutoScale: true` to the entry to keep it
  autoscaled, or set `Count` to the size you want.
- Use it with gkemanager-bootstrap `v0.1.0-alpha.19` and run its `setup.sh`
  again: without the permission it adds, a pool cannot be made.

Nothing is needed on AWS, Azure or k3s.

## Not yet proven

None of this has run on Google Cloud.

- That leaving out the starting size ends the `already exists` report. If
  you see it again, the output of
  `gcloud container node-pools describe <pool> --cluster <cluster> --location <location>`
  at that moment would tell us why.
- Changing a pool that is autoscaled today to a fixed one, through Config
  Connector.
- The example app's deploy with a self-signed certificate.

## Thanks

To @lokesh190460-a11y, whose alpha.18 run on GKE found all of these: the
node pool that stopped updating, the refused certificate and the Traefik
wait. The same run was the first to show the example app deploying through
the cloud runner, a create that changes nothing after hand-over, and a
destroy that removes a pool Config Connector made.
