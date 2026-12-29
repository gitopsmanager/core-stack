#!/usr/bin/env bash
# Copyright (c) 2026 GitOps Manager, S.L.
# SPDX-License-Identifier: Apache-2.0
# =============================================================================
# setup.sh
#
# Makes a local k3s test cluster ready for the core stack, from nothing. It
# does not install the stack: when it ends it says how to start that.
#
# Run it again at any time. Each step looks at what is there first and leaves
# alone what is already done: the cluster, the GitHub App, the Entra
# applications, the certificate, Argo CD, the runner. So a run that stopped
# part way is finished by running it again, with the same options. To start
# from nothing instead, run teardown.sh first.
#
#
#   1. Works out your two repos, and checks the tools and podman.
#   2. Starts k3s in a podman container and writes its kubeconfig.
#   3. Makes the namespace gom-local-secrets, the cluster's stand-in for a
#      cloud secret store, and puts the GitHub App for your CD repo in it
#      (create-app.py; two clicks in your browser).
#   4. Makes the two Entra applications Headlamp signs in with (the identity
#      bootstrap's create-headlamp-app.sh), then restarts k3s so its API
#      server accepts their tokens. Only when the stack file installs
#      Headlamp: "install_headlamp": false there skips this.
#   5. Makes a certificate for *.<zone> with mkcert and stores it. mkcert
#      signs it with a certificate authority of its own on this PC, and adds
#      that authority to the PC's trusted list so browsers do not warn.
#      --no-trust leaves the trusted list alone.
#   6. Installs Argo CD with Terraform (examples/k3s/terraform).
#   7. Registers a runner on your core-stack repo and starts it. It asks you
#      for a runner registration code, which you copy from a page of the
#      repo's settings.
#
# It is given no GitHub sign-in and no token. The repos are read from this
# checkout (its origin, and cd_repo in the stack file); the GitHub App is
# made by you in the browser; and the registration code can do one thing,
# register a runner on that one repo, for an hour.
#
# No secret is copied to GitHub. The workflows on the runner read the GitHub
# App's key and Argo CD's admin password from the secret store namespace
# itself.
#
# k3s asks the local registry image-cache.sh filled before it asks a public
# one (see that script), and the example app's image is loaded into it. Fill
# it first: image-cache.sh fill --release <name>
#
# After it, run the install-core-stack workflow. The last lines it prints say
# how.
#
# Nothing here is for a real cluster. In particular, with Headlamp on, EVERY
# user who signs in through your Entra application is a cluster admin.
#
# Run it from Git Bash on Windows, or bash on Linux or macOS. teardown.sh
# removes what this makes on the PC.
# =============================================================================
set -euo pipefail

# --- Arguments ---------------------------------------------------------------
CORE_STACK_REPO=""
CD_REPO=""
ORG=""
PERSONAL="false"
ASSUME_YES="false"
CLUSTER="k3s-local"
DNS_ZONE="k3s.localhost"
ZONE_PREFIX="k3s"
RUNNER_LABEL="gom-local"
SKIP_HEADLAMP="false"
NO_TRUST="false"
RENEW_HEADLAMP="false"
REPLACE_APP="false"
# Always on: the image cache is part of the example, not an option.
IMAGE_CACHE="true"
IDENTITY_BOOTSTRAP=""
# The identity bootstrap's commit this release was tested with. The one script
# Headlamp sign-in needs is downloaded at exactly this commit when no checkout
# of that repo is beside this one.
IDENTITY_BOOTSTRAP_REPO="gitopsmanager/gitopsmanager-identity-bootstrap"
IDENTITY_BOOTSTRAP_REF="60e2a1e8b02500e1e1cb8607b170b14e9d59494c"
APP_SECRET_FILE=""
WORK_DIR="${GOM_K3S_WORK_DIR:-$HOME/.gom-k3s}"
# The k3s of this release. The release build reads the version from
# this line for the release's image list (release/<name>/images.txt).
K3S_IMAGE="docker.io/rancher/k3s:v1.36.5-k3s1"
# The runner's image is not pinned here: a copy of this script can be much
# older than GitHub lets a runner be (it stops giving jobs to a runner 30 days
# after a newer one is released), and old builds of the image are deleted. So
# the newest build is looked up when a runner is made (find_runner_image).
# --runner-image names one instead.
RUNNER_IMAGE=""
RUNNER_IMAGE_REPO="ghcr.io/gitopsmanager/runner"

usage() {
  cat <<'USAGE'
Usage:
  setup.sh [options]

Run it from a clone of YOUR copy of the core-stack repo, with the cluster's
stack file (stacks/<cluster>.json) written. The two repos are read from there
and shown before anything is made:

  the core-stack repo   this clone's origin
  the CD repo           "cd_repo" in the stack file
  the owner             an organization or your own account: asked of GitHub

  --core-stack-repo <owner/name>
                      Your copy of the core-stack repo, when it is not this
                      clone's origin.
  --cd-repo <owner/name>
                      Your CD repo, when there is no stack file yet. It must
                      be the stack file's "cd_repo" when there is one.
  --org <name>        The repos belong to this organization: the GitHub App
                      is created under it. Only needed when GitHub cannot be
                      asked.
  --personal          The repos belong to your own account. Only needed when
                      GitHub cannot be asked.
  --yes               Do not ask to confirm the repos.

Headlamp follows the stack file. With "install_headlamp": true (or not set)
the setup makes two Entra applications for its sign-in, and needs the Azure
CLI signed in to an Entra tenant you administer. Without such a tenant, set
"install_headlamp": false in the stack file, commit and push: the setup then
asks nothing of Azure.

  --renew-headlamp    The Entra applications already exist and their client
                      secrets are not in this cluster (a cluster made again
                      after a teardown): mint new ones. This stops Headlamp
                      sign-in on every other cluster that uses the same two
                      applications until its Headlamp is installed again.
  --identity-bootstrap <path>
                      create-headlamp-app.sh from a checkout of
                      gitopsmanager/gitopsmanager-identity-bootstrap. Default:
                      that repo checked out next to this one; when it is not
                      there, the one script is downloaded from GitHub at the
                      commit this release was tested with.
  --app-secret-file <file>
                      Use a GitHub App you already made: the file teardown.sh
                      --save-app-secret wrote. No App is created and nothing is
                      asked in the browser.
  --replace-app       Make a new GitHub App and put it in place of the one the
                      cluster has stored, when that one no longer works (it
                      was deleted on GitHub, or its key was removed). It asks
                      first: the stored key is gone for good afterwards.

  --no-trust          Do not add mkcert's certificate authority to this PC's
                      trusted list. The certificate is made all the same, and
                      the browser warns at each address.

  The image cache is always used: images come from the local registry
  gom-registry first, and from their own registry only when it does not have
  them. Fill it before this: image-cache.sh fill

  --cluster <name>    The cluster's name (default: k3s-local). The stack file
                      stacks/<name>.json must use the same name.
  --dns-zone <zone>   Default: k3s.localhost. Web addresses are
                      https://<name>.<zone>.
  --zone-prefix <p>   Default: k3s. Names the certificate's Secret.
  --work-dir <dir>    Where the kubeconfig is written (default: ~/.gom-k3s, or
                      GOM_K3S_WORK_DIR).
  --k3s-image <image> Default: docker.io/rancher/k3s:v1.36.5-k3s1
  --runner-image <image>
                      Default: the newest build of ghcr.io/gitopsmanager/runner,
                      looked up when the runner is made.
  -h, --help          This text.

Needs: git, podman (a rootful machine), kubectl, helm, terraform 1.11 or newer,
Python 3.11 or newer, mkcert, and, when the stack file installs Headlamp, the
Azure CLI signed in to the tenant the Entra applications go in. Creating the GitHub App also needs
openssl, which create-app.py finds beside git. No GitHub sign-in is needed.
USAGE
}

info()    { echo -e "\n\033[1;34m[INFO]\033[0m $*"; }
success() { echo -e "\033[1;32m[OK]\033[0m $*"; }
warn()    { echo -e "\033[1;33m[WARN]\033[0m $*"; }
error()   { echo -e "\033[1;31m[ERROR]\033[0m $*" >&2; exit 1; }

need_value() { [[ -n "${2:-}" ]] || { echo "ERROR: $1 needs a value." >&2; exit 1; }; }

