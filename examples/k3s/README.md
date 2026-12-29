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

## Your two repos

Everything below is run from a clone of **your own copy** of this repo, so
make the two repos first. Both go in the same GitHub account or organization,
and you need admin rights on both.

The prerequisites script for your system makes both for you, and gets the PC
ready: see [One script](#one-script). To make them by hand instead:

**1. A private copy of this repo, cloned to your PC.** The workflows run
there, and the runner on your PC is registered on it. On GitHub, create a new
**private**, empty repo (no README): `<your-org>/core-stack`, where
`<your-org>` is your GitHub organization or your own user name.
[This link](https://github.com/new?name=core-stack&visibility=private) opens
GitHub's page with the name and Private filled in; choose your organization
under **Owner**. Then:

```bash
git clone https://github.com/gitopsmanager/core-stack.git
cd core-stack
git remote set-url origin https://github.com/<your-org>/core-stack.git
git push -u origin main --follow-tags
```

Keep it private. A runner on your own PC takes the jobs of the repo it is
registered on, and on a public repo anyone can open a pull request that
starts one.

**2. A CD repo.** The stack's rendered files are committed there, and Argo CD
reads them from it. On GitHub, create a new **private** repo,
`<your-org>/continuous-deployment`
([this link](https://github.com/new?name=continuous-deployment&visibility=private)),
and tick **Add a README file** so that it has a first commit. Nothing else
goes in it.

A copy is made once. Nothing here brings a copy up to a newer release: with a
subscription the GUI's sync does that, and it leaves your own files (your
stack file) as they are.

### One script

One script for each kind of PC gets the PC ready, makes your two repos and
writes the stack file. A new PC needs nothing first, not even git or a clone.
Run it in the folder your clones live in.

**Windows**, in PowerShell:

```powershell
irm https://raw.githubusercontent.com/gitopsmanager/core-stack/main/examples/k3s/prereqs.ps1 -OutFile prereqs.ps1
powershell -ExecutionPolicy Bypass -File .\prereqs.ps1 -Install
```

**macOS**, in Terminal. [Homebrew](https://brew.sh) must be installed first:

```bash
curl -fsSLO https://raw.githubusercontent.com/gitopsmanager/core-stack/main/examples/k3s/prereqs-macos.sh
bash prereqs-macos.sh --install
```

**Linux with apt** (Ubuntu, Debian). With `sudo`, because k3s needs rootful
podman; git still runs as you:

```bash
curl -fsSLO https://raw.githubusercontent.com/gitopsmanager/core-stack/main/examples/k3s/prereqs-linux.sh
sudo bash prereqs-linux.sh --install
```

The first line saves the script next to you, so you can read it before you
run it. On Windows, `-ExecutionPolicy Bypass` lets this one run start a
script that is not signed; it changes no setting on the PC. What the script
does, in order:

1. **Windows only: WSL 2**, with Windows' Virtual Machine Platform, which
   podman needs. When either is missing it is installed (Windows asks you to
   allow that one step as an administrator) and the script stops. Restart the
   PC and run the second line again.
2. **The tools**: Git, podman, kubectl, helm, terraform, python, mkcert and
   openssl, with winget, Homebrew or apt-get.
3. **podman.** On Windows and macOS its machine is made when there is none
   and started when it is stopped. Everything about the PC is finished before
   GitHub comes into it: while anything above is missing, the script goes no
   further.
4. **Your repos.** It asks for your GitHub organization (or user name), the
   name for your copy (`core-stack`), the name of your CD repo
   (`continuous-deployment`) and the folder to clone into. It then says that
   git is about to look for them on GitHub and why it may ask you to sign in
   (see below), and waits for you. For a repo that does not answer it shows
   what git said and GitHub's create page, with the owner, the name and
   Private filled in, and opens it when you press Enter: you press
   **Create**. Leave **Add a README file** unticked for the copy and tick it
   for the CD repo. `q` stops the script there.
5. **Your copy.** It clones the public repo into `<folder>/core-stack`,
   points that clone at your copy and pushes. A copy that already has files
   is cloned as it is, and the script says which release it holds: it never
   updates one.
6. **Headlamp.** It asks whether you have a Microsoft Entra tenant you
   administer, which Headlamp's sign-in needs. Yes: it installs the Azure
   CLI and checks its sign-in. No: Headlamp is left out, and everything else
   works.
7. **The stack file.** It writes `stacks/k3s-local.json` from the example
   with your CD repo and your answer about Headlamp in it, and tells you the
   three git commands that commit it. A stack file that is already there is
   never changed, and it decides about Headlamp.
8. **The ports**, as below.

**The GitHub sign-in.** The script is given no GitHub sign-in and no token.
Looking for your repos, the clone and the push are git's own, and git asks
you to sign in the first time. On Windows that is a window or the browser
(Git Credential Manager). On macOS and Linux it is the same where a
credential manager is set up; otherwise git asks in the terminal for your
GitHub user name and a personal access token, or you run the script with
`--ssh` to use the SSH key you already have on GitHub. The sign-in is needed
because both repos are private. It belongs to git and stays on the PC; the
script cannot read it. Like git's sign-in on any PC it reaches every repo
your account can; the script runs git only on your two repos and the public
one. "Does not answer" means git on this PC got no answer: the repo is not
there, or git is signed in as an account that cannot see it. The script shows
git's own message.

Give the answers on the command line to be asked nothing:

| | Windows | macOS and Linux |
|---|---|---|
| Organization or user | `-Owner` | `--owner` |
| Name of your copy | `-CoreStackRepo` | `--core-stack-repo` |
| Name of your CD repo | `-CdRepo` | `--cd-repo` |
| Folder to clone into | `-Folder` | `--folder` |
| Cluster name | `-Cluster` | `--cluster` |
| You have an Entra tenant | `-WithHeadlamp` | `--with-headlamp` |
| You have none | `-SkipHeadlamp` | (the default when not asked) |
| git over SSH | | `--ssh` |

Run from a clone (`examples/k3s/prereqs.ps1`, `prereqs-macos.sh` or
`prereqs-linux.sh`), the same script checks the PC and leaves the repos
alone.

The setup is given no GitHub sign-in and no token for these. It reads the
first from the clone it runs in and the second from the stack file, and the
two things that need your say-so on GitHub (a GitHub App, a runner) you
approve yourself in the browser.

## What you need

**Accounts**

- The two repos above.
- For Headlamp sign-in: a Microsoft Entra tenant you administer (Global
  Administrator or Privileged Role Administrator: the setup makes two
  applications and grants one a Microsoft Graph permission). No Azure
  subscription is needed. Without such a tenant, set
  `"install_headlamp": false` in the stack file and Headlamp is left out;
  nothing is then asked of Azure.

**On the PC**

| Tool | Notes |
|---|---|
| podman | A **rootful** machine: `podman machine set --rootful` |
| kubectl, helm | |
| terraform | 1.11 or newer |
| git | Signed in to GitHub well enough to clone and push your copy |
| Python | 3.11 or newer. On Windows the command may be `python` or `py`: the setup finds the one that runs |
| mkcert | Makes the certificate. See [The certificate](#the-certificate) |
| openssl | Ships with Git for Windows. Only used to create the GitHub App |
| Azure CLI | Only for Headlamp. Signed in to the tenant: `az login --allow-no-subscriptions` |

On Windows run everything from **Git Bash**, and write paths with forward
slashes (`c:/git/...`). Bash removes backslashes.

**Check the PC, or let a script set it up**

One script for each kind of PC checks everything in the table above,
podman, the Azure CLI's sign-in and the ports. Run plainly it changes nothing
and prints the command for each thing that is missing:

| PC | Check | Install what is missing |
|---|---|---|
| Windows (PowerShell) | `.\prereqs.ps1` | `.\prereqs.ps1 -Install` (winget) |
| macOS | `bash prereqs-macos.sh` | `bash prereqs-macos.sh --install` (Homebrew) |
| Linux with apt (Ubuntu, Debian) | `sudo bash prereqs-linux.sh` | `sudo bash prereqs-linux.sh --install` (apt-get) |

With the install option it installs the missing tools, and on Windows and
macOS makes podman's machine when there is none and starts it when it is
stopped. Run on its own, as one downloaded file, it also makes your repos and
writes the stack file: see [One script](#one-script). The Azure CLI is only
asked for when the stack file installs Headlamp: all three follow
`"install_headlamp"` in `stacks/k3s-local.json`, and ask when there is no
stack file yet. Each can be run again at any time: what is already there is
left alone.

If PowerShell refuses to run scripts:
`powershell -ExecutionPolicy Bypass -File .\prereqs.ps1`.

On Windows the script looks at WSL 2 and the Virtual Machine Platform first,
and stops when it has just installed them: nothing after that can be finished
before the restart.

No script can do these for you:

- the restart Windows asks for when it installs WSL 2. Run the script again
  after it.
- the Azure CLI's sign-in, in a browser: `az login --allow-no-subscriptions`
  (only for Headlamp). It is the Azure CLI's own, kept by it on the PC, and
  it can do in the tenant whatever your account can; the setup uses it to
  make Headlamp's two applications and nothing else.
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

On Windows the machine runs in WSL 2, and podman does not install it:
without WSL 2, `podman machine init` fails. `.\prereqs.ps1` checks for it,
and `.\prereqs.ps1 -Install` installs it: Windows asks you to allow that one
step as an administrator. By hand, in an administrator PowerShell:
`wsl --install --no-distribution`. Either way it needs one restart of the PC.

**What the setup checks before it makes anything**

It stops with a list, and changes nothing, when any of these is wrong:

- a tool is missing from the PATH, or terraform is older than 1.11
- podman does not answer, is rootless, has under 8 GB of memory or under
  15 GB of disk left
- port 80, 443 or 6443 on the PC is already in use by something other than
  this cluster
- your two repos cannot be worked out: the clone's origin is not a repo of
  yours (or is the public repo itself), the stack file is missing or still
  has the example's `cd_repo`, or the two repos have different owners
- the image cache's registry is not running, or is empty (step 2)

**Memory and disk**

| | Memory for podman's machine | Disk |
|---|---|---|
| Whole stack, with the Elastic stack | 16 GB | about 30 GB |
| Without it (`"install_eck": false`) | 8 GB | about 15 GB |

On a Mac the prerequisites script asks which of the two rows you want when it
makes podman's machine, shows the Mac's memory, and suggests the second row
on a Mac with less than 32 GB. Choosing it also writes `"install_eck": false`
into the stack file the script makes. `--with-elastic` or `--without-elastic`
answers it beforehand.

On Windows the machine gets half the PC's memory unless you say otherwise.
Copy [`wslconfig.example`](wslconfig.example) to `%UserProfile%\.wslconfig`
and restart WSL, as that file describes.

The first install downloads several GB of container images. On a slow
connection that is the longest part.

## Steps

### On Linux: sudo, and the kernel

Linux has no podman machine: the containers run on the PC itself, and k3s
needs rootful podman. So on Linux everything that talks to podman runs as
root:

- **Put `sudo` in front of** `image-cache.sh`, `setup.sh`,
  `check-cluster.sh`, `teardown.sh` and every `podman` command in this guide.
  For example `sudo bash examples/k3s/setup.sh`.
- **Skip the `podman machine` commands.** There is no machine to start, stop
  or resize.
- **The kubeconfig is root's.** Under `sudo` the setup's work folder is in
  root's home (usually `/root/.gom-k3s`), so `kubectl` needs `sudo` and that
  file: `sudo kubectl --kubeconfig /root/.gom-k3s/kubeconfig get pods -A`.
  To have it somewhere else, name the folder: `--work-dir <folder>`, on the
  setup and on the check and removal scripts alike.
- **A browser is not opened for you.** A script run as root has no desktop to
  open a page on, so it prints each address for you to open yourself.
- **The kernel.** k3s runs on the PC's own kernel and cannot load kernel
  modules from inside its container. `prereqs-linux.sh` checks the ones it
  needs (overlay, br_netfilter, vxlan, nf_conntrack, and nf_tables or
  iptables). With `--install` it loads those that are there and has them
  loaded at each start (`/etc/modules-load.d/gom-k3s.conf`). A small cloud or
  VM kernel may not have one at all; the script then names the kernel package
  to install.

Linux is the least tested of the three: the stack has not been installed end
to end on it.

### 1. The stack file

In your copy of this repo, copy
[`stacks/example-k3s.json`](../../stacks/example-k3s.json) to
`stacks/k3s-local.json` and set `cd_repo` to your CD repo,
`<your-org>/continuous-deployment`. Without an Entra tenant you administer,
also set `"install_headlamp": false`. Commit and push.

The prerequisites script, run on its own, has written this file already:
commit and push it with the three commands it printed.

The file is short because a local cluster has no cloud. It says
`"cloud": "local"`, and there is nothing in it about AWS, Azure or Google
Cloud: no region, no role, no subnets, no App ID. A stack file that names a
cloud is refused on the local runner, and a local stack file is refused on a
cloud runner.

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

From the clone of your copy of this repo:

```bash
bash examples/k3s/setup.sh
```

It works out your two repos and shows them before it makes anything, for you
to confirm:

```
  Core-stack repo   <your-org>/core-stack   (from this clone's origin)
  CD repo           <your-org>/continuous-deployment   (from stacks/k3s-local.json)
  Owner             <your-org>, an organization
```

`--help` lists the options, among them `--core-stack-repo`, `--cd-repo` and
`--org` for when it cannot work one out.

**What it asks of GitHub, and what it is given.** Nothing is handed to the
setup: no sign-in, no personal access token. You approve two things yourself
in the browser, and each can do one thing only:

| | You do | What it can do |
|---|---|---|
| The GitHub App | Click **Create GitHub App**, then install it on your CD repo only | Write to that one repo. The setup checks, and does not go on if the App was installed on all repositories or on any other repo |
| The runner | Copy a registration code from your core-stack repo's **Settings -> Actions -> Runners -> New self-hosted runner** page and paste it | Register a runner on that one repo, for an hour |

**Runners on the cluster are off, and can be turned on for an organization.**
`"install_arc": true` installs the GitHub Actions runner controller and one
deploy runner set, which a workflow in your organization uses with
`runs-on: local-linux-self-hosted-deploy-runner`. A runner set registers on
GitHub as a GitHub App, and here it is the same App:

- **An organization.** The App the setup creates also asks for one
  organization permission, self-hosted runners: write, and the setup stores
  the App a second time where the runner set reads it. It says so, and says
  what to put in the stack file: `"install_arc": true` and
  `"github_org": "<your-org>"`.
- **A personal account.** It has no runners of its own to register. Leave
  `"install_arc": false`.
- **An App made before the setup asked for that permission.** Leave it off,
  or make a new App with `setup.sh --replace-app`.

The install looks for the stored App first and stops, before installing
anything, when `install_arc` is on and it is not there. One App for the CD
repo and for the runners is for a test cluster on your own computer; the
cloud bootstraps keep two. The build runner set, which builds container
images on the cluster, is a paid feature of GitOps Manager and is not
installed.

**Headlamp follows the stack file.** With `"install_headlamp": false` the
setup asks nothing of Azure and skips the Headlamp step below. Otherwise it
needs the Azure CLI signed in to an Entra tenant you administer, and runs
`create-headlamp-app.sh` from
[gitopsmanager-identity-bootstrap](https://github.com/gitopsmanager/gitopsmanager-identity-bootstrap).
It downloads that one script itself, at the commit this release was tested
with. A checkout of that repo next to this one is used instead when there is
one, and `--identity-bootstrap` names another.

The setup checks everything before it makes anything. Then it:

1. Starts k3s and writes its kubeconfig to `~/.gom-k3s/kubeconfig`.
2. Creates the GitHub App the workflows write your CD repo with. It says
   what the two browser pages will ask, you press Enter, click **Create
   GitHub App**, then install the App on your **CD repo only**: choose **Only
   select repositories** and tick that one. Any other choice is not accepted;
   the setup says what it found and waits while you change it.
3. When the stack file installs Headlamp: creates two Entra applications,
   `headlamp` and `gitopsmanager-headlamp-patch-url`, and restarts k3s so its
   API server accepts their sign-in.
4. Makes a certificate for `*.k3s.localhost` with mkcert and adds mkcert's
   certificate authority to your PC's trusted list. Your PC may ask you to
   confirm, or for your password. See [The certificate](#the-certificate).
5. Installs Argo CD with Terraform.
6. Registers a runner, `k3s-local-runner`, on your core-stack repo and starts
   it. It opens the repo's **New self-hosted runner** page. Nothing on that
   page has to be run: under **Configure**, copy the code after `--token`
   (or the whole line) and paste it into the setup. The code is used straight
   away; if GitHub refuses it, reload the page for a new one and paste that.

It takes about five minutes. It does not install the stack: step 4 does.

**Run it again at any time.** Each step looks at what is there first and
keeps what is already done: the cluster, the GitHub App, the Entra
applications, the certificate, Argo CD, the runner. A run that stopped part
way is finished by running it again with the same options. To start from
nothing instead, [remove it](#removing-it) first.

**Nothing to copy afterwards.** The GitHub App is not named in the stack
file and its private key is not on GitHub at all. The setup stored both in
the cluster's own secret store (the Secret `global-cd-repo-secret` in
`gom-local-secrets`), and the workflows, which run on the runner on your PC,
read them there each time they write to your CD repo. On a real cluster the
App is `cd_app_client_id` in the stack file and its key is an Actions secret,
`CD_APP_PRIVATE_KEY`, or it is read from the cloud's secret store by a runner
that has it there; a local cluster has neither.

### 4. Install the stack

On GitHub, in your copy of this repo: **Actions** -> **install-core-stack**
-> **Run workflow**, and type the cluster's name, `k3s-local`. It installs the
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
store (the Secret `k3s-local-argocd-admin-secret` in `gom-local-secrets`), as
it reads the GitHub App. No copy of either is kept on GitHub.

### 5. Open it

The install run has one summary, and it starts with these addresses: open the
run on GitHub and look under **Addresses**. The table there is read from the
cluster, so it lists what was installed, and an app of your own once it has a
route. Under it, **What ran** has one line for each component, with its
result and a link to its log, where that component's own details are.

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

On Linux leave out the first line and use `sudo` for the other two.

The runner goes last: it shares the k3s container's network, which is how a
deploy reaches Argo CD at its `.localhost` address. If you ever restart
`k3s` alone, restart the runner after it: `podman restart gom-runner`.

The cluster keeps its state. Give it a few minutes to settle.

To see that what the cluster has stored still works before you run a
workflow, in Bash, from the top folder of your copy:

```bash
bash examples/k3s/check-cluster.sh
```

There is nothing to give it: it reads your CD repo from the stack file, uses
the kubeconfig the setup wrote, and finds a Python that runs on this PC,
whatever it is called.

It asks GitHub whether the stored GitHub App is still accepted and still
installed on your CD repo and no other, and asks Argo CD whether the stored
admin password signs in and whether it can read the CD repo. The same check
is the first job of every `install-core-stack` run on a local cluster, and
the setup runs it each time.

## Removing it

```bash
bash examples/k3s/teardown.sh
```

This removes the containers, the cluster's volume, the Terraform state and
the kubeconfig. It has no GitHub sign-in, so what is on GitHub it leaves, and
when it ends it offers to open the two pages where you remove them. It
leaves these, and lists them when it ends:

- **The runner's registration** on your core-stack repo, now offline. Remove
  it under Settings -> Actions -> Runners. Left there it does no harm: the
  next setup registers under the same name and takes its place.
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

**The "Cluster check" job fails, or the setup says the stored GitHub App
does not work.** The cluster keeps the App's key from the first setup, and
GitHub has since changed: each line marked `[PROBLEM]` says what.

- *The App is installed on other repos too, or not on your CD repo.* Change
  it on the page the message links to, then re-run.
- *The App was installed again.* Uninstalling and installing gives the App a
  new installation. Run `bash examples/k3s/setup.sh`: it asks, then writes
  the new installation id into the cluster. The key is not changed.
- *GitHub does not accept the stored key.* The App was deleted, or its key
  removed. Run `bash examples/k3s/setup.sh --replace-app`: it asks first,
  then makes a new App in the browser and stores it in place of the old one.

A `[WARN]` about Argo CD does not stop the install. "Argo CD cannot read the
CD repo" usually follows a problem with the App above and clears once that is
put right: the same run of `setup.sh` puts Argo CD's own copy of the App in
step with the one in the cluster's secret store.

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

**A job stops with "the cluster's settings say cloud ...".** The stack file
and the runner disagree. A local cluster's stack file says
`"cloud": "local"` and has no AWS, Azure or Google Cloud settings: compare
yours with [`stacks/example-k3s.json`](../../stacks/example-k3s.json), commit
and push.

**`python3` "was not found" on Windows, though Python is installed.** Windows
has a `python3` that only opens the Microsoft Store. The setup finds the
Python that runs (`python` or `py`) and uses that; nothing needs changing.

**`podman machine init` fails with `HCS_E_SERVICE_NOT_AVAILABLE`.** Windows'
Virtual Machine Platform is not running. In PowerShell opened with **Run as
administrator**: `wsl --install --no-distribution`, then restart the PC. The
prerequisites script checks for this and does it for you.

**`setup.sh` says a container or volume already exists.** Run the teardown
first. The setup always starts from nothing.

## What is different from a real cluster

- **There is no cloud.** The stack file says `"cloud": "local"` and the
  runner has `GOM_LOCAL_CLUSTER=true`; the workflows check that the two
  agree. No workflow signs in to a cloud, and the charts are rendered for
  `local`: no load balancer annotations, no cloud identity, no cloud secret
  store.
- **Secrets** come from the namespace `gom-local-secrets` through the
  External Secrets Operator's Kubernetes provider, where a real cluster reads
  Secrets Manager, Key Vault or Secret Manager.
- **DNS:** external-dns runs with its in-memory provider and writes no
  records.
- **Not installed:** what belongs to one cloud (the AWS load balancer
  controller, the cluster autoscaler, the node pool operators) and the GitHub
  Actions runner controller (ARC).
- **Sizes:** the Elastic stack uses small local sizes (one master and two
  data nodes, 2 GB and 5 GB disks). k3s's local storage does not enforce a
  disk's size.
- **Versions:** the stack installs the versions pinned in this release, which
  was tested on k3s v1.36.6.
