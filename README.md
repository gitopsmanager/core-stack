<!-- Copyright (c) 2026 GitOps Manager, S.L. SPDX-License-Identifier: Apache-2.0 -->
# core-stack

Open source under the [Apache License 2.0](LICENSE). Copyright GitOps
Manager, S.L.

**A consistent, production-ready, multi-cloud and/or on-prem Kubernetes platform,
built in under a day.**

## What is the core stack

The core stack is what a cluster needs before your applications can run on
it: global CI/CD across clouds (Argo CD), ingress and DNS (Traefik,
external-dns), monitoring of CPU, memory and logs (Elasticsearch and Kibana
with ECK), secrets from your cloud's store (External Secrets), batch jobs
(Argo Workflows) and a web UI (Headlamp). The same stack runs on EKS, AKS,
GKE and k3s.

**Open source: create.** This repo installs the stack with reusable GitHub
workflows, through Argo CD, from a Git repo you own. Free, Apache 2.0.

**SaaS: day 2, and much more.** A GitOps Manager subscription runs the same
workflows and takes on what comes after the install, without an expensive
additional hire: tested upgrades three times a year, cluster and Kubernetes
upgrades, node pools, namespaces and secrets, self-hosted build runners with
Docker BuildKit / Docker Bake, monitoring, and a GUI for all of it.

| | EKS | AKS | GKE | k3s | On-prem |
|---|:---:|:---:|:---:|:---:|:---:|
| **Free:** install the core stack through Argo CD (this repo) | ✅ | ✅ | ✅ | ✅ | ✅ |
| **Subscription:** auto sync of tested updates and upgrades three times a year, day-2 operations, cluster monitoring and the GUI | ✅ | ✅ | ✅ | | |
| **Status** | alpha | alpha | alpha | beta | not tested yet |

On-prem is a cluster running in your own private data center, air-gapped or
not, with a runner beside it: the same `local` mode the k3s example uses. An
air-gapped data center also needs GitHub Enterprise Server running locally
and the images downloaded beforehand: that is possible with changes, and not
yet tested.

## What's free, and what a subscription adds

### Free