while [[ $# -gt 0 ]]; do
  case "$1" in
    --core-stack-repo)    need_value "$1" "${2:-}"; CORE_STACK_REPO="$2"; shift 2 ;;
    --cd-repo)            need_value "$1" "${2:-}"; CD_REPO="$2"; shift 2 ;;
    --org)                need_value "$1" "${2:-}"; ORG="$2"; shift 2 ;;
    --personal)           PERSONAL="true"; shift ;;
    --yes)                ASSUME_YES="true"; shift ;;
    --renew-headlamp)     RENEW_HEADLAMP="true"; shift ;;
    --no-trust)           NO_TRUST="true"; shift ;;
    --identity-bootstrap) need_value "$1" "${2:-}"; IDENTITY_BOOTSTRAP="$2"; shift 2 ;;
    --app-secret-file)    need_value "$1" "${2:-}"; APP_SECRET_FILE="$2"; shift 2 ;;
    --replace-app)        REPLACE_APP="true"; shift ;;
    --cluster)            need_value "$1" "${2:-}"; CLUSTER="$2"; shift 2 ;;
    --dns-zone)           need_value "$1" "${2:-}"; DNS_ZONE="$2"; shift 2 ;;
    --zone-prefix)        need_value "$1" "${2:-}"; ZONE_PREFIX="$2"; shift 2 ;;
    --work-dir)           need_value "$1" "${2:-}"; WORK_DIR="$2"; shift 2 ;;
    --k3s-image)          need_value "$1" "${2:-}"; K3S_IMAGE="$2"; shift 2 ;;
    --runner-image)       need_value "$1" "${2:-}"; RUNNER_IMAGE="$2"; shift 2 ;;
    -h|--help)            usage; exit 0 ;;
    *) echo "ERROR: Unknown argument: $1" >&2; usage >&2; exit 1 ;;
  esac
done

REPO_RE='^[A-Za-z0-9][A-Za-z0-9-]*/[A-Za-z0-9._-]+$'
[[ -z "$CORE_STACK_REPO" || "$CORE_STACK_REPO" =~ $REPO_RE ]] || error "--core-stack-repo '$CORE_STACK_REPO' is not in the form owner/name."
[[ -z "$CD_REPO" || "$CD_REPO" =~ $REPO_RE ]]                 || error "--cd-repo '$CD_REPO' is not in the form owner/name."
[[ -z "$ORG" || "$ORG" =~ ^[A-Za-z0-9][A-Za-z0-9-]*$ ]]       || error "--org '$ORG' is not an organization name."
[[ -z "$ORG" || "$PERSONAL" != "true" ]]                      || error "--org and --personal cannot both be given."
[[ "$CLUSTER" =~ ^[a-z0-9][a-z0-9-]*$ ]]         || error "--cluster '$CLUSTER' is not a cluster name."
[[ "$DNS_ZONE" =~ ^[a-z0-9]([a-z0-9.-]*[a-z0-9])?$ ]] || error "--dns-zone '$DNS_ZONE' is not a DNS name."
[[ "$ZONE_PREFIX" =~ ^[a-z0-9][a-z0-9-]*$ ]]     || error "--zone-prefix '$ZONE_PREFIX' is not valid."

# --- Config ------------------------------------------------------------------
SECRETS_NAMESPACE="gom-local-secrets"
K3S_CONTAINER="k3s"
RUNNER_CONTAINER="gom-runner"
REGISTRY_CONTAINER="gom-registry"
# Where k3s is told to read its registry settings. At the
# root, because a file can be copied there before the container first starts.
REGISTRIES_PATH="/gom-registries.yaml"
K3S_VOLUME="k3s-data"
NETWORK="gom-local"
RUNNER_NAME="${CLUSTER}-runner"

# The group every Entra-signed user is put in, and which is bound to
# cluster-admin. A test cluster on your own PC only.
ENTRA_GROUP="gom-local:entra-users"
# Inside the k3s container, on its data volume, so it survives a restart.
AUTHN_CONFIG_PATH="/var/lib/rancher/k3s/server/gom-authentication.yaml"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
TF_DIR="$SCRIPT_DIR/terraform"
# Where create-headlamp-app.sh is taken from, in this order: the path given,
# a checkout of the identity bootstrap beside this repo, a download (section 1).
IDENTITY_BOOTSTRAP_DOWNLOAD="false"
if [[ -z "$IDENTITY_BOOTSTRAP" ]]; then
  IDENTITY_BOOTSTRAP="$REPO_ROOT/../gitopsmanager-identity-bootstrap/entra/headlamp-oidc/create-headlamp-app.sh"
  if [[ ! -f "$IDENTITY_BOOTSTRAP" ]]; then
    IDENTITY_BOOTSTRAP="$WORK_DIR/identity-bootstrap/$IDENTITY_BOOTSTRAP_REF/create-headlamp-app.sh"
    IDENTITY_BOOTSTRAP_DOWNLOAD="true"
  fi
fi

# Git Bash on Windows rewrites arguments that look like Unix paths before a
# Windows program sees them: "kubectl get --raw /version" would ask for a
# file. Switch that off for the whole run, and hand real file paths to
# Windows programs in Windows form (native_path).
export MSYS_NO_PATHCONV=1
native_path() {
  if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf '%s' "$1"; fi
}

# Open a page in the person's browser. The address is always printed as well.
open_url() {
  case "$(uname -s)" in
    MINGW*|MSYS*|CYGWIN*) rundll32.exe url.dll,FileProtocolHandler "$1" >/dev/null 2>&1 || true ;;
    Darwin)               open "$1" >/dev/null 2>&1 || true ;;
    *)                    xdg-open "$1" >/dev/null 2>&1 || true ;;
  esac
}

# =============================================================================
# 1. THE REPOS AND THE CHECKS -- all before anything is made
# =============================================================================
info "Your repos"

PROBLEMS=""
K3S_EXISTS="false"
add_problem() { PROBLEMS="${PROBLEMS}${PROBLEMS:+
}  - $1"; }

# The newest build of the runner image: the newest <YYYY.MM.DD> tag the
# registry lists (runner-images tags every build with its date and has no
# "latest"). The registry is public, so this needs no sign-in. Sets
# RUNNER_IMAGE, or RUNNER_IMAGE_PROBLEM and fails. Does nothing when
# --runner-image gave one, or when it has already been found.
RUNNER_IMAGE_PROBLEM=""
find_runner_image() {
  [[ -z "$RUNNER_IMAGE" ]] || return 0
  local found
  if found=$(python3 - "$RUNNER_IMAGE_REPO" <<'PY' 2>&1
import json, re, sys, urllib.request
host, _, name = sys.argv[1].partition("/")
def get(url, token=None):
    request = urllib.request.Request(url)
    if token:
        request.add_header("Authorization", "Bearer " + token)
    with urllib.request.urlopen(request, timeout=30) as answer:
        return json.load(answer)
try:
    token = get(f"https://{host}/token?scope=repository:{name}:pull")["token"]
    tags = get(f"https://{host}/v2/{name}/tags/list?n=1000", token).get("tags") or []
except Exception as problem:
    sys.exit(f"{host} did not answer: {problem}")
dated = sorted(tag for tag in tags if re.fullmatch(r"\d{4}\.\d{2}\.\d{2}", tag))
if not dated:
    sys.exit(f"{host} lists no dated build of {name}")
print(dated[-1])
PY
  ); then
    RUNNER_IMAGE="$RUNNER_IMAGE_REPO:$found"
  else
    RUNNER_IMAGE_PROBLEM="The newest runner image could not be looked up ($found). Check the internet connection and run this again, or name an image with --runner-image <image>."
    return 1
  fi
}

command -v git >/dev/null 2>&1 || error "git was not found on the PATH."

# Python: one that RUNS, 3.11 or newer, whatever it is called on this PC
# (find-python.sh). After this, python3 is that Python.
# shellcheck source=find-python.sh
source "$SCRIPT_DIR/find-python.sh"
find_python || error "$PYTHON_PROBLEM"
[[ "$PYTHON_FOUND" == "python3" ]] || echo "  Python            '$PYTHON_FOUND' (python3 on this PC does not run; $WORK_DIR/bin/python3 starts it)"

# The core-stack repo: where this clone came from. Both forms of a GitHub
# address are read, https://github.com/owner/name and git@github.com:owner/name.
ORIGIN_URL=$(git -C "$(native_path "$REPO_ROOT")" remote get-url origin 2>/dev/null || true)
ORIGIN_REPO=""
if [[ "${ORIGIN_URL%.git}" =~ github\.com[:/]+([A-Za-z0-9][A-Za-z0-9-]*)/([A-Za-z0-9._-]+)/?$ ]]; then
  ORIGIN_REPO="${BASH_REMATCH[1]}/${BASH_REMATCH[2]}"
fi
CORE_FROM="--core-stack-repo"
if [[ -z "$CORE_STACK_REPO" ]]; then
  CORE_STACK_REPO="$ORIGIN_REPO"
  CORE_FROM="this clone's origin"
  [[ -n "$CORE_STACK_REPO" ]] || add_problem "This checkout ($REPO_ROOT) has no origin on github.com, so your core-stack repo is not known. Run the setup from a clone of your copy of the repo, or pass --core-stack-repo <owner/name>."
