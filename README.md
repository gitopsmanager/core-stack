<!-- Copyright (c) 2026 GitOps Manager, S.L. SPDX-License-Identifier: Apache-2.0 -->
# core-stack

Reusable GitHub workflows that install the GitOps Manager core stack on EKS,
AKS and GKE clusters through Argo CD. This is the public, create-only reference
part. Auto sync of tested updates and upgrades three times a year, day-2
operations, cluster monitoring and the GUI come with a GitOps Manager
subscription, which uses the same workflows.

Open source under the [Apache License 2.0](LICENSE). Copyright GitOps
Manager, S.L.

## What's free, and what a subscription adds

| What | Licence |
|---|---|
| **core-stack** (this repo, a public snapshot): the components and their workflows, `core-stack.yml`, `install-component.yml`, the actions | Apache 2.0 |
| **The bootstrap repos** ([`eksmanager-bootstrap`](https://github.com/gitopsmanager/eksmanager-bootstrap), [`aksmanager-bootstrap`](https://github.com/gitopsmanager/aksmanager-bootstrap), [`gkemanager-bootstrap`](https://github.com/gitopsmanager/gkemanager-bootstrap)): setup and workflows to create clusters, pod / workload identities, the VPC / VNet with NAT, DNS zones (Route 53 / Azure DNS), Let's Encrypt certificates, and the secrets store (Secrets Manager / Key Vault). Use it as it is, modify it, or bring your own IaC. **Coming:** the full public reference architecture, so the whole stack can be stood up without the SaaS, and the rest of Google Cloud's bootstrap (the GKE create is in `gkemanager-bootstrap`). | Apache 2.0 |
| **[runner-images](https://github.com/gitopsmanager/runner-images)** | Apache 2.0 |
| **The CI/CD GitHub actions** (e.g. [`multicloud-build-action`](https://github.com/gitopsmanager/multicloud-build-action)) | MIT |
| **The subscription's workflows**, synced into your private repos: **auto sync** of tested updates and upgrades three times a year (February, June, October), day-2 operations, and the cluster monitor's workflows and modules | PolyForm Internal Use 1.0.0: you keep using what you received after a subscription ends, but may not redistribute it. New releases stop then: you update the pinned release and test it yourself ([docs/upgrading.md](docs/upgrading.md)) |
| **The cluster-monitor image** | Its own licence: use only during the subscription |

Copyright GitOps Manager, S.L. Apache 2.0 rather than MIT for the open-source
stack, mainly for its explicit patent grant, and because it requires changes
to be marked. Every file carries its licence as an SPDX header, and only
Apache-2.0 files are published to the public repos.

> **Alpha.** These workflows are new. They are built from the GitOps Manager
> agent, which installs and upgrades the same stack on AWS and Azure today.
> k3s has been run end to end; the cloud paths have not yet. What has been
> tested locally is listed under [Tested](#tested).

## Installing a cluster

Pick where the cluster runs. Everything that makes a cloud cluster is in that
cloud's bootstrap repo. k3s has no bootstrap repo: its setup is here, in
[`examples/k3s`](examples/k3s).

### k3s, on your own PC

No cloud account, and you stay in your copy of this repo. Each step links to
its full instructions in [examples/k3s/README.md](examples/k3s/README.md).
The commands use `client/core-stack` and `client/continuous-deployment` for
your two repos: edit as needed.

The setup is given no GitHub sign-in and no token. You approve two things
yourself in the browser: a GitHub App that can write to your CD repo and
nothing else, and a runner on your copy of this repo.

**On Windows, one script does steps 1 to 4.** A new PC needs nothing first.
In PowerShell, in the folder your clones live in:

```powershell
irm https://raw.githubusercontent.com/gitopsmanager/core-stack/main/examples/k3s/prereqs.ps1 -OutFile prereqs.ps1
powershell -ExecutionPolicy Bypass -File .\prereqs.ps1 -Install
```

The first line saves the script, so you can read it before you run it. It
installs WSL 2 when that is missing and stops: restart the PC and run the
second line again. It then installs Git and the other tools, asks for your
GitHub organization and the names of your two repos, opens GitHub's page to
create each one that is not there yet (you press **Create**), clones your
copy and writes the stack file. It is given no GitHub sign-in: git asks you
for its own, in the browser. `-ExecutionPolicy Bypass` lets this one run
start a script that is not signed, and changes no setting on the PC. When it
ends with nothing to put right, commit the stack file as it says and go on
from step 5. See [examples/k3s/README.md](examples/k3s/README.md#windows-one-script).

**On macOS and Linux**, steps 1 to 4 by hand:

1. **[Make a private copy of this repo and clone it](examples/k3s/README.md#your-two-repos).**
   The workflows run in your copy, and a runner on your PC is registered on
   it, so keep it private. On GitHub, create a new private, empty repo
   ([this link](https://github.com/new?name=core-stack&visibility=private)
   fills in the name and Private; choose your organization under **Owner**),
   then:

   ```bash
   git clone https://github.com/gitopsmanager/core-stack.git
   cd core-stack
   git remote set-url origin https://github.com/client/core-stack.git
   git push -u origin main --follow-tags
   ```

2. **[Create your CD repo](examples/k3s/README.md#your-two-repos).** On
   GitHub, a new private repo in the same account or organization
   ([this link](https://github.com/new?name=continuous-deployment&visibility=private)),
   with **Add a README file** ticked. The stack's rendered files are
   committed there.

3. **[Get the PC ready](examples/k3s/README.md#what-you-need).** The script
   installs the tools and podman. You must accept mkcert, which makes a
   certificate authority on your PC and adds it to the PC's trusted list.

   macOS:

   ```bash
   bash examples/k3s/prereqs-macos.sh --install
   ```

   Linux with apt:

   ```bash
   bash examples/k3s/prereqs-linux.sh --install
   ```

   Everything from here on runs in Bash (Git Bash on Windows), from the top
   folder of your copy of this repo.

4. **[Write the stack file](examples/k3s/README.md#1-the-stack-file).** Copy
   the example:

   ```bash
   cp stacks/example-k3s.json stacks/k3s-local.json
   ```

   Edit `stacks/k3s-local.json` and set your CD repo:

   ```json
   "cd_repo": "client/continuous-deployment",
   ```

   Commit and push:

   ```bash
   git add stacks/k3s-local.json
   git commit -m "k3s-local stack file"
   git push
   ```

5. **[Fill the image cache](examples/k3s/README.md#2-fill-the-image-cache).**
   Several GB; let it finish before the next step.

   ```bash
   bash examples/k3s/image-cache.sh fill --release 2026Q3
   ```

6. **[Run the setup](examples/k3s/README.md#3-run-the-setup).** It works out
   your two repos from the clone and the stack file and shows them, starts
   k3s in one podman container, installs Argo CD and starts a runner.

   ```bash
   bash examples/k3s/setup.sh
   ```

   Twice it needs you in the browser:

   - **The GitHub App** the workflows write your CD repo with. Click
     **Create GitHub App**, then install it: choose **Only select
     repositories** and tick your CD repo only. The setup does not go on
     until the App is installed on that repo and no other.
   - **The runner.** It opens your copy's **New self-hosted runner** page.
     Copy the code after `--token` and paste it into the setup. The code can
     only register a runner on that repo, and only for an hour.

7. **[Add the App's line](examples/k3s/README.md#4-the-apps-line).** The
   stack file has to say which App writes your CD repo, so the setup prints
   one line for it. Put it in `stacks/k3s-local.json`, with your own client
   ID.

   The line is not secret: it is the App's public ID. The App's private key
   is not on GitHub at all: it stays in the cluster on your PC, where the
   workflows read it.

   ```json
   "cd_app_client_id": "Iv23liXXXXXXXXXXXXXX",
   ```

   Commit and push:

   ```bash
   git add stacks/k3s-local.json
   git commit -m "k3s-local: the App's client ID"
   git push
   ```

8. **[Install the stack](examples/k3s/README.md#5-install-the-stack).** It
   installs every component, then the example app.

   On GitHub, in your copy of this repo: **Actions** -> **install-core-stack**
   -> **Run workflow**, and type the cluster's name:

   ```
   k3s-local
   ```

9. **[Open it](examples/k3s/README.md#6-open-it).** The run's summary lists
   the addresses. The example app:

   ```
   https://k3s-local-python-hello-python-hello.k3s.localhost
   ```

Behind a corporate firewall podman may not be able to pull images. See
[Behind a corporate firewall](examples/k3s/README.md#behind-a-corporate-firewall).

### AWS, Azure and Google Cloud

The stack installs on a cluster that exists. Build the cluster with its
cloud's bootstrap repo first, following that repo's README:

| Cloud | Build the cluster with |
|---|---|
| AWS (EKS) | [eksmanager-bootstrap](https://github.com/gitopsmanager/eksmanager-bootstrap#readme) |
| Azure (AKS) | [aksmanager-bootstrap](https://github.com/gitopsmanager/aksmanager-bootstrap#readme) |
| Google Cloud (GKE) | [gkemanager-bootstrap](https://github.com/gitopsmanager/gkemanager-bootstrap#readme) |

Then come back here: put the cluster's settings in `stacks/<cluster>.json`
(see [`stacks/README.md`](stacks/README.md) and the examples) and run
**install-core-stack** with the cluster's name.

The install needs a runner that can reach the cluster. How the open-source
path gets one on the clouds is still being decided.

### What the install does

Argo CD is installed by Terraform when the cluster is created
(`eksmanager-bootstrap` `terraform/create-cluster`, stage `4-platform`): the
`argo-cd` component with its ExternalSecrets off, and `repo-secret` and
`argocd-secret` written directly. Everything else goes through that Argo CD.

`core-stack.yml` then installs the rest in dependency order. Each job is one
of the component workflows below, so any component can also be installed or
re-run on its own.

```
external-secrets               the operator and the ClusterSecretStore cloud-secret-store
└─ argo-cd                     Argo CD's own Application; its ExternalSecrets take over the secrets Terraform wrote
   ├─ aws-load-balancer-controller  (AWS)
   ├─ external-dns
   │    └─ traefik                  needs both of the above
   │         ├─ headlamp, argo-workflows, redisinsight
   │         └─ eck-stack           also needs eck-operator
   ├─ cluster-autoscaler            (AWS)
   ├─ metrics-server                (off by default: EKS add-on, AKS built in)
   ├─ kube-state-metrics
   ├─ arc-controller ─ arc-runner-sets
   ├─ aks-node-termination-handler  (Azure)
   ├─ eck-operator
   ├─ ack-eks-controller            (AWS; off until the cluster's node pools move to the CD repo)
   └─ cert-manager                  (Azure; the same)
        └─ azure-service-operator   (Azure; the same)
```

`core-stack.yml` is generated, and each release replaces it.

It installs on a new cluster only; it never upgrades one.

## Components (2026Q3 versions)

| Component | Namespace | Chart | App |
|---|---|---|---|
| external-secrets (+ ClusterSecretStore `cloud-secret-store`) | external-secrets | 2.12.0 | v2.12.0 |
| argo-cd (+ AppProject `infra`, repo secret) | argocd | 10.9.6 | v3.5.3 |
| aws-load-balancer-controller | kube-system | 3.5.0 | v3.5.0 |
| external-dns | kube-system | 1.22.0 | v0.22.0 |
| traefik | kube-system | 41.6.0 | v3.7.13 |
| cluster-autoscaler | kube-system | 9.59.0 | v1.35.0 |
| metrics-server | kube-system | 3.14.0 | v0.9.0 |
| kube-state-metrics | kube-system | 8.6.0 | v2.20.0 |
| headlamp | headlamp | 0.45.0 | 0.45.0 |
| argo-workflows | argo | 2.0.6 | v4.1.3 |
| redisinsight | redis | own templates | 3.8 |
| arc-controller | arc-system | 0.14.2 (OCI) | 0.14.2 |
| arc-runner-sets (the deploy set; the build set is the subscription's) | arc-&lt;org&gt; | 0.14.2 (OCI), two aliases | runner 2.337.0 |
| aks-node-termination-handler | kube-system | 1.2.0 | v1.0.23 |
| eck-operator (+ `default-retain` StorageClass) | elastic-system | 3.5.0 | 3.5.0 |
| eck-stack | eck | own templates | 9.5.4 |
| ack-eks-controller (node groups, EKS) | ack-system | 1.24.3 (OCI) | 1.24.3 |
| cert-manager (for Azure Service Operator, AKS) | cert-manager | v1.21.2 | v1.21.2 |
| azure-service-operator (agent pools, AKS) | azureserviceoperator-system | 2.21.1 | v2.21.1 |

The last three are new with node pools from the CD repo (not in the 2026Q3
release), installed only when `install_node_pool_operator` is on. See
[`components/nodepools/README.md`](components/nodepools/README.md).

Each component's `values.yaml` explains its choices, and what differs from
the agent's install, in its comments.

## Open questions (from building the components)

These need a decision before the first real install.

1. **Webhook certificates (decided 29 Oct 2026: no cert-manager; 3 Nov 2026:
   cert-manager on AKS only, for Azure Service Operator, whose webhooks
   require it. Everything below still holds for the other components.)**
   - **External Secrets and ECK:** the webhooks are on. Each chart renders an
     *empty* Secret that its operator fills on the cluster, which the render
     now allows, and each operator writes the CA into its webhook
     configuration. The Applications ignore those fields (`ignore_differences`
     in `external-secrets.yml` and `eck-operator.yml`). Untested on a cluster.
   - **AWS Load Balancer Controller:** the serving certificate is made per
     cluster by Terraform in `/EKSManager/<cluster>-aws-lbc-webhook-tls` and
     read by an ExternalSecret; the CA comes in as `webhook_ca_bundle`. The
     chart's own Secret is dropped from the render (`render-drop.yaml`).
2. **Identity on AWS.** The default is EKS Pod Identity, matching the
   associations `awsapi.py` and Terraform create at cluster build. IRSA is
   available per component (`aws_identity: irsa` plus a role ARN). The
   workflows don't create associations. External Secrets' store then assumes
   `secrets_role_arn` in the shared services account: **for now
   `EKSManagerAgentRole`, which must change** to a dedicated reader
   ([docs/aws-roles-and-scp.md](docs/aws-roles-and-scp.md)).
3. **Taking over an agent-installed cluster.** These Deployments or
   StatefulSets have selectors the upstream charts can't match, so they must
   be deleted before the first sync, with a short outage each:
   - external-dns
   - Argo CD: 6 workloads
   - Argo Workflows: `argo-server`, `workflow-controller`
   - Headlamp

   Traefik, kube-state-metrics, RedisInsight, the ARC controller and the ECK
   operator match. Argo CD only prunes what it tracks, so the agent's leftover
   objects stay until they're removed by hand.
4. **Headlamp sign-in:** `headlamp.yml` adds the cluster's Entra redirect
   URI after installing, as the agent did. It has not run yet. Entra group permissions
   in the cluster are the client's to set up. Its namespace is `headlamp`,
   because the existing redirect URIs depend on it.
5. **The Elastic stack:**
   - The 7-day ILM policies the agent set through the Elasticsearch API
     are now applied by a PostSync Job on every sync (`ilm.*` values); it
     has not run on a cluster yet.
   - Beats use `Replace=true` to drop the agent's `configRef`.
   - On takeover, copy the live counts, resources and volume sizes into
     values **before** the first sync, or Elasticsearch scales or restarts.
   - A node upgrade's operator scale-to-zero shows as OutOfSync in Argo CD
     until the next sync. There is no self-heal, so it is not undone.
6. **Argo CD users** live in the GUI's database. Nothing writes them into
   `values/argo-cd/common.yaml` yet.
7. **Legacy public Azure zones** store a pre-built manifest, not PEM
   properties, so the zone-cert ExternalSecrets can't read them.
8. **ARC:**
   - The runner image is pinned (2.337.0) and needs a bump every release.
   - The resource defaults are kmcore's, which differ from the GUI's.
   - The `env-map` ConfigMap isn't managed.
   - Deleting the controller's Application with cascade would delete the
     CRDs and every runner set.

## How an install works

```
caller (client repo, or the GUI)
  └─ traefik.yml                     component workflow: works out the component's values
       └─ install-component.yml      one job, on the core stack's workflow runner
            ├─ cloud-login           runner identity (CodeBuild role / managed identity) or OIDC
            ├─ kube-context          kubeconfig, plus kubelogin on AKS
            ├─ render-component      wrapper chart + layered values -> the component's CD repo folder
            ├─ crd-apply             the render's CRDs, server-side applied by the workflow (never by Argo CD)
            ├─ cd-commit             commit the folder to the CD repo through a squash-merged PR (Auto-Commit-Squash-Merge)
            ├─ argocd-app-sync       Application applied, wait for Synced at that commit + Healthy
            └─ on failure            previous folder restored, committed, waited for
```

**Rollback covers the workloads, not the CRDs.** Argo CD never applies CRDs,
so neither a sync nor a rollback changes or deletes one. Once a new CRD
version is stored, going back can break the objects that use it. crd-apply
refuses a CRD that drops a version objects are still stored in. A first
install has no previous folder, so a failed first install is left as it is
and reported.

## Layout

| Path | What it is |
|---|---|
| `components/<name>/` | A wrapper chart: the pinned upstream chart as a dependency, vendor defaults, and any extra objects (ExternalSecret, routes) |
| `components/<name>/values.yaml` | Vendor defaults |
| `components/<name>/values-<cloud>.yaml` | AWS, Azure or Google Cloud specifics |
| `components/<name>/values.<environment>.yaml`, `values.<cluster>.yaml` | Yours: your changes to the values |
| `components/<name>/patches/patch.<environment>.yaml`, `patch.<cluster>.yaml` | Yours: Kustomize patches on the render |
| `.github/workflows/install-component.yml` | The reusable install, shared by every component |
| `.github/workflows/<name>.yml` | One per component, called by clients |
| `.github/actions/*` | Composite actions used by install-component |
| `examples/` | Caller workflows for a client repo |

## Values, last wins

1. The upstream chart's own defaults
2. `components/<name>/values.yaml` (ours)
3. `components/<name>/values-<cloud>.yaml` (ours)
4. Your `components/<name>/values.<environment>.yaml`
5. Your `components/<name>/values.<cluster>.yaml`
6. `global.gom.*` and other `--set-string` values from the component workflow

**The file name is the owner.** No suffix, or a `-` suffix, is ours; a `.`
suffix is yours. Patches follow the same rule: `patches/patch.yaml` and
`patch-<cloud>.yaml` are ours, `patch.<environment>.yaml` and
`patch.<cluster>.yaml` yours, applied in that order. A patch file holds
strategic-merge patches (each with apiVersion, kind and metadata.name, plus
metadata.namespace when the render sets one), or a list of Kustomize patch
entries (`- target: {...}` / `patch: |`). Patches cannot change CRDs.

## What the CD repo gets

```
infra/<cluster>/<namespace>/<release>/
  values/                 copies of the values files the render used
  patches/                copies of the patch files applied
  base/rendered.yaml      what Helm rendered, without CRDs
  base/crds.yaml          the CRDs, applied by the workflow, not Argo CD
  base/kustomization.yaml
  overlays/<environment>/kustomization.yaml   base + your patches: Argo CD's path
  create.json             what made it: core-stack ref, chart versions, values, patches, run
```

The whole folder is replaced on every run and checked (the overlay must build)
before it is committed. `create.json` has the same shape as `k8s-helm-deploy`'s
(cluster, namespace, overlay_dir, applications); `k8s-restore-cluster` reads
only `<cluster>/`, never `infra/`, so it leaves the core stack to its own
install. A `Secret` that carries `data` or
`stringData` is refused at render time: secrets come from External Secrets.
An empty Secret, which an operator fills on the cluster, is allowed. An
upstream object the wrapper replaces is listed in the component's
`render-drop.yaml` and left out of the render.

## Before any component, on the cluster

- **Argo CD,** with an AppProject `infra`, and read access to the CD repo:
  installed by Terraform with the cluster
- **External Secrets Operator,** with a `ClusterSecretStore` named
  `cloud-secret-store` (override it with `zoneCert.secretStoreRef`):
  `external-secrets.yml`, first
- **On EKS, the AWS Load Balancer Controller,** before Traefik, because it
  creates the NLB

## Runner identities

| Cloud | Default | Alternative |
|---|---|---|
| AWS | `aws_auth: ambient`: the CodeBuild project's role, optionally assuming `aws_role_arn` (role chaining, 1 hour) | `oidc` on GitHub-hosted runners |
| Azure | `azure_auth: identity`: the Container Apps job's managed identity | `oidc` with a federated credential |

The CD repo is reached with a GitHub App: `cd_app_client_id` and the secret
`cd_app_private_key` (contents and pull requests read and write). Argo CD
reads it with the same App's fields, from the stored `global-cd-repo-secret`.

This stack requires a GitHub App. There is no token option.

## Runner images

The workflows run on four images, built twice a month and pushed to
`ghcr.io/gitopsmanager`: a workflow image and a lean AddHock image, for each
cloud. Clients pin them by digest. See [`images/README.md`](https://github.com/gitopsmanager/runner-images/blob/main/images/README.md)
for what's in each, how versions are bumped, and how to pull them.

## Components

### Traefik (`components/traefik`)

Upstream chart `traefik` **41.6.0** (Traefik v3.7.13), the version the
2026Q3 release ships. Reproduces what `kmtemplate/containous/traefik`
installed:

- **A DaemonSet,** as before, on `sku=general` nodes. Its selector
  (`app.kubernetes.io/name: traefik`, `instance: traefik-kube-system`) matches
  the agent's exactly, so taking it over doesn't hit the immutable selector.
- Release `traefik` in `kube-system`, so the instance label stays
  `traefik-kube-system`
- Ingress class `traefik` (the default); IngressRoutes picked up with
  `kubernetes.io/ingress.class: traefik-internal`
- Entrypoints `web` 80, `websecure` 443, and TCP `postgresql` 5432, `redis`
  6379, `neo4j` 7687 and `sentinel` 26379, all on the Service; `mysql` 3306 as
  an entrypoint only, as before
- **RabbitMQ's 5672, 5671 and 15672 are dropped:** RabbitMQ is being retired
- **The default certificate** is `dns-zone-certs`, synced by an ExternalSecret
  from `/EKSManagerZones/<prefix>-dns-zone-certs` (Secrets Manager) or
  `<prefix>-dns-zone-certs` (Key Vault)
- **The dashboard** is at `<cluster>-kube-system-traefik-web-ui.<zone>` on
  websecure, routed to `api@internal` (no insecure port)
- **The `redirect-to-https` middleware** is kept, because client ingresses
  reference it
- **AWS:** an internal NLB through the AWS Load Balancer Controller, with
  named subnets and the `<cluster>-nlb-sg` frontend group
- **Azure:** an internal LB on a fixed address
  (`azure-load-balancer-ipv4`), which is also the Ingress status endpoint

The chart stops the render when the subnets (AWS) or the address (Azure) are
missing.

**Taking over a cluster the agent installed** hasn't been tried. Check these
first:

- Argo CD only prunes what it tracks, so the agent's leftovers (the
  `traefik-config` ConfigMap, the `traefik-web-ui` Service and Ingress) stay
  until they're removed by hand.
- The frontend security group annotation matches the agent's value, so the
  NLB isn't replaced. A changed value would replace it.

## Pins

Every action is pinned by commit SHA, with the tag in a comment. Tools and
charts are pinned by exact version. Everything chosen here was at least two
weeks old when it was pinned, except the actions' latest releases, which were
checked against their inputs.

| What | Version |
|---|---|
| traefik chart | 41.6.0 (2026Q3) |
| aws-actions/configure-aws-credentials | v6.3.0 |
| azure/login | v3.1.0 |
| azure/setup-kubectl | v5.2.0 (kubectl v1.36.6 by default) |
| azure/use-kubelogin | v1.3 (kubelogin v0.2.20) |
| azure/setup-helm | v5.0.1 (Helm v3.18.6) |
| actions/checkout | v7.0.1 |
| actions/create-github-app-token | v3.3.0 |

## Tested

**Every component, tested locally the same way:** it renders for each cloud
it supports, with no `kind: Secret`, images at the release's versions,
`validate.yaml` failures checked, and the render compared with what kmtemplate
installs today. Differences are listed in each `values.yaml`.

**The workflows:** every `with:` key across all 20 workflows and 6 actions is
a declared input, every required input and secret is supplied, every
`inputs.x` a workflow or action references is declared, and every `needs`
names a job (checked by script, 29 Oct 2026, after `core-stack.yml` was
regenerated).

**The restructure, webhooks and render checks (29 Oct 2026, Helm 3.18.6,
kustomize 5.8.1):**
- **`render.sh` end to end** on external-secrets (both clouds, Pod Identity
  and IRSA), argo-cd (both clouds, ExternalSecrets on and off),
  aws-load-balancer-controller and eck-operator (both clouds), and every
  other component: each renders, and each output builds with kustomize. The
  kept output is byte-identical to `helm template`'s.
- **`filter.py` and `render.sh`:** `python3
  .github/actions/render-component/test_filter.py` (empty Secrets pass, any
  `data`/`stringData` fails, `render-drop.yaml`, `set_base64_values`).
- **ECK with the webhook on** matches kmcore's `eck_operator.yaml` object for
  object, except the Helm labels and the sku placement.
- **The LBC render** has the CA in all nine webhooks' caBundle, no Secret, no
  private key and nothing of cert-manager's; each `validate.yaml` failure
  checked.
- **`argocd-app-sync`'s Application** with and without `ignore_differences`,
  against a stub kubectl.

**Traefik and the shared actions in detail (28 Oct 2026, Helm 3.18.6,
kustomize 5.8.1):**
- **The Traefik chart, for both clouds:** the objects rendered, the
  annotations, the ports, the ExternalSecret keys, the dashboard host, no
  Secrets.
- **The chart's own checks:** a missing subnet list, a missing address and an
  unknown cloud each stop the render with a clear message.
- **`render.sh` end to end:** values layered in order (client and cluster
  files win), a comma-separated subnet list kept intact, and output that
  builds with kustomize.
- **Every `with:` key passed to a local action or reusable workflow** is a
  declared input, and every required input is supplied.

**Not tested:**
- Anything in GitHub Actions.
- The commit, rollback, cloud login, kubeconfig and Argo CD sync steps.
- Calling `./.github/workflows/install-component.yml` from `traefik.yml` when
  `traefik.yml` is itself called from another repo. GitHub resolves `./`
  against the calling workflow's own commit, as far as I know; confirm on the
  first run.
- ESO reading JSON properties from Key Vault in the clients' setup.
- The Pod Identity → `EKSManagerAgentRole` hop for External Secrets.
- External Secrets taking over the `repo-secret` Terraform wrote, and merging
  into its `argocd-secret`.
- Argo CD honouring the `ignoreDifferences` for the injected caBundles and
  the operator-filled Secrets (no drift, and a sync leaves them alone).
- The LBC webhook serving with the Terraform certificate.

## Still to do

- Renovate config for the chart and action pins
- **Timeouts, to iterate on after the first runs.** install-component's job
  timeout is 45 minutes, but a component's sync wait plus its rollback wait
  can be longer: eck-stack waits up to 2400 s for the sync and again for the
  rollback. Recorded, not changed.