| What | What it does | Licence |
|---|---|---|
| **core-stack** (this repo, a public snapshot) | What is installed on every cluster, through Argo CD: Argo CD itself for CI/CD deployment across AWS, Azure and Google Cloud; Argo Workflows for batch jobs; logs, CPU and memory metrics with ECK (Elasticsearch and Kibana); ingress with Traefik and external-dns; Headlamp, the Kubernetes web UI. Here as the components and their workflows, `core-stack.yml`, `install-component.yml` and the actions. | Apache 2.0 |
| **The bootstrap repos** ([`eksmanager-bootstrap`](https://github.com/gitopsmanager/eksmanager-bootstrap), [`aksmanager-bootstrap`](https://github.com/gitopsmanager/aksmanager-bootstrap), [`gkemanager-bootstrap`](https://github.com/gitopsmanager/gkemanager-bootstrap)) | Setup and workflows to create clusters, pod / workload identities, the VPC / VNet with NAT, DNS zones (Route 53 / Azure DNS), Let's Encrypt certificates, and the secrets store (Secrets Manager / Key Vault). Use it as it is, modify it, or bring your own IaC. **Coming:** the full public reference architecture, so the whole stack can be stood up without the SaaS, and the rest of Google Cloud's bootstrap (the GKE create is in `gkemanager-bootstrap`). | Apache 2.0 |
| **[runner-images](https://github.com/gitopsmanager/runner-images)** | The images the self-hosted runners use for the workflows. | Apache 2.0 |
| **The CI/CD GitHub actions** (e.g. [`multicloud-build-action`](https://github.com/gitopsmanager/multicloud-build-action)) | The build and deploy actions an application's own workflow calls. | MIT |

### SaaS: with a subscription

| What | What it does | Licence |
|---|---|---|
| **The GUI** | Create clusters easily. Upgrade Kubernetes versions and the core stack, with CRDs backed up and restored. Manage namespaces, secrets, node pools, and the self-hosted runners that build and deploy with Docker BuildKit / Docker Bake. Orchestrate and monitor the workflows. | SaaS: use during the subscription. On AWS, subscribe on the [AWS Marketplace](https://aws.amazon.com/marketplace/pp/prodview-ne3pafhkcikaq): the listing is public, and you sign in to your AWS account to buy. For Azure and Google Cloud, see [gitopsmanager.io](https://gitopsmanager.io) |
| **The subscription's workflows** | Synced into your private repos: **auto sync** of tested updates and upgrades three times a year (February, June, October), day-2 operations, and the cluster monitor's workflows and modules. | PolyForm Internal Use 1.0.0: you keep using what you received after a subscription ends, but may not redistribute it. New releases stop then: you update the pinned release and test it yourself ([docs/upgrading.md](docs/upgrading.md)) |
| **The cluster-monitor image** | The image the cluster monitor runs. | Its own licence: use only during the subscription |

**Pinned releases, three times a year.** Every chart, image and action in
the stack is pinned to an exact version. Keeping those pins current is the
subscription's service: in February, June and October GitOps Manager
publishes a release with the new pins, tested together, with release notes
and the breaking changes called out, and syncs it into your repos. Without a
subscription you move the pins and test them yourself
([docs/upgrading.md](docs/upgrading.md)).

Copyright GitOps Manager, S.L. Apache 2.0 rather than MIT for the open-source
stack, mainly for its explicit patent grant, and because it requires changes
to be marked. Every file carries its licence as an SPDX header, and only
Apache-2.0 files are published to the public repos.

> **Beta on k3s, alpha on the clouds.** These workflows are new. They are
> built from the GitOps Manager agent, which installs and upgrades the same
> stack on AWS and Azure today. k3s is tested and working end to end, the
> example app's build and deploy included; the cloud paths have not been run
> end to end yet. What has been tested locally is listed under
> [Tested](#tested).

## Installing a cluster

Three things, in this order: your two repos, the cluster, then the stack.

### Your two repos

Every install, on any cloud or on k3s, uses two private repos of your own, in
the same GitHub account or organization. The commands use
`<your-org>/core-stack` and `<your-org>/continuous-deployment`: put your
GitHub organization, or your own user name, in place of `<your-org>`.

**For k3s, skip this:** the script in [k3s, on your own PC](#k3s-on-your-own-pc)
makes both for you.

1. **A private copy of this repo.** The workflows run in your copy, and your
   cluster's stack file lives in it. On GitHub, create a new private, empty
   repo ([this link](https://github.com/new?name=core-stack&visibility=private)
   fills in the name and Private; choose your organization under **Owner**),
   then:

   ```bash
   git clone https://github.com/gitopsmanager/core-stack.git
   cd core-stack
   git remote set-url origin https://github.com/<your-org>/core-stack.git
   git push -u origin main --follow-tags
   ```

2. **A CD repo.** The stack's rendered files are committed there, and Argo CD
   reads them from it. On GitHub, a new private repo
   ([this link](https://github.com/new?name=continuous-deployment&visibility=private)),
   with **Add a README file** ticked.

### Pick where the cluster runs

| Where | Build the cluster with |
|---|---|
| k3s, on your own PC | [The steps below](#k3s-on-your-own-pc). No cloud account |
| AWS (EKS) | [eksmanager-bootstrap](https://github.com/gitopsmanager/eksmanager-bootstrap#readme) |
| Azure (AKS) | [aksmanager-bootstrap](https://github.com/gitopsmanager/aksmanager-bootstrap#readme) |
| Google Cloud (GKE) | [gkemanager-bootstrap](https://github.com/gitopsmanager/gkemanager-bootstrap#readme) |

Everything that makes a cloud cluster is in that cloud's bootstrap repo. k3s
has no bootstrap repo: its setup is here, in [`examples/k3s`](examples/k3s).

### k3s, on your own PC

No cloud account, and no GitHub sign-in or token is given to the setup. You
approve two things yourself in the browser: a GitHub App that can write to
your CD repo and nothing else, and a runner on your copy of this repo. The
full instructions are in [examples/k3s/README.md](examples/k3s/README.md).

#### Get ready: one script

One script gets the PC ready, makes your two repos and writes the stack
file. A new PC needs nothing first. Run it in the folder your clones live in.

**Windows**, in PowerShell:

```powershell
irm https://raw.githubusercontent.com/gitopsmanager/core-stack/main/examples/k3s/prereqs.ps1 -OutFile prereqs.ps1
powershell -ExecutionPolicy Bypass -File .\prereqs.ps1 -Install
```

**macOS**, in Terminal ([Homebrew](https://brew.sh) must be installed first):

```bash
curl -fsSLO https://raw.githubusercontent.com/gitopsmanager/core-stack/main/examples/k3s/prereqs-macos.sh
bash prereqs-macos.sh --install
```

**Linux with apt** (Ubuntu, Debian):

```bash
curl -fsSLO https://raw.githubusercontent.com/gitopsmanager/core-stack/main/examples/k3s/prereqs-linux.sh
sudo bash prereqs-linux.sh --install
```

The first line saves the script, so you can read it before you run it. It
installs the tools and podman, then asks for your GitHub organization and
the names of your two repos, opens GitHub's page to create each one that is
not there yet (you press **Create**), clones your copy, asks whether you
have a Microsoft Entra tenant for Headlamp's sign-in, and writes the stack
file. It is given no GitHub sign-in: git asks you for its own, and the script
says why first. On Windows it installs WSL 2 first when that is missing, and
stops for a restart: run the second line again afterwards. What it does, step
by step, is in [examples/k3s/README.md](examples/k3s/README.md#one-script).

When it ends with **Everything the setup needs is here**, it prints four
commands: one `cd` into your copy and three git commands that commit the
stack file. Run them in Bash (Git Bash on Windows), and stay in that folder
for the install.

#### Install

In Bash (Git Bash on Windows), from the top folder of your copy.

1. **[Fill the image cache](examples/k3s/README.md#2-fill-the-image-cache).**
   Several GB; let it finish before the next step.

   ```bash
   bash examples/k3s/image-cache.sh fill --release 2026Q3
   ```

2. **[Run the setup](examples/k3s/README.md#3-run-the-setup).** It works out
   your two repos from the clone and the stack file and shows them, starts
   k3s in one podman container, installs Argo CD and starts a runner. On
   Linux, with `sudo`.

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

   Nothing is copied to GitHub afterwards: the App and its private key stay
   in the cluster on your PC, where the workflows read them.

3. **[Install the stack](examples/k3s/README.md#4-install-the-stack).** It
   installs every component, then the example app.

   On GitHub, in your copy of this repo: **Actions** -> **install-core-stack**
   -> **Run workflow**, and type the cluster's name:

   ```
   k3s-local
   ```

4. **[Open it](examples/k3s/README.md#5-open-it).** The run's summary starts
   with the addresses, then one line per component with a link to its log.
   The example app:

   ```
   https://k3s-local-python-hello-python-hello.k3s.localhost
   ```

Behind a corporate firewall podman may not be able to pull images. See
[Behind a corporate firewall](examples/k3s/README.md#behind-a-corporate-firewall).
To make the repos and the stack file by hand instead of with the script, see
[Your two repos](examples/k3s/README.md#your-two-repos) and
[The stack file](examples/k3s/README.md#1-the-stack-file).

### AWS, Azure and Google Cloud

The stack installs on a cluster that exists. With [your two repos](#your-two-repos)
made, build the cluster with its cloud's bootstrap repo from the table above,
following that repo's README.

Then come back here: put the cluster's settings in `stacks/<cluster>.json`
in your copy (see [`stacks/README.md`](stacks/README.md) and the examples)
and run **install-core-stack** with the cluster's name, and `cloud` set to
the cluster's cloud: every job of the run is then on that cloud's runner
(`gom-gcp-long` on Google Cloud; the name is fixed).

The install needs a runner that can reach the cluster, and on a cloud that
means a runner inside the cluster's network. The bootstrap repos are where
you get one, with the cluster:

- **Google Cloud:** [`gkemanager-bootstrap`](https://github.com/gitopsmanager/gkemanager-bootstrap)
  can make everything from nothing, as a try-out: one network, a NAT, a DNS
  resolver, and one always-on runner (a Cloud Run worker pool instance,
  labels `gom-gcp-long` and `gom-gcp-adhoc`) that creates the cluster,
  installs this stack and deploys the example app. Its README is the
  walkthrough. It needs a GitHub organization (the runner registers on the
  organization, as a GitHub App) and some form of VPN into the network to
  open what the cluster serves. Not yet run end to end.
- **AWS and Azure:** the same shape is planned (a CodeBuild runner on AWS, a
  Container Apps job on Azure) and not built yet. Until then, bring a
  self-hosted runner of your own in the cluster's network, registered with
  the label `gom-aws-long` or `gom-azure-long`: the name is fixed.

That one runner is the whole of it: one job at a time, a slow start, and one
broad identity. Runners that scale, and identities split by task, are part of
the subscription. The two scripts the runner runs are here, under
[`terraform/runners-scripts`](terraform/runners-scripts): `register.sh`
registers a one-job runner as the GitHub App, and `run-runner.sh` runs that
one job and exits.

On a cloud cluster, signing in to Headlamp gives no access until you bind
your Entra users or groups to a Kubernetes role. On k3s every signed-in user
is a cluster admin, for a test cluster only.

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
| arc-runner-sets (the deploy set; the build set, which builds images on the cluster, is a paid feature) | arc-&lt;org&gt; | 0.14.2 (OCI), two aliases | runner `latest` (not pinned) |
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

**ECK is never rolled back.** Elasticsearch cannot go back a version, and an
operator change has already moved the CRDs. When the sync or the health
check of `eck-operator` or `eck-stack` fails, what was committed stays, the
run fails, and the problem is fixed forward.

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

Sizes under `resources.requests` and `resources.limits` are written in the
form Kubernetes saves (`1000m` becomes `"1"`, `1024Mi` becomes `1Gi`). The
amount is the same. Without this, an operator that re-saves its own custom
resource changes the spelling on the cluster, and Argo CD, which compares
those fields as text, reports the app OutOfSync for ever. Each rewrite is
logged in the render step.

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
reads it with the same App's fields, from the stored `global-cd-repo-secret`
(`/EKSManager/global-cd-repo-secret` on AWS, `gkemanager-global-cd-repo-secret`
on Google Cloud).
When neither is passed and the runner says which cloud it is in (`GOM_CLOUD`:
`gcp`, `aws` or `azure`), the workflows read the App from that same stored
secret, as the runner's own identity, and no key is kept on GitHub.

This stack requires a GitHub App. There is no token option.

## Runner images

The workflows run on four images, built twice a month and pushed to
`ghcr.io/gitopsmanager`: a workflow image and a lean AddHock image, for each
cloud. Clients pin them by digest. See [`images/README.md`](https://github.com/gitopsmanager/runner-images/blob/main/images/README.md)
for what's in each, how versions are bumped, and how to pull them.

## Components

### Traefik (`components/traefik`)

Upstream chart `traefik` **41.6.0** (Traefik v3.7.13), the version the
2026Q3 release ships. Reproduces what the GitOps Manager agent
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
  from `/EKSManagerZones/<prefix>-dns-zone-certs` (AWS Secrets Manager),
  `<prefix>-dns-zone-certs` (Key Vault) or
  `gkemanagerzones-<prefix>-dns-zone-certs` (Google Secret Manager)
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

**On k3s, on GitHub Actions, end to end:**
- The setup from nothing on a Windows PC (`prereqs.ps1`, then `setup.sh`), on
  two PCs.
- `install-core-stack` for the whole stack: every component rendered,
  committed to the CD repo and synced by Argo CD, with the addresses served
  over HTTPS.
- The example app: built, pushed to the local registry and deployed through
  the CD repo.
- An upgrade of the stack from one release to the next.

**For every cloud, locally only:**
- Each component renders for each cloud it supports, with no `kind: Secret`
  and images at the release's versions. Each chart's own checks
  (`validate.yaml`) stop a render with a clear message when a setting is
  missing or wrong.
- Each render was compared with what the GitOps Manager agent installs today.
  The differences are listed in each component's `values.yaml`.
- Every `with:` key across the workflows and actions is a declared input,
  every required input and secret is supplied, and every `needs` names a job.

**Not yet run on AWS, Azure or Google Cloud:**
- The workflows as a whole: cloud login, kubeconfig, the commit to the CD
  repo, the Argo CD sync and the rollback.
- External Secrets reading from Secrets Manager (through Pod Identity), Key
  Vault and Secret Manager, and taking over the Argo CD repo secret the
  bootstrap wrote.
- Argo CD leaving alone the certificates the operators write on the cluster
  (the `ignoreDifferences` for injected caBundles and operator-filled
  Secrets).
- The AWS Load Balancer Controller's webhook serving with the bootstrap's
  certificate.
- The node pool operators (ACK, Azure Service Operator, Config Connector).
- ARC runner sets.