fi
# The public repo itself is nobody's copy: its workflows are not yours to
# run, and a runner cannot be registered on it.
shopt -s nocasematch
if [[ "$CORE_STACK_REPO" == "gitopsmanager/core-stack" ]]; then
  add_problem "The core-stack repo is $CORE_STACK_REPO, the public repo itself. Make a PRIVATE copy of it in your own account or organization, clone that copy, and run the setup from there (see the README's first steps)."
fi
shopt -u nocasematch

# The CD repo: what the stack file says, which is what the install reads.
STACK_FILE="$REPO_ROOT/stacks/$CLUSTER.json"
STACK_CD_REPO=""
if [[ -f "$STACK_FILE" ]]; then
  STACK_CD_REPO=$(python3 -c 'import json,sys
try: v=json.load(open(sys.argv[1],encoding="utf-8")).get("cd_repo","")
except Exception as e: sys.exit("cannot read it: %s" % e)
print(v if isinstance(v,str) else "")' "$(native_path "$STACK_FILE")" 2>/dev/null) \
    || add_problem "stacks/$CLUSTER.json is not valid JSON."
fi
# Two more things the stack file says. Its cloud: a local cluster has none,
# and the install refuses a stack file that names one on this runner. And
# whether Headlamp is installed: when not, nothing here asks Azure anything.
if [[ -f "$STACK_FILE" ]]; then
  stack_value() {
    python3 -c 'import json,sys
try: v=json.load(open(sys.argv[1],encoding="utf-8")).get(sys.argv[2])
except Exception: sys.exit(0)
print("" if v is None else (str(v).lower() if isinstance(v,bool) else v))' "$(native_path "$STACK_FILE")" "$1" 2>/dev/null || true
  }
  STACK_CLOUD=$(stack_value cloud)
  if [[ "$STACK_CLOUD" != "local" ]]; then
    add_problem "stacks/$CLUSTER.json has \"cloud\": \"$STACK_CLOUD\". A local cluster has no cloud: its stack file says \"cloud\": \"local\", and has no AWS, Azure or Google Cloud settings (see stacks/example-k3s.json). Change it, commit and push."
  fi
  if [[ "$(stack_value install_headlamp)" == "false" ]]; then
    SKIP_HEADLAMP="true"
  fi
fi

CD_FROM="--cd-repo"
if [[ -n "$STACK_CD_REPO" ]]; then
  shopt -s nocasematch
  if [[ "$STACK_CD_REPO" == *"<"* || "$STACK_CD_REPO" == "client/client-cd" ]]; then
    add_problem "stacks/$CLUSTER.json still has the example's \"cd_repo\": \"$STACK_CD_REPO\". Set it to your CD repo, commit and push."
  elif [[ -n "$CD_REPO" && "$CD_REPO" != "$STACK_CD_REPO" ]]; then
    add_problem "--cd-repo is $CD_REPO, and stacks/$CLUSTER.json has \"cd_repo\": \"$STACK_CD_REPO\". The install reads the stack file: make the two the same, or leave --cd-repo out."
  elif [[ ! "$STACK_CD_REPO" =~ $REPO_RE ]]; then
    add_problem "stacks/$CLUSTER.json: \"cd_repo\": \"$STACK_CD_REPO\" is not in the form owner/name."
  else
    CD_REPO="$STACK_CD_REPO"
    CD_FROM="stacks/$CLUSTER.json"
  fi
  shopt -u nocasematch
elif [[ -z "$CD_REPO" ]]; then
  add_problem "Your CD repo is not known: there is no stacks/$CLUSTER.json with a \"cd_repo\" in this checkout. Copy stacks/example-k3s.json to stacks/$CLUSTER.json, set cd_repo, commit and push (the README's stack file step)."
fi

# A private App can only be installed on the account that owns it, so the
# two repos have one owner, and the App is made under that owner.
OWNER="${CORE_STACK_REPO%%/*}"
OWNER_KIND=""
if [[ -n "$CORE_STACK_REPO" && -n "$CD_REPO" ]]; then
  shopt -s nocasematch
  if [[ "${CD_REPO%%/*}" != "$OWNER" ]]; then
    add_problem "The two repos have different owners ($CORE_STACK_REPO and $CD_REPO). They must be in the same account or organization: the GitHub App can only be installed where it is made."
  elif [[ -n "$ORG" && "$ORG" != "$OWNER" ]]; then
    add_problem "--org is $ORG, and the repos belong to $OWNER."
  fi
  shopt -u nocasematch
  if [[ -n "$ORG" ]]; then
    OWNER_KIND="Organization"
  elif [[ "$PERSONAL" == "true" ]]; then
    OWNER_KIND="User"
  else
    # Public information: GitHub says what kind of account a name is to
    # anyone, without a sign-in.
    OWNER_KIND=$(python3 -c 'import json,sys,urllib.request
r=urllib.request.Request("https://api.github.com/users/"+sys.argv[1],headers={"Accept":"application/vnd.github+json","User-Agent":"core-stack-k3s-setup"})
print(json.load(urllib.request.urlopen(r,timeout=20)).get("type",""))' "$OWNER" 2>/dev/null || true)
    case "$OWNER_KIND" in
      Organization) ORG="$OWNER" ;;
      User) ;;
      *) OWNER_KIND=""
         add_problem "GitHub could not be asked whether $OWNER is an organization or a personal account. Say which: --org $OWNER, or --personal." ;;
    esac
  fi
fi

echo "  Core-stack repo   ${CORE_STACK_REPO:-(not known)}   (from $CORE_FROM)"
echo "  CD repo           ${CD_REPO:-(not known)}   (from $CD_FROM)"
case "$OWNER_KIND" in
  Organization) echo "  Owner             $OWNER, an organization" ;;
  User)         echo "  Owner             $OWNER, a personal account" ;;
esac
[[ -z "$PROBLEMS" ]] || error "Fix these, then run again. Nothing was made.
$PROBLEMS"

