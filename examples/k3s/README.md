<!-- Copyright (c) 2026 GitOps Manager, S.L. SPDX-License-Identifier: Apache-2.0 -->
# The core stack on a local k3s cluster

Try the whole core stack on your own PC, with no cloud account. k3s runs in
one podman container and stands in for an EKS, AKS or GKE cluster. The same
`install-core-stack` workflow that installs a real cluster installs this one,
through a runner that also runs on your PC.

This is a test cluster. It is not a way to run anything you depend on:

- The certificate comes from a certificate authority that exists only on
  your PC ([mkcert](https://github.com/FiloSottile/mkcert)). Your own
  browser accepts it; no other PC does.
- Every user who signs in to Headlamp through your Entra application is a
  cluster admin.
- The "cloud secret store" is a namespace in the cluster itself.

## What you need

**Accounts**

- A GitHub account or organization holding two repos, both in the same
  account: your copy of this repo (the workflows run there) and an empty CD
  repo (the stack's rendered files are committed there). You need admin
  rights on both.
- For Headlamp sign-in: a Microsoft Entra tenant in which you may create
  applications. No Azure subscription is needed. Without one, pass
  `--skip-headlamp` and leave Headlamp out.

**On the PC**

| Tool | Notes |
|---|---|
| podman | A **rootful** machine: `podman machine set --rootful` |
| kubectl, helm | |
| terraform | 1.11 or newer |
| gh | Signed in: `gh auth login` |
| python3 | 3.11 or newer |
| mkcert | Makes the certificate. See [The certificate](#the-certificate) |
| openssl | Ships with Git for Windows. Only used to create the GitHub App |
| Azure CLI | Signed in to the tenant: `az login --allow-no-subscriptions`. Not needed with `--skip-headlamp` |

On Windows run everything from **Git Bash**, and write paths with forward
slashes (`c:/git/...`). Bash removes backslashes.

**Check the PC, or let a script set it up**

One script for each kind of PC checks everything in the table above,
podman, the two sign-ins, the ports, and that the identity bootstrap is
checked out next to this repo. Run plainly it changes nothing and prints the
command for each thing that is missing:

| PC | Check | Install what is missing |
|---|---|---|
| Windows (PowerShell) | `.\prereqs.ps1` | `.\prereqs.ps1 -Install` (winget) |
| macOS | `bash prereqs-macos.sh` | `bash prereqs-macos.sh --install` (Homebrew) |
| Linux with apt (Ubuntu, Debian) | `bash prereqs-linux.sh` | `bash prereqs-linux.sh --install` (apt-get, with sudo) |

With the install option it installs the missing tools, clones
[gitopsmanager-identity-bootstrap](https://github.com/gitopsmanager/gitopsmanager-identity-bootstrap)
next to this repo, and on Windows and macOS makes podman's machine when there
is none and starts it when it is stopped. Add `-SkipHeadlamp` or
`--skip-headlamp` to leave out the Azure CLI and the identity bootstrap. Each
can be run again at any time: what is already there is left alone.

If PowerShell refuses to run scripts:
`powershell -ExecutionPolicy Bypass -File .\prereqs.ps1`.

No script can do these for you:

- the restart Windows asks for when it installs WSL 2. Run the script again
  after it.
- the sign-ins, each in a browser: `gh auth login`, and
  `az login --allow-no-subscriptions`
- on Windows, giving podman more memory (see **Memory and disk** below)

**podman, the first time**

podman runs containers inside a small Linux machine of its own. If you have
never used it on this PC:

| Step | Command |
|---|---|
| Install it, Windows | `winget install RedHat.Podman` |
| Install it, macOS | `brew install podman` |
| Install it, Linux | Your distribution's package. There is no machine on Linux: skip the next three rows. Rootful podman there means running the setup as root |
| Make the machine, once | `podman machine init` |
| Make it rootful, once | `podman machine set --rootful` |
| Start it, after every reboot | `podman machine start` |
| Check it | `podman info --format '{{.Host.Security.Rootless}}'` prints `false` |

On Windows the machine runs in WSL 2, which `podman machine init` offers to
install if it is missing; that needs one restart of the PC.

**What the setup checks before it makes anything**

It stops with a list, and changes nothing, when any of these is wrong:

- a tool is missing from the PATH, or terraform is older than 1.11
- podman does not answer, is rootless, has under 8 GB of memory or under
  15 GB of disk left
- port 80, 443 or 6443 on the PC is already in use by something other than
  this cluster
- `gh` is not signed in, or cannot see one of the two repos
- the image cache's registry is not running, or is empty (step 2)

**Memory and disk**

| | Memory for podman's machine | Disk |
|---|---|---|
| Whole stack, with the Elastic stack | 16 GB | about 30 GB |
| Without it (`"install_eck": false`) | 8 GB | about 15 GB |

On Windows the machine gets half the PC's memory unless you say otherwise.
Copy [`wslconfig.example`](wslconfig.example) to `%UserProfile%\.wslconfig`
and restart WSL, as that file describes.

The first install downloads several GB of container images. On a slow
connection that is the longest part.

## Steps

### 1. The stack file

In your copy of this repo, copy
[`stacks/example-k3s.json`](../../stacks/example-k3s.json) to
`stacks/k3s-local.json` and set `cd_repo` to your CD repo. Leave
`cd_app_client_id` for step 4. Commit and push.

### 2. Fill the image cache

The cluster takes its images from a registry container on this PC,
`gom-registry`, and the example app's image is loaded into it. Fill it before
the setup; the setup stops if it is not running or is empty.

```bash
bash examples/k3s/image-cache.sh fill --release 2026Q3
```

It pulls each image of the release and pushes it into the registry: several
GB, so on a slow connection this is the longest part of all. Run it again at
any time; images already there are skipped. Let it finish before you start
the setup or an install. See [The image cache](#the-image-cache).

### 3. Run the setup

From a checkout of your copy of this repo:

```bash
bash examples/k3s/setup.sh \
  --core-stack-repo client/client-core-stack \
  --cd-repo client/client-cd \
  --org client
```

Leave `--org` out when the repos are in your own account. `--help` lists the
other options.

For Headlamp sign-in the setup runs `create-headlamp-app.sh` from the
identity bootstrap. Check out
[gitopsmanager-identity-bootstrap](https://github.com/gitopsmanager/gitopsmanager-identity-bootstrap)
next to this repo first (the prerequisite script does it), or name the script
with `--identity-bootstrap`.

The setup checks everything before it makes anything. Then it:

1. Starts k3s and writes its kubeconfig to `~/.gom-k3s/kubeconfig`.
2. Creates the GitHub App the workflows write your CD repo with. This is the
   one part that needs you: it says what the two browser pages will ask, you
   press Enter, click **Create GitHub App**, then install the App on your
   **CD repo only**.
3. Creates two Entra applications, `headlamp` and
   `gitopsmanager-headlamp-patch-url`, and restarts k3s so its API server
   accepts their sign-in.
4. Makes a certificate for `*.k3s.localhost` with mkcert and adds mkcert's
   certificate authority to your PC's trusted list. Your PC may ask you to
   confirm, or for your password. See [The certificate](#the-certificate).
5. Installs Argo CD with Terraform.
6. Registers a runner, `k3s-local-runner`, on your core-stack repo and starts
   it.

It takes about five minutes. It does not install the stack: step 5 does.

**Run it again at any time.** Each step looks at what is there first and
keeps what is already done: the cluster, the GitHub App, the Entra
applications, the certificate, Argo CD, the runner. A run that stopped part
way is finished by running it again with the same options. To start from
nothing instead, [remove it](#removing-it) first.

### 4. The App's two lines

The setup prints two lines for the stack file, for example:

```json
"cd_app_client_id": "Iv23liXXXXXXXXXXXXXX",
"cd_app_key_secret": "CD_APP_PRIVATE_KEY_LOCAL"
```

Put them in `stacks/k3s-local.json`, commit and push.

### 5. Install the stack

```bash
gh workflow run install-core-stack.yml --repo client/client-core-stack -f cluster=k3s-local
```

Or use Actions -> install-core-stack -> Run workflow. It installs the
components one after another, each through a pull request to your CD repo
that Argo CD then syncs. Allow 15 minutes, and 30 or more on a slow
connection: the Elastic stack's images are large.

**The example app.** With `"install_example_app": true` in the stack file
(the example file has it), the install ends by building and deploying
[python-hello](https://github.com/gitopsmanager/python-hello), and only when
every component before it installed. It is the path an app of your own
takes: the image is built on a GitHub-hosted runner and kept as a file, the
local runner loads it into `gom-registry`, and the normal deploy workflow
writes the manifests to your CD repo for Argo CD to sync. It then answers at
`https://k3s-local-python-hello-python-hello.k3s.localhost`.

Its image goes into `gom-registry`, the image cache. The deploy signs in to
Argo CD with the admin password, which it reads from the cluster's own secret
store (the Secret `k3s-local-argocd-admin-secret` in `gom-local-secrets`). No
copy of the password is kept on GitHub.

### 6. Open it

The install run ends with these addresses in its summary: open the run on
GitHub and scroll to **Addresses**. The table there is read from the cluster,
so it lists what was installed, and an app of your own once it has a route.

| What | Address |
|---|---|
| Example app | https://k3s-local-python-hello-python-hello.k3s.localhost |
| Headlamp | https://k3s-local-headlamp-headlamp.k3s.localhost |
| Argo CD | https://k3s-local-argocd-argocd-web-ui.k3s.localhost |
| Argo Workflows | https://k3s-local-argo-argo-web-ui.k3s.localhost |
| Kibana | https://k3s-local-eck-kibana-web-ui.k3s.localhost |
| RedisInsight | https://k3s-local-redis-redisinsights.k3s.localhost |
| Traefik dashboard | https://k3s-local-kube-system-traefik-web-ui.k3s.localhost/dashboard/ |

Names ending in `.localhost` reach your own PC with no DNS or hosts file
entry. A browser that was open during the setup has to be restarted before
it accepts the certificate.

- **Headlamp:** sign in with your Entra account.
- **Argo CD:** the user is `admin`. For the password, run this in
  `examples/k3s/terraform` and then run the `kubectl` command it prints:

  ```bash
  terraform output -raw argocd_admin_password_command
  ```

- **Kibana:** the user is `elastic`:

  ```bash
  kubectl --kubeconfig ~/.gom-k3s/kubeconfig -n eck get secret \
    elasticsearch-quickstart-es-elastic-user -o go-template='{{.data.elastic | base64decode}}'
  ```

To use `kubectl` yourself: `export KUBECONFIG=~/.gom-k3s/kubeconfig`.

## The certificate

A real cluster gets its certificate from Let's Encrypt. Let's Encrypt cannot
give one for a name that exists only on your PC, so here
[mkcert](https://github.com/FiloSottile/mkcert) does the same job locally:

- The first time mkcert runs on a PC it makes a certificate authority for
  that PC alone. `mkcert -CAROOT` prints the folder it is kept in.
- The setup runs `mkcert -install`, which adds that authority to the PC's
  trusted list, and then has mkcert sign a certificate for `*.k3s.localhost`.
  Chrome, Edge and Safari accept it with no warning.
- The cluster is given the certificate, its key and the authority's
  certificate. The authority's private key never leaves the folder above.

Install mkcert before the setup, in whichever way suits your PC:

| | |
|---|---|
| Windows | `winget install FiloSottile.mkcert` or `choco install mkcert` |
| macOS | `brew install mkcert` |
| Linux | Your distribution's package, or the binary from mkcert's releases page. Also install `certutil` (the package `libnss3-tools` or `nss-tools`) for Chrome and Firefox |

Things to know:

- **Anyone who holds the authority's private key (`rootCA-key.pem`) can make
  a certificate your PC trusts for any site.** Never copy it, share it or
  commit it. Each person runs mkcert on their own PC and gets their own
  authority; there is no shared one.
- **Firefox on Windows** keeps its own trusted list, which mkcert does not
  write. Either set `security.enterprise_roots.enabled` to `true` in
  `about:config`, or click through the warning.
- **You would rather not change the trusted list:** pass `--no-trust` to the
  setup. The certificate is made in the same way and the browser warns once at
  each address. `mkcert -install` adds the trust later, with no new setup.
- **A browser on another PC** always warns: it does not know your authority.
- The teardown leaves the authority trusted, because other work on your PC
  may use mkcert too. `teardown.sh --untrust` takes it off the trusted list
  (`mkcert -uninstall`); the next setup adds it again.

## The image cache

Every install and upgrade pulls the stack's images from the public
registries: a few gigabytes each time the cluster is made again, and a run
that fails when one of those registries cannot be reached. The image cache is
a registry container on this PC that k3s asks first.

```bash
# Pull each image of the release with podman and push it into the registry
# gom-registry. Run it again at any time; images already there are skipped.
bash examples/k3s/image-cache.sh fill --release 2026Q3
```

The setup always uses it. It warns when the cache does not hold every image
of the release, with the counts.

- The list is the release's own: `release/<name>/images.txt`, every image the
  components name at their pinned versions (all clouds, so more than k3s
  uses) and the images of the k3s version `setup.sh` starts. For an upgrade
  test, fill once for the release you start from and once for the one you
  upgrade to.
- A list of your own works too: `image-cache.sh record` writes what a running
  cluster holds to `~/.gom-k3s/images.txt`, and `fill` without `--release`
  reads it. More images can be named after `fill`; they are added to it.
- Nothing in the stack changes. Image names, tags and pull policies stay as
  they are; a pod whose pull policy is `Always` asks the cache.
- An image the cache does not have is pulled from its own registry as usual.
- `image-cache.sh status --release 2026Q3` shows what the list has and what
  the registry is missing.
- An image with a moving tag (`latest`, or no tag) is served as it was when
  it was cached. `image-cache.sh fill --refresh` pulls everything again.
- The teardown leaves the cache, so the next cluster starts with it.
  `image-cache.sh remove` deletes it.
- The cluster asks the cache only for the registries it held images from
  when the setup ran. After filling images from a registry that is new to
  the cache, make the cluster again.

## After a reboot

Nothing starts by itself. Start the pieces again:

```bash
podman machine start
podman start gom-registry k3s
podman start gom-runner
```

The runner goes last: it shares the k3s container's network, which is how a
deploy reaches Argo CD at its `.localhost` address. If you ever restart
`k3s` alone, restart the runner after it: `podman restart gom-runner`.

The cluster keeps its state. Give it a few minutes to settle.

## Removing it

```bash
bash examples/k3s/teardown.sh --core-stack-repo client/client-core-stack
```

This removes the containers, the cluster's volume, the runner's
registration, the Terraform state and the kubeconfig. It leaves these, and
lists them when it ends:

- **The image cache** and the podman network it is on.
- **mkcert's certificate authority**, still trusted on your PC. Pass
  `--untrust` to take it off the trusted list.
- **`infra/k3s-local` in your CD repo.** Remove the folder and commit before
  you set up again, or the next install finds the old files.
- **The GitHub App.** Its private key was only in the cluster, so after a
  teardown the App is unusable: delete it on GitHub and let the next setup
  create it again. To keep it instead, pass `--save-app-secret <file>` to the
  teardown and `--app-secret-file <file>` to the next setup. That file holds
  the App's private key. Keep it out of any repo and delete it once used.
- **The two Entra applications.** Their client secrets were only in the
  cluster too. Pass `--renew-headlamp` to the next setup: it reuses the two
  applications and mints new secrets. If real clusters sign in with the same
  two applications, that stops their Headlamp sign-in until each has its
  Headlamp installed again, so use a separate tenant for testing, or keep
  the secrets in a cloud store as well.

## Behind a corporate firewall

Many company networks open HTTPS traffic and sign it again with the company's
own certificate. Your PC trusts that certificate. podman's machine does not:
it is a small Linux machine with its own trusted list, so every image pull
fails with a certificate error.

Give the machine the company's root certificate (ask your IT team for the
file; `company.crt` here), then refresh its list:

```bash
podman machine ssh "sudo tee /etc/pki/ca-trust/source/anchors/company.crt" < company.crt
podman machine ssh "sudo update-ca-trust"
```

If the company also uses a proxy, set `HTTPS_PROXY` and `HTTP_PROXY` in the
shell before `podman machine start`; podman passes them to the machine.

This has not been tested, and it may not be the only problem. The runner
container reaches GitHub from inside podman and has its own trusted list, and
a firewall may block a registry outright. If you can, use a PC outside the
company network.

## When something goes wrong

**One component's job fails.** Fix the cause, then on the run's page choose
**Re-run failed jobs**. The jobs that passed are not run again.

**A job fails with "Failed to load target state ... i/o timeout".** Argo CD's
repo server was not answering when the job needed it, which happens when the
PC or its connection is struggling. Wait until `kubectl -n argocd get pods`
shows it running, then re-run the failed job.

**The Elastic stack seems stuck with pods in `Init`.** It is downloading the
Elasticsearch image. Filebeat and Metricbeat restart with errors until
Elasticsearch is up, then settle by themselves.

**A chart download fails ("failed to fetch ... 618" or similar).** A transient
network failure. Re-run the failed job.

**The runner shows offline.** Start it: `podman start gom-runner`. Its log is
`podman logs gom-runner`.

**Headlamp signs you in and returns you to the sign-in page.** The cluster
refused the token. Look for the reason in `podman logs k3s`, in the lines
mentioning `oidc` or `authentication`.

**The browser warns about the certificate.** Restart the browser first. If it
still warns, run `mkcert -install` and read what it prints; on Linux it needs
`certutil`. Firefox on Windows needs the setting described under
[The certificate](#the-certificate).

**`setup.sh` says a container or volume already exists.** Run the teardown
first. The setup always starts from nothing.

## What is different from a real cluster

- **The cloud is `aws` in name only.** The runner has `GOM_LOCAL_CLUSTER=true`,
  so no workflow signs in to a cloud, and the charts are rendered with
  `global.gom.local=true`.
- **Secrets** come from the namespace `gom-local-secrets` through the
  External Secrets Operator's Kubernetes provider, where a real cluster reads
  Secrets Manager, Key Vault or Secret Manager.
- **DNS:** external-dns runs with its in-memory provider and writes no
  records.
- **Not installed:** the AWS load balancer controller and the GitHub Actions
  runner controller (ARC). The cluster autoscaler is installed with no
  replicas.
- **Sizes:** the Elastic stack uses small local sizes (one master and two
  data nodes, 2 GB and 5 GB disks). k3s's local storage does not enforce a
  disk's size.
- **Versions:** the stack installs the versions pinned in this release, which
  was tested on k3s v1.36.6.