# Do the repos answer? Asked with git and this PC's own git sign-in, the one
# that cloned this repo: nothing is handed to this script. A no is said and
# the setup goes on, because git may simply have no sign-in for a repo that is
# there; the GitHub App step finds out for certain.
repo_answers() {
  local url="https://github.com/$1.git"
  [[ "$ORIGIN_URL" != git@* && "$ORIGIN_URL" != ssh://* ]] || url="git@github.com:$1.git"
  GIT_TERMINAL_PROMPT=0 GCM_INTERACTIVE=never git ls-remote "$url" >/dev/null 2>&1
}
for repo in "$CORE_STACK_REPO" "$CD_REPO"; do
  if repo_answers "$repo"; then
    success "$repo answers."
  else
    warn "git on this PC could not reach $repo. If the repo does not exist yet, stop here (Ctrl-C) and create it. If it does, git here has no sign-in for it, and the setup can go on."
  fi
done

if [[ "$ASSUME_YES" != "true" && -t 0 ]]; then
  echo ""
  read -r -p "Are these your repos? Press Enter to go on, or Ctrl-C to stop. " _ || true
fi

info "Checks"

# openssl is not in this list: only create-app.py uses it, and it looks
# beside git as well as on the PATH and says so itself when it finds none.
TOOLS="git podman kubectl helm terraform python3 mkcert"
for tool in $TOOLS; do
  command -v "$tool" >/dev/null 2>&1 || add_problem "$tool was not found on the PATH."
done
[[ -z "$PROBLEMS" ]] || error "Install these first:
$PROBLEMS"
success "Tools found: $TOOLS."

# Terraform's version: the module refuses anything older than 1.11, but only
# at section 6, after the cluster is made. Said now.
TF_VERSION=$(terraform version -json 2>/dev/null | python3 -c 'import json,sys; print(json.load(sys.stdin).get("terraform_version",""))' 2>/dev/null || true)
if [[ "$TF_VERSION" =~ ^([0-9]+)\.([0-9]+) ]]; then
  if (( BASH_REMATCH[1] < 1 || ( BASH_REMATCH[1] == 1 && BASH_REMATCH[2] < 11 ) )); then
    add_problem "terraform is $TF_VERSION; 1.11 or newer is needed."
  fi
else
  warn "Could not read terraform's version; 1.11 or newer is needed."
fi

# podman: reachable, and rootful. k3s in a container needs a privileged
# container on a rootful machine.
if ! PODMAN_ROOTLESS=$(podman info --format '{{.Host.Security.Rootless}}' 2>/dev/null); then
  add_problem "podman does not answer. Start its machine: podman machine start"
elif [[ "$PODMAN_ROOTLESS" != "false" ]]; then
  add_problem "podman is rootless, and k3s needs a rootful machine:
      podman machine stop; podman machine set --rootful; podman machine start"
else
  PODMAN_MEM=$(podman info --format '{{.Host.MemTotal}}' 2>/dev/null || echo 0)
  PODMAN_GB=$(( PODMAN_MEM / 1024 / 1024 / 1024 ))
  if (( PODMAN_GB < 7 )); then
    add_problem "podman's machine has ${PODMAN_GB} GB of memory. The stack needs 8 GB without the Elastic stack and 16 GB with it (see wslconfig.example)."
  elif (( PODMAN_GB < 15 )); then
    warn "podman's machine has ${PODMAN_GB} GB of memory. That is enough without the Elastic stack; with it (install_eck) the stack uses about 12 GB."
  else
    success "podman: rootful, ${PODMAN_GB} GB."
  fi
  # A cluster from an earlier run is carried on with, not a problem.
  if podman container exists "$K3S_CONTAINER" 2>/dev/null; then
    K3S_EXISTS="true"
    warn "The k3s container is already there: this run carries on with that cluster and leaves alone what is already done. To start from nothing, run teardown.sh first."
  elif podman volume exists "$K3S_VOLUME" 2>/dev/null; then
    warn "The volume $K3S_VOLUME is already there, without its container: the cluster in it is started again. To start from nothing, run teardown.sh first."
  fi
  # Room for the images: what podman says its own storage has left. On
  # Windows that disk grows as it is used, so the PC's own free space is the
  # real limit there; this catches a machine made with a small disk.
  read -r PODMAN_DISK PODMAN_USED < <(podman info --format '{{.Store.GraphRootAllocated}} {{.Store.GraphRootUsed}}' 2>/dev/null || echo "0 0")
  if [[ "${PODMAN_DISK:-0}" =~ ^[0-9]+$ && "${PODMAN_USED:-0}" =~ ^[0-9]+$ ]] && (( PODMAN_DISK > 0 )); then
    PODMAN_FREE_GB=$(( (PODMAN_DISK - PODMAN_USED) / 1024 / 1024 / 1024 ))
    if (( PODMAN_FREE_GB < 15 )); then
      add_problem "podman's machine has ${PODMAN_FREE_GB} GB of disk left. The stack needs about 15 GB without the Elastic stack and 30 GB with it."
    elif (( PODMAN_FREE_GB < 30 )); then
      warn "podman's machine has ${PODMAN_FREE_GB} GB of disk left. That is enough without the Elastic stack; with it (install_eck) the stack needs about 30 GB."
    fi
  fi
fi

# The ports the cluster is published on, on this PC: something already
# listening on one (a web server, another cluster, Docker Desktop) stops the
# k3s container from starting, with a message that does not say why.
for port in 80 443 6443; do
  # Our own cluster, when it is already running, is what holds them.
  [[ "$K3S_EXISTS" != "true" ]] || break
  if python3 -c 'import socket,sys
s=socket.socket(); s.settimeout(1)
sys.exit(0 if s.connect_ex(("127.0.0.1", int(sys.argv[1]))) == 0 else 1)' "$port" 2>/dev/null; then
    add_problem "Port $port on this PC is already in use. The cluster needs 80, 443 and 6443: stop what is listening there."
  fi
done

# The stack file names this cluster to the install workflow.
if [[ ! -f "$REPO_ROOT/stacks/$CLUSTER.json" ]]; then
  warn "There is no stacks/$CLUSTER.json in this checkout. The install workflow needs one in your core-stack repo."
fi

# The runner's image, looked up now when a runner is certain to be made, so a
# failed lookup stops here and not after the cluster is up.
if ! podman container exists "$RUNNER_CONTAINER" 2>/dev/null; then
  if find_runner_image; then success "Runner image: $RUNNER_IMAGE"; else add_problem "$RUNNER_IMAGE_PROBLEM"; fi
fi

# The image cache: running, on the cluster's network, and not empty.
CACHE_HOSTS=""
if [[ "$IMAGE_CACHE" == "true" && "${PODMAN_ROOTLESS:-}" == "false" ]]; then
  if [[ "$(podman inspect "$REGISTRY_CONTAINER" --format '{{.State.Running}}' 2>/dev/null)" != "true" ]]; then
    add_problem "The image cache's registry $REGISTRY_CONTAINER is not running. Fill it first: image-cache.sh fill --release <name> (see the guide)."
  elif ! podman inspect "$REGISTRY_CONTAINER" --format '{{range $name, $_ := .NetworkSettings.Networks}}{{$name}} {{end}}' | grep -qw -- "$NETWORK"; then
    add_problem "The image cache's registry $REGISTRY_CONTAINER is not on the network $NETWORK. Remove it (image-cache.sh remove) and fill it again."
  else
    # The registries the cache has images from: the first part of each name.
    CACHE_HOSTS=$(podman exec "$REGISTRY_CONTAINER" wget -q -O - 'http://localhost:5000/v2/_catalog?n=1000' 2>/dev/null \
      | python3 -c 'import json, sys; print(" ".join(sorted({r.split("/")[0] for r in json.load(sys.stdin)["repositories"] if "/" in r})))' 2>/dev/null || true)
    if [[ -z "$CACHE_HOSTS" ]]; then
      add_problem "The image cache's registry $REGISTRY_CONTAINER holds no images. Fill it first: image-cache.sh fill --release <name> (see the guide)."
    else
      success "Image cache: $REGISTRY_CONTAINER, with images from: $CACHE_HOSTS."
      # Is the cache complete for this checkout's newest release? A gap is not
      # an error (k3s pulls a missing image from its own registry), but it is
      # said here, with the numbers, and not found out during the install. A
      # registry with no image in the cache at all is not asked first either.
      CACHE_RELEASE=$(ls -1 "$REPO_ROOT/release" 2>/dev/null | sort | tail -n 1 || true)
      if [[ -n "$CACHE_RELEASE" && -f "$REPO_ROOT/release/$CACHE_RELEASE/images.txt" ]]; then
        cache_line=$(bash "$SCRIPT_DIR/image-cache.sh" status --release "$CACHE_RELEASE" 2>/dev/null | grep -E '[0-9]+ images; [0-9]+ in the registry, [0-9]+ missing' | tail -n 1 || true)
        if [[ "$cache_line" =~ ([0-9]+)\ images\;\ ([0-9]+)\ in\ the\ registry,\ ([0-9]+)\ missing ]]; then
          if (( BASH_REMATCH[3] > 0 )); then
            warn "The image cache has ${BASH_REMATCH[2]} of release $CACHE_RELEASE's ${BASH_REMATCH[1]} images; ${BASH_REMATCH[3]} are missing and will be downloaded during the install. To fill it first, stop here (Ctrl-C) and run: image-cache.sh fill --release $CACHE_RELEASE
       List them: image-cache.sh status --release $CACHE_RELEASE"
          else
            success "The image cache holds all ${BASH_REMATCH[1]} images of release $CACHE_RELEASE."
          fi
        fi
      fi
    fi
  fi
fi

if [[ -n "$APP_SECRET_FILE" && ! -s "$APP_SECRET_FILE" ]]; then
  add_problem "--app-secret-file $APP_SECRET_FILE is not there or is empty."
fi

if [[ "$SKIP_HEADLAMP" == "true" ]]; then
  success "Headlamp: off in the stack file (\"install_headlamp\": false). Nothing is asked of Azure."
else
  # The one script Headlamp sign-in needs, from the identity bootstrap. With
  # no checkout of that repo beside this one, it is downloaded: one file, at
  # the commit this release was tested with, read from GitHub without a
  # sign-in. Kept in the work folder, so a later run does not download again.
  if [[ "$IDENTITY_BOOTSTRAP_DOWNLOAD" == "true" && ! -s "$IDENTITY_BOOTSTRAP" ]]; then
    BOOTSTRAP_URL="https://raw.githubusercontent.com/$IDENTITY_BOOTSTRAP_REPO/$IDENTITY_BOOTSTRAP_REF/entra/headlamp-oidc/create-headlamp-app.sh"
    mkdir -p "$(dirname "$IDENTITY_BOOTSTRAP")"
    if python3 -c 'import sys,urllib.request
r=urllib.request.Request(sys.argv[1],headers={"User-Agent":"core-stack-k3s-setup"})
d=urllib.request.urlopen(r,timeout=60).read()
if not d.startswith(b"#!"): sys.exit(1)
open(sys.argv[2],"wb").write(d)' "$BOOTSTRAP_URL" "$(native_path "$IDENTITY_BOOTSTRAP")" 2>/dev/null; then
      success "Downloaded create-headlamp-app.sh from $IDENTITY_BOOTSTRAP_REPO (commit ${IDENTITY_BOOTSTRAP_REF:0:7})."
    else
      rm -f "$IDENTITY_BOOTSTRAP"
    fi
  fi
  if [[ ! -s "$IDENTITY_BOOTSTRAP" ]]; then
    add_problem "The identity bootstrap's script for Headlamp sign-in could not be had: $IDENTITY_BOOTSTRAP
      It is downloaded from https://github.com/$IDENTITY_BOOTSTRAP_REPO when this PC can reach GitHub.
      Or check that repo out and pass --identity-bootstrap <path to entra/headlamp-oidc/create-headlamp-app.sh>.
      Or, to go without Headlamp, set \"install_headlamp\": false in stacks/$CLUSTER.json, commit and push."
  elif ! grep -q -- '--kube-namespace' "$IDENTITY_BOOTSTRAP"; then
    add_problem "$IDENTITY_BOOTSTRAP is too old: it has no --kube-namespace option. Update that checkout."
  fi
  if ! command -v az >/dev/null 2>&1; then
    add_problem "The stack file installs Headlamp, and the Azure CLI (az) was not found. Headlamp's sign-in is two applications in an Entra tenant you administer.
      With such a tenant: install the Azure CLI, then  az login --allow-no-subscriptions
      Without one: set \"install_headlamp\": false in stacks/$CLUSTER.json, commit and push."
  elif ! AZ_TENANT=$(az account show --query tenantId --output tsv 2>/dev/null) || [[ -z "$AZ_TENANT" ]]; then
    add_problem "The stack file installs Headlamp, and the Azure CLI is not signed in. Headlamp's sign-in is two applications in an Entra tenant you administer.
      With such a tenant:  az login --allow-no-subscriptions
        That sign-in is the Azure CLI's own, kept by it on this PC. This setup uses it to make
        the two applications and nothing else; it can do in the tenant whatever your account can.
      Without one: set \"install_headlamp\": false in stacks/$CLUSTER.json, commit and push."
  else
    success "Azure: tenant $AZ_TENANT."
  fi
fi

[[ -z "$PROBLEMS" ]] || error "Fix these, then run again. Nothing was made.
$PROBLEMS"

mkdir -p "$WORK_DIR"
chmod 700 "$WORK_DIR" 2>/dev/null || true
KUBECONFIG_FILE="$WORK_DIR/kubeconfig"
export KUBECONFIG
KUBECONFIG="$(native_path "$KUBECONFIG_FILE")"

# =============================================================================
# 2. K3S
# =============================================================================

# k3s's registry settings for the image cache: for each registry the cache
# has images from, ask the cache first. The cache stores an image under its
# registry's name, so the path gets that name in front. What the cache does
# not have, k3s pulls from the registry itself, as it would without this.
REGISTRIES_FILE="$WORK_DIR/registries.yaml"
write_registries() {
  local host
  {
    echo "# Written by setup.sh. See image-cache.sh."
    echo "mirrors:"
    for host in $CACHE_HOSTS; do
      printf '  "%s":\n' "$host"
      printf '    endpoint:\n      - "http://%s:5000"\n' "$REGISTRY_CONTAINER"
      printf '    rewrite:\n      "^(.*)$": "%s/$1"\n' "$host"
    done
    # The registry under its own name: an image pushed to it (the example
    # app's, loaded by the runner) is pulled as gom-registry:5000/<name>. It
    # answers on plain HTTP, which k3s uses only when told so here.
    printf '  "%s:5000":\n' "$REGISTRY_CONTAINER"
    printf '    endpoint:\n      - "http://%s:5000"\n' "$REGISTRY_CONTAINER"
  } > "$REGISTRIES_FILE"
}

# Start the k3s container. Extra arguments go to "k3s server".
start_k3s() {
  local cache_args=()
  [[ "$IMAGE_CACHE" != "true" ]] || cache_args=(--private-registry "$REGISTRIES_PATH")
  # --network-alias: Argo CD's address also names this container on the
  # podman network, for the runner's deploy (section 7 has the whole story).
  podman create --name "$K3S_CONTAINER" --hostname k3s --network "$NETWORK" --privileged \
    --network-alias "$CLUSTER-argocd-argocd-web-ui.$DNS_ZONE" \
    -p 80:80 -p 443:443 -p 6443:6443 \
    -v "$K3S_VOLUME:/var/lib/rancher/k3s" \
    "$K3S_IMAGE" server \
    --disable=traefik --disable=metrics-server \
    --node-label sku=general \
    --tls-san k3s --tls-san 127.0.0.1 \
    ${cache_args[@]+"${cache_args[@]}"} \
    "$@" >/dev/null
  # In before the first start, so k3s's own images come from the cache too.
  if [[ "$IMAGE_CACHE" == "true" ]]; then
    write_registries
    podman cp "$(native_path "$REGISTRIES_FILE")" "$K3S_CONTAINER:$REGISTRIES_PATH"
  fi
  podman start "$K3S_CONTAINER" >/dev/null
}

# Wait for the API server, then the node. On failure show k3s's own last
# lines: a bad API server setting only shows there.
wait_for_k3s() {
  local ready="false"
  for _ in $(seq 1 90); do
    if podman exec "$K3S_CONTAINER" kubectl get --raw /readyz >/dev/null 2>&1; then ready="true"; break; fi
    sleep 2
  done
  if [[ "$ready" != "true" ]]; then
    podman logs --tail 30 "$K3S_CONTAINER" >&2 2>&1 || true
    error "k3s did not become ready in 3 minutes. Its last lines are above."
  fi
  podman exec "$K3S_CONTAINER" kubectl wait --for=condition=Ready node --all --timeout=180s >/dev/null \
    || error "The k3s node did not become Ready."
}

info "k3s"
podman network exists "$NETWORK" 2>/dev/null || podman network create "$NETWORK" >/dev/null
# Set when the k3s container is made in this run: the runner shares its
# network, so it then has to be made again too (section 7).
K3S_MADE="false"
if [[ "$K3S_EXISTS" == "true" ]]; then
  if [[ "$(podman inspect "$K3S_CONTAINER" --format '{{.State.Running}}' 2>/dev/null)" != "true" ]]; then
    podman start "$K3S_CONTAINER" >/dev/null || error "The k3s container is there but does not start. See: podman logs $K3S_CONTAINER"
  fi
  success "The k3s container is already there; kept."
else
  # A volume left without its container keeps the sign-in setting file; the
  # API server is told of it again only in section 4.
  start_k3s
  K3S_MADE="true"
fi
wait_for_k3s

# The kubeconfig k3s writes already names https://127.0.0.1:6443, which is
# the published port. It is the cluster's admin credential.
( umask 077; podman exec "$K3S_CONTAINER" cat /etc/rancher/k3s/k3s.yaml > "$KUBECONFIG_FILE" )
kubectl get --raw /version | grep -q '+k3s' || error "kubectl does not reach the new cluster with $KUBECONFIG_FILE."
success "k3s is running. Kubeconfig: $KUBECONFIG_FILE"

# =============================================================================
# 3. THE LOCAL SECRET STORE AND THE GITHUB APP
# =============================================================================
info "Secret store namespace $SECRETS_NAMESPACE"
if kubectl get namespace "$SECRETS_NAMESPACE" >/dev/null 2>&1; then
  success "Already there."
else
  kubectl create namespace "$SECRETS_NAMESPACE" >/dev/null
  success "Created."
fi

info "GitHub App for the CD repo"
APP_ARGS=(--cd-repo "$CD_REPO" --namespace "$SECRETS_NAMESPACE" --kubeconfig "$KUBECONFIG")
CHECK_APP=(python3 "$(native_path "$SCRIPT_DIR/check-cluster.py")" "${APP_ARGS[@]}" --cluster "$CLUSTER" --only app)
if kubectl get secret global-cd-repo-secret --namespace "$SECRETS_NAMESPACE" >/dev/null 2>&1 && [[ "$REPLACE_APP" == "true" ]]; then
  # Only when asked, and only after a yes: the stored key cannot be read back
  # from GitHub, so what is replaced is gone.
  warn "--replace-app: a new GitHub App is made and put in place of the one in global-cd-repo-secret. The stored key is gone for good afterwards. Delete the old App on GitHub yourself when this is done."
  if [[ "$ASSUME_YES" != "true" ]]; then
    [[ -t 0 ]] || error "--replace-app needs your yes: run it at a terminal, or with --yes."
    read -r -p "Replace the stored App? Type yes to go on: " REPLY_APP || REPLY_APP=""
    [[ "$REPLY_APP" == "yes" ]] || error "Not replaced. Nothing was changed."
  fi
  REPLACE_ARGS=("${APP_ARGS[@]}" --replace)
  [[ -z "$ORG" ]] || REPLACE_ARGS+=(--org "$ORG")
  python3 "$(native_path "$SCRIPT_DIR/create-app.py")" "${REPLACE_ARGS[@]}" \
    || error "The GitHub App was not set up. Fix what it reports and run this again."
elif kubectl get secret global-cd-repo-secret --namespace "$SECRETS_NAMESPACE" >/dev/null 2>&1; then
  # Never written over: it holds the App's private key, shown only once. But
  # "it is there" is not "it works": ask GitHub.
  CHECK_RC=0
  "${CHECK_APP[@]}" || CHECK_RC=$?
  if [[ "$CHECK_RC" == 3 ]]; then
    # Installed again on GitHub: the key is the same, the installation is new.
    UPDATE_ID="$ASSUME_YES"
    if [[ "$UPDATE_ID" != "true" && -t 0 ]]; then
      read -r -p "Write the App's new installation id into global-cd-repo-secret? The key is not changed. (y/n) " REPLY_APP || REPLY_APP=""
      [[ "$REPLY_APP" == "y" || "$REPLY_APP" == "yes" ]] && UPDATE_ID="true"
    fi
    [[ "$UPDATE_ID" == "true" ]] || error "The stored GitHub App names an old installation, and it was not changed. Run this again and answer y, or see above."
    "${CHECK_APP[@]}" --update-installation-id \
      || error "The stored GitHub App still does not work. See above."
  elif [[ "$CHECK_RC" != 0 ]]; then
    error "The GitHub App the cluster has stored does not work. What is wrong, and how to put it right, is above."
  fi
  success "global-cd-repo-secret is in the store and GitHub accepts it; kept. No App was created."
elif [[ -n "$APP_SECRET_FILE" ]]; then
  # A Secret saved from an earlier cluster: keep its values, give it this
  # store's name and namespace, and drop everything the old cluster added.
  NAMESPACE="$SECRETS_NAMESPACE" python3 -c "
import json, os, sys
old = json.load(open(sys.argv[1], encoding='utf-8'))
data = old.get('data') or {}
missing = [k for k in ('data.githubAppID', 'data.githubAppInstallationID', 'data.githubAppPrivateKey') if not data.get(k)]
if missing:
    sys.exit('the file has no ' + ', '.join(missing))
print(json.dumps({'apiVersion': 'v1', 'kind': 'Secret', 'type': 'Opaque',
                  'metadata': {'name': 'global-cd-repo-secret', 'namespace': os.environ['NAMESPACE']},
                  'data': data}))
" "$(native_path "$APP_SECRET_FILE")" | kubectl apply --filename - >/dev/null \
    || error "Could not load the App's Secret from $APP_SECRET_FILE."
  success "Loaded global-cd-repo-secret from $APP_SECRET_FILE. No App was created."
else
  NEW_ARGS=("${APP_ARGS[@]}")
  [[ -z "$ORG" ]] || NEW_ARGS+=(--org "$ORG")
  python3 "$(native_path "$SCRIPT_DIR/create-app.py")" "${NEW_ARGS[@]}" \
    || error "The GitHub App was not set up. Fix what it reports and run this again."
fi

# The same App a second time, where the core stack's deploy runner set reads
# the App it registers with (install_arc in the stack file). Only an
# organization's App that may register runners; otherwise this says why not
# and stores nothing. Here, on every run, so the copy follows the App however
# it got into the store: made now, replaced, kept, or loaded from a file.
python3 "$(native_path "$SCRIPT_DIR/check-cluster.py")" "${APP_ARGS[@]}" --cluster "$CLUSTER" --only runners \
  || warn "The App could not be stored for the deploy runner set. See above. Leave \"install_arc\": false in the stack file until it is."

# =============================================================================
# 4. HEADLAMP SIGN-IN
# =============================================================================
if [[ "$SKIP_HEADLAMP" == "true" ]]; then
  info "Headlamp sign-in: not set up (the stack file has \"install_headlamp\": false)"
else
  info "Entra applications for Headlamp"
  # Stand-alone: with no EKSMANAGER_* settings the bootstrap talks to no
  # server. It writes global-headlamp-oidc and global-headlamp-patch-url to
  # the local store.
  if [[ "$RENEW_HEADLAMP" != "true" ]] \
     && kubectl get secret global-headlamp-oidc --namespace "$SECRETS_NAMESPACE" >/dev/null 2>&1 \
     && kubectl get secret global-headlamp-patch-url --namespace "$SECRETS_NAMESPACE" >/dev/null 2>&1; then
    success "global-headlamp-oidc and global-headlamp-patch-url are already in the store; kept. (--renew-headlamp mints new ones.)"
  else
    BOOTSTRAP_ARGS=(--kube-namespace "$SECRETS_NAMESPACE")
    [[ "$RENEW_HEADLAMP" != "true" ]] || BOOTSTRAP_ARGS+=(--renew)
    env -u EKSMANAGER_API_URL -u EKSMANAGER_COGNITO_URL -u EKSMANAGER_CLIENT_ID -u EKSMANAGER_CLIENT_SECRET \
      bash "$IDENTITY_BOOTSTRAP" "${BOOTSTRAP_ARGS[@]}" \
      || error "The identity bootstrap failed. Fix what it reports and run this again.
       If it says an application already has a client secret that no store
       holds, the applications are left from an earlier cluster: run this
       again with --renew-headlamp."
  fi

  # Each value is stored as base64 text, and Kubernetes adds its own layer.
  store_value() {
    kubectl get secret global-headlamp-oidc --namespace "$SECRETS_NAMESPACE" --output json \
      | KEY="data.$1" python3 -c "
import base64, json, os, sys
v = json.load(sys.stdin)['data'][os.environ['KEY']]
print(base64.b64decode(base64.b64decode(v)).decode())
"
  }
  OIDC_CLIENT_ID=$(store_value clientID)
  OIDC_ISSUER=$(store_value issuerURL)
  [[ -n "$OIDC_CLIENT_ID" && -n "$OIDC_ISSUER" ]] || error "global-headlamp-oidc has no client ID or issuer URL."

  info "k3s: accept sign-in from $OIDC_ISSUER"
  # The same as an EKS cluster's identity provider: the ID token, the Headlamp
  # application as the audience, the user from preferred_username and the
  # groups from the groups claim, neither with a prefix. One addition, for a
  # test cluster only: every user is also put in the group $ENTRA_GROUP,
  # which the binding below makes cluster-admin.
  AUTHN_WANTED=$(cat <<AUTHN
apiVersion: apiserver.config.k8s.io/v1
kind: AuthenticationConfiguration
jwt:
  - issuer:
      url: "$OIDC_ISSUER"
      audiences:
        - "$OIDC_CLIENT_ID"
    claimMappings:
      username:
        claim: preferred_username
        prefix: ""
      groups:
        expression: '(has(claims.groups) ? claims.groups : []) + ["$ENTRA_GROUP"]'
AUTHN
)
  # Already told, with the same issuer and application? Then k3s is left
  # running: making the container again is only needed when this changes.
  AUTHN_HAVE=$(podman exec "$K3S_CONTAINER" cat "$AUTHN_CONFIG_PATH" 2>/dev/null || true)
  if [[ "$AUTHN_HAVE" == "$AUTHN_WANTED" ]] \
     && podman inspect "$K3S_CONTAINER" --format '{{join .Config.Cmd " "}}' 2>/dev/null | grep -q -- "authentication-config=$AUTHN_CONFIG_PATH"; then
    success "k3s already has the sign-in setting; not restarted."
  else
    printf '%s\n' "$AUTHN_WANTED" | podman exec -i "$K3S_CONTAINER" sh -c "cat > $AUTHN_CONFIG_PATH"

    # The setting is an argument of "k3s server", so the container is made
    # again. The volume keeps the cluster, its certificates and the file above.
    # The runner shares this container's network: it is made again in section 7.
    podman rm --force "$RUNNER_CONTAINER" >/dev/null 2>&1 || true
    podman rm --force "$K3S_CONTAINER" >/dev/null
    start_k3s "--kube-apiserver-arg=authentication-config=$AUTHN_CONFIG_PATH"
    K3S_MADE="true"
    wait_for_k3s
    success "k3s restarted with the sign-in setting."
  fi

  cat <<RBAC | kubectl apply --filename - >/dev/null
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRoleBinding
metadata:
  name: gom-local-entra-users-admin
subjects:
  - kind: Group
    apiGroup: rbac.authorization.k8s.io
    name: "$ENTRA_GROUP"
roleRef:
  kind: ClusterRole
  apiGroup: rbac.authorization.k8s.io
  name: cluster-admin
RBAC
  success "Every user who signs in through the Entra application is a cluster admin. A test cluster only."
fi

# =============================================================================
# 5. THE ZONE CERTIFICATE
# =============================================================================
info "Certificate for *.$DNS_ZONE"
CERT_SECRET="${ZONE_PREFIX}-dns-zone-certs"
CERT_TMP="$(mktemp -d)"
trap 'rm -rf "$CERT_TMP"' EXIT
(
  cd "$CERT_TMP"
  # mkcert keeps a certificate authority of its own for this PC (it makes one
  # the first time it runs) and signs with it. "mkcert -install" adds that
  # authority to the PC's trusted list, which is what stops the browser
  # warning. It may ask you to confirm, or for your password.
  if [[ "$NO_TRUST" == "true" ]]; then
    warn "--no-trust: mkcert's authority is not added to the trusted list. The browser will warn at each address."
  elif mkcert -install >/dev/null 2>&1; then
    success "mkcert's certificate authority is trusted on this PC."
  else
    warn "mkcert could not add its authority to the trusted list. The setup goes on; the browser will warn at each address. Try later: mkcert -install"
  fi
  # The certificate's private key is removed with the folder when this script
  # ends.
  CAROOT="$(mkcert -CAROOT 2>/dev/null | tr -d '\r')"
  if command -v cygpath >/dev/null 2>&1; then CAROOT="$(cygpath -u "$CAROOT")"; fi
  [[ -f "$CAROOT/rootCA.pem" ]] || error "mkcert's authority was not found in '$CAROOT'."
  cp "$CAROOT/rootCA.pem" ca.crt
  # A certificate already stored, and signed by the authority this PC has
  # now, is kept. One from another authority (mkcert was set up again since)
  # is no use to this PC's browser and is replaced.
  STORED_CA=$(kubectl get secret "$CERT_SECRET" --namespace "$SECRETS_NAMESPACE" --output 'jsonpath={.data.ca\.crt}' 2>/dev/null | base64 -d 2>/dev/null | tr -d '\r' || true)
  if [[ -n "$STORED_CA" && "$STORED_CA" == "$(tr -d '\r' < ca.crt)" ]]; then
    echo kept > state
    exit 0
  fi
  [[ -z "$STORED_CA" ]] || echo replaced > state
  mkcert -cert-file tls.crt -key-file tls.key "*.$DNS_ZONE" "$DNS_ZONE" >/dev/null 2>&1 \
    || error "mkcert could not make the certificate."
  # The shape the Let's Encrypt pipelines store: raw PEM under tls.crt,
  # tls.key and ca.crt. Only the authority's certificate goes in, never its
  # key.
  kubectl create secret generic "$CERT_SECRET" --namespace "$SECRETS_NAMESPACE" \
    --from-file=tls.crt=tls.crt --from-file=tls.key=tls.key --from-file=ca.crt=ca.crt \
    --dry-run=client --output yaml | kubectl apply --filename - >/dev/null
)
case "$(cat "$CERT_TMP/state" 2>/dev/null || true)" in
  kept)     success "$CERT_SECRET is already stored, signed by this PC's authority; kept." ;;
  replaced) success "$CERT_SECRET was from another authority; replaced with one this PC trusts." ;;
  *)        success "Stored as $CERT_SECRET." ;;
esac

# =============================================================================
# 6. ARGO CD
# =============================================================================
info "Argo CD (Terraform)"
# Once the core stack is installed, Argo CD looks after itself (its own
# Application, with the routes and settings the stack gave it). Terraform's
# install is the plain one from before that and would undo them.
if kubectl get applications.argoproj.io argo-cd --namespace argocd >/dev/null 2>&1; then
  success "The core stack already manages Argo CD; left as it is."
else
(
  cd "$TF_DIR"
  terraform init -input=false >/dev/null
  terraform apply -input=false -auto-approve \
    -var "kubeconfig=$KUBECONFIG" \
    -var "cluster_name=$CLUSTER" \
    -var "cd_repo_url=https://github.com/$CD_REPO.git" \
    -var "dns_zone=$DNS_ZONE" \
    -var "zone_prefix=$ZONE_PREFIX"
) || error "Terraform failed. Its messages are above. Fix what it reports and run this again."
success "Argo CD is installed."
fi

# Does the stored admin password sign in, and can Argo CD read the CD repo?
# Told, never fatal: the install itself talks to Argo CD through kubectl.
# First, Argo CD's own copy of the GitHub App (argocd/repo-secret) is put in
# step with the secret store when the two differ (--sync-argocd-copy):
# Terraform writes that copy once and never again, and External Secrets takes
# it over only when the core stack is installed. Without this, an App replaced
# before the first install (--replace-app, or a new installation id) would
# leave Argo CD with the old one, and the install could never sync.
info "Argo CD sign-in"
python3 "$(native_path "$SCRIPT_DIR/check-cluster.py")" "${APP_ARGS[@]}" --cluster "$CLUSTER" --only argocd --sync-argocd-copy \
  || warn "Argo CD's sign-in could not be checked. See above."

# =============================================================================
# 7. THE RUNNER
# =============================================================================
info "Runner $RUNNER_NAME on $CORE_STACK_REPO"
# GOM_LOCAL_CLUSTER marks this runner as a local test cluster's: no cloud
# sign-in, and the kubeconfig from the file named beside it. The workflows
# check it against the stack file, which says "cloud": "local", and stop when
# the two disagree.
# GOM_LOCAL_SECRETS_NAMESPACE names the secret store: the workflows read the
# GitHub App's key from it (install-component.yml, and a deploy with
# gitopsmanager/k8s-deploy), and a deploy reads Argo CD's admin password, so
# no copy of either is kept on GitHub.
#
# The runner registers on its first start only (.runner is the file config.sh
# leaves). The registration token lasts an hour, so registering again on a
# later start, after a reboot, would fail and the runner would never come back.
#
# The runner shares the k3s container's network (--network container:). A
# deploy signs in to Argo CD at https://<cluster>-argocd-argocd-web-ui.<zone>,
# and curl answers every name ending in .localhost with 127.0.0.1 itself,
# without asking DNS. With the network shared, 127.0.0.1:443 in the runner is
# k3s's own port 443, Traefik, so the address works there as it does on the
# PC. An older curl that does ask DNS gets the same container through the
# alias start_k3s gave it. The other names the runner uses (k3s, gom-registry)
# still resolve: it has the k3s container's DNS settings too.
#
# The cost: the runner must start after k3s, and be started again whenever
# the k3s container is: podman start k3s && podman restart gom-runner.
#
# On a later run the runner is kept when it is there and k3s was not made
# again in this run. Otherwise it is made again and registers under the same
# name (--replace).
RUNNER_KEPT="false"
if [[ "$K3S_MADE" != "true" ]] && podman container exists "$RUNNER_CONTAINER" 2>/dev/null; then
  RUNNER_KEPT="true"
  if [[ "$(podman inspect "$RUNNER_CONTAINER" --format '{{.State.Running}}' 2>/dev/null)" != "true" ]]; then
    podman start "$RUNNER_CONTAINER" >/dev/null || RUNNER_KEPT="false"
  fi
fi
RUNNER_TMP="$(mktemp -d)"
trap 'rm -rf "$CERT_TMP" "$RUNNER_TMP"' EXIT

# The runner says "Listening for Jobs" once GitHub has accepted it. Its own
# log is the only place this script can see that: it has no GitHub sign-in to
# ask with. Counted, because a runner started again says it again.
runner_listens() { podman logs "$RUNNER_CONTAINER" 2>&1 | grep -c "Listening for Jobs" || true; }
runner_runs() { [[ "$(podman inspect "$RUNNER_CONTAINER" --format '{{.State.Running}}' 2>/dev/null)" == "true" ]]; }

# Wait for the runner to say it once more than $1 times. Sets RUNNER_STATE:
# online, stopped (its container ended: a refused code ends it) or slow.
wait_for_runner() {
  local before="$1"
  RUNNER_STATE="slow"
  for _ in $(seq 1 45); do
    if (( $(runner_listens) > before )); then RUNNER_STATE="online"; return; fi
    if ! runner_runs; then RUNNER_STATE="stopped"; return; fi
    sleep 4
  done
}

# Ask for a runner registration code. Sets RUNNER_TOKEN, or leaves it empty
# and says why. The code is not shown and not kept.
RUNNER_PAGE="https://github.com/$CORE_STACK_REPO/settings/actions/runners/new"
read_runner_code() {
  RUNNER_TOKEN=""
  read -r -s -p "Paste the code and press Enter (it is not shown): " RUNNER_TOKEN || true
  echo
  # The whole config line was pasted: keep what follows --token.
  if [[ "$RUNNER_TOKEN" == *--token* ]]; then RUNNER_TOKEN="${RUNNER_TOKEN##*--token}"; fi
  RUNNER_TOKEN="${RUNNER_TOKEN//[$'\r\n\t ']/}"
  if [[ -z "$RUNNER_TOKEN" ]]; then
    echo "       Nothing was pasted."
  elif [[ "$RUNNER_TOKEN" == github_pat_* || "$RUNNER_TOKEN" == gh[pousr]_* ]]; then
    echo "       That is a personal access token or a sign-in token, not a runner registration code. It was not used. The code wanted is the one after --token on the page."
    RUNNER_TOKEN=""
  elif [[ ! "$RUNNER_TOKEN" =~ ^[A-Z0-9]{20,60}$ ]]; then
    echo "       That does not look like a runner registration code (capital letters and digits only). It was not used."
    RUNNER_TOKEN=""
  fi
}

# Make the runner container with the code and start it. The code is used by
# the runner's own config.sh, once, and then dropped.
make_runner() {
  podman rm --force "$RUNNER_CONTAINER" >/dev/null 2>&1 || true
  podman create --name "$RUNNER_CONTAINER" --network "container:$K3S_CONTAINER" \
    -e GOM_LOCAL_CLUSTER=true \
    -e GOM_LOCAL_KUBECONFIG=/home/runner/gom/kubeconfig \
    -e "GOM_LOCAL_SECRETS_NAMESPACE=$SECRETS_NAMESPACE" \
    -e "RUNNER_TOKEN=$1" \
    "$RUNNER_IMAGE" bash -c \
    "cd /home/runner && { [ -f .runner ] || ./config.sh --unattended --url https://github.com/$CORE_STACK_REPO --token \"\$RUNNER_TOKEN\" --name $RUNNER_NAME --labels $RUNNER_LABEL --replace; } && unset RUNNER_TOKEN && exec ./run.sh" >/dev/null

  # The runner reaches the cluster by its container name on the podman network.
  mkdir -p "$RUNNER_TMP/gom"
  sed 's#https://127\.0\.0\.1:6443#https://k3s:6443#' "$KUBECONFIG_FILE" > "$RUNNER_TMP/gom/kubeconfig"
  podman cp "$(native_path "$RUNNER_TMP/gom")" "$RUNNER_CONTAINER:/home/runner/"
  podman start "$RUNNER_CONTAINER" >/dev/null
  podman exec --user 0 "$RUNNER_CONTAINER" chown -R runner:runner /home/runner/gom >/dev/null 2>&1 || true
}

if [[ "$RUNNER_KEPT" == "true" ]]; then
  # Already registered: it keeps its own registration, so no code is asked for.
  if runner_runs && (( $(runner_listens) > 0 )); then
    success "The runner container is already there and listening; kept."
  else
    warn "The runner container is already there, but its log does not show it listening for jobs. If the install's jobs stay queued, remove it (podman rm --force $RUNNER_CONTAINER) and run this again."
  fi
else
  # A runner that was there when the checks ran is being made again (k3s
  # was): its image is looked up here.
  find_runner_image || error "$RUNNER_IMAGE_PROBLEM"
  echo ""
  echo "  The runner has to be registered on $CORE_STACK_REPO, and only you can"
  echo "  allow that. GitHub's \"New self-hosted runner\" page opens (you need"
  echo "  admin rights on the repo to see it). Nothing on the page has to be run."
  echo ""
  echo "  Under \"Configure\", find the line that ends with --token and a code of"
  echo "  capital letters and digits:"
  echo ""
  echo "      ./config.sh --url https://github.com/$CORE_STACK_REPO --token ABCDEFGHIJKLMNOPQRSTUVWXYZ123"
  echo ""
  echo "  Copy the code after --token (or the whole line: the code is picked out)."
  echo "  It is used straight away. It can only register a runner on this repo,"
  echo "  and GitHub stops accepting it after an hour: if it is refused, reload"
  echo "  the page for a new one."
  echo ""
  echo "  The page, if the browser does not open:"
  echo "    $RUNNER_PAGE"
  echo ""
  if [[ -t 0 ]]; then read -r -p "Press Enter to open the browser. " _ || true; fi
  open_url "$RUNNER_PAGE"

  RUNNER_STATE=""
  RUNNER_TRIES=3
  for attempt in $(seq 1 "$RUNNER_TRIES"); do
    read_runner_code
    if [[ -n "$RUNNER_TOKEN" ]]; then
      make_runner "$RUNNER_TOKEN"
      unset RUNNER_TOKEN
      echo "       Registering the runner ..."
      wait_for_runner 0
      [[ "$RUNNER_STATE" != "online" ]] || break
      if [[ "$RUNNER_STATE" == "slow" ]]; then
        podman logs --tail 20 "$RUNNER_CONTAINER" >&2 2>&1 || true
        error "The runner did not come online in 3 minutes. Its last lines are above."
      fi
      # Its container ended. A refused code is the usual reason, and the
      # runner's own lines say so: GitHub's answer to the registration (Http
      # response code: NotFound, Forbidden, Unauthorized ...). Anything else
      # is the runner itself failing to start, which a new code cannot fix.
      RUNNER_LAST="$(podman logs --tail 30 "$RUNNER_CONTAINER" 2>&1 || true)"
      if ! grep -qiE 'Http response code|runner-registration|registration token|NotFound|Forbidden|Unauthorized' <<<"$RUNNER_LAST"; then
        tail -n 20 <<<"$RUNNER_LAST" | sed 's/^/       | /' >&2
        error "The runner stopped before it registered, and its lines above do not say GitHub refused the code: the runner itself did not start. The image is $RUNNER_IMAGE on $(podman info --format '{{.Host.Arch}}' 2>/dev/null || echo 'an unknown architecture'). To try another image: --runner-image <image>."
      fi
      tail -n 6 <<<"$RUNNER_LAST" | sed 's/^/       | /'
      echo "       GitHub did not accept that code for $CORE_STACK_REPO. It may be over an hour old, copied in part, or from another repo's page."
    fi
    if (( attempt < RUNNER_TRIES )); then
      echo "       Reload the page for a new code and paste it:"
      echo "         $RUNNER_PAGE"
      echo ""
    fi
  done
  if [[ "$RUNNER_STATE" != "online" ]]; then
    podman rm --force "$RUNNER_CONTAINER" >/dev/null 2>&1 || true
    error "No code was accepted in $RUNNER_TRIES tries, so the runner is not registered. Everything made so far is kept: run this again to come straight back to this step."
  fi
  success "The runner is online with the label $RUNNER_LABEL."
fi

# mkcert's authority into the runner's own trusted list, so a deploy checks
# Argo CD's certificate like any public one and needs no CA secret. Only the
# authority's certificate is copied, never a key.
if podman cp "$(native_path "$CERT_TMP/ca.crt")" "$RUNNER_CONTAINER:/tmp/gom-local-ca.crt" >/dev/null 2>&1 \
   && podman exec --user 0 "$RUNNER_CONTAINER" sh -c \
        'install -m 0644 /tmp/gom-local-ca.crt /usr/local/share/ca-certificates/gom-local-ca.crt && update-ca-certificates' >/dev/null 2>&1; then
  success "The runner trusts the certificate's authority."
else
  warn "Could not add the certificate's authority to the runner's trusted list. A deploy from this runner (the example app) will refuse Argo CD's certificate."
fi

# --- Summary -----------------------------------------------------------------
echo ""
echo "============================================================"
echo " The local cluster $CLUSTER is ready for the core stack"
echo "============================================================"
echo " Kubeconfig:   $KUBECONFIG_FILE"
echo " Secret store: namespace $SECRETS_NAMESPACE"
echo " Runner:       $RUNNER_NAME ($RUNNER_LABEL) on $CORE_STACK_REPO"
if [[ "$IMAGE_CACHE" == "true" ]]; then
  echo " Image cache:  $REGISTRY_CONTAINER, asked first for: $CACHE_HOSTS"
fi
echo " Argo CD:      user admin; password in the Secret $CLUSTER-argocd-admin-secret,"
echo "               namespace $SECRETS_NAMESPACE. Deploys read it there."
echo " Example app:  on when the stack file has \"install_example_app\": true;"
echo "               then https://$CLUSTER-python-hello-python-hello.$DNS_ZONE"
if [[ "$SKIP_HEADLAMP" == "true" ]]; then
  echo " Headlamp:     off in the stack file (\"install_headlamp\": false)."
else
  echo " Headlamp:     Entra application $OIDC_CLIENT_ID;"
  echo "               every user who signs in is a cluster admin."
fi
echo ""
echo " Next:"
echo "   1. Install the stack. On GitHub, open"
echo "        https://github.com/$CORE_STACK_REPO/actions/workflows/install-core-stack.yml"
echo "      click \"Run workflow\", and give the cluster: $CLUSTER"
echo "      It reads stacks/$CLUSTER.json as it is in $CORE_STACK_REPO: commit and"
echo "      push any change to it first."
echo "   2. When it has passed, open the run on GitHub: its summary starts with"
echo "      every address the cluster serves (Addresses), then one line per"
echo "      component with a link to its log."
if [[ "$SKIP_HEADLAMP" != "true" ]]; then
  echo "      Headlamp is at https://$CLUSTER-headlamp-headlamp.$DNS_ZONE"
fi
if [[ "$NO_TRUST" == "true" ]]; then
  echo "      The certificate's authority is not trusted on this PC (--no-trust),"
  echo "      so the browser warns once for each. To trust it: mkcert -install"
else
  echo "      Restart a browser that was open during the setup, so it reads the"
  echo "      trusted list again."
fi
echo "============================================================"
