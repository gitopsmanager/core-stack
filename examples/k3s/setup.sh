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
#   1. Checks the tools, podman, and your sign-ins.
#   2. Starts k3s in a podman container and writes its kubeconfig.
#   3. Makes the namespace gom-local-secrets, the cluster's stand-in for a
#      cloud secret store, and puts the GitHub App for your CD repo in it
#      (create-app.py; two clicks in your browser).
#   4. Makes the two Entra applications Headlamp signs in with (the identity
#      bootstrap's create-headlamp-app.sh), then restarts k3s so its API
#      server accepts their tokens. Skipped with --skip-headlamp.
#   5. Makes a certificate for *.<zone> with mkcert and stores it. mkcert
#      signs it with a certificate authority of its own on this PC, and adds
#      that authority to the PC's trusted list so browsers do not warn.
#      --no-trust leaves the trusted list alone.
#   6. Installs Argo CD with Terraform (examples/k3s/terraform).
#   7. Registers a runner on your core-stack repo and starts it.
#
# No secret is copied to GitHub. A deploy from the runner (the example app)
# reads Argo CD's admin password from the secret store namespace itself.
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
CLUSTER="k3s-local"
DNS_ZONE="k3s.localhost"
ZONE_PREFIX="k3s"
RUNNER_LABEL="gom-local"
SKIP_HEADLAMP="false"
NO_TRUST="false"
RENEW_HEADLAMP="false"
# Always on: the image cache is part of the example, not an option.
IMAGE_CACHE="true"
IDENTITY_BOOTSTRAP=""
APP_SECRET_FILE=""
WORK_DIR="${GOM_K3S_WORK_DIR:-$HOME/.gom-k3s}"
# The k3s of this release. The release build reads the version from
# this line for the release's image list (release/<name>/images.txt).
K3S_IMAGE="docker.io/rancher/k3s:v1.36.5-k3s1"
RUNNER_IMAGE="ghcr.io/gitopsmanager/runner:2026.11.30"

usage() {
  cat <<'USAGE'
Usage:
  setup.sh --core-stack-repo <owner/name> --cd-repo <owner/name> [options]

  --core-stack-repo <owner/name>
                      Your copy of the core-stack repo, where the workflows
                      run and the runner is registered.
  --cd-repo <owner/name>
                      Your CD repo.
  --org <name>        Create the GitHub App under this organization. Needed
                      when the two repos belong to an organization and not to
                      your own account.

  --skip-headlamp     Do not make the Entra applications and do not set up
                      sign-in on the cluster. Use it when you have no Entra
                      tenant. Set "install_headlamp": false in the cluster's
                      stack file as well, or Headlamp's install fails.
  --renew-headlamp    The Entra applications already exist and their client
                      secrets are not in this cluster (a cluster made again
                      after a teardown): mint new ones. This stops Headlamp
                      sign-in on every other cluster that uses the same two
                      applications until its Headlamp is installed again.
  --identity-bootstrap <path>
                      create-headlamp-app.sh from a checkout of
                      gitopsmanager/gitopsmanager-identity-bootstrap. Default:
                      that repo checked out next to this one.
  --app-secret-file <file>
                      Use a GitHub App you already made: the file teardown.sh
                      --save-app-secret wrote. No App is created and nothing is
                      asked in the browser.

  --no-trust          Do not add mkcert's certificate authority to this PC's
                      trusted list. The certificate is made all the same, and
                      the browser warns at each address.

  --image-cache       Accepted and ignored: the image cache is always used.
                      Images come from the local registry gom-registry first,
                      and from their own registry only when it does not have
                      them. Fill it before this: image-cache.sh fill

  --cluster <name>    The cluster's name (default: k3s-local). The stack file
                      stacks/<name>.json must use the same name.
  --dns-zone <zone>   Default: k3s.localhost. Web addresses are
                      https://<name>.<zone>.
  --zone-prefix <p>   Default: k3s. Names the certificate's Secret.
  --runner-label <l>  Default: gom-local. The stack file's runs_on.
  --work-dir <dir>    Where the kubeconfig is written (default: ~/.gom-k3s, or
                      GOM_K3S_WORK_DIR).
  --k3s-image <image> Default: docker.io/rancher/k3s:v1.36.5-k3s1
  --runner-image <image>
                      Default: ghcr.io/gitopsmanager/runner:2026.11.30
  -h, --help          This text.

Needs: podman (a rootful machine), kubectl, helm, terraform 1.11 or newer, gh
(signed in), python3, mkcert, and, unless --skip-headlamp, the Azure CLI
signed in to the tenant the Entra applications go in. Creating the GitHub App
also needs openssl, which create-app.py finds beside git.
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
    --skip-headlamp)      SKIP_HEADLAMP="true"; shift ;;
    --renew-headlamp)     RENEW_HEADLAMP="true"; shift ;;
    --no-trust)           NO_TRUST="true"; shift ;;
    --image-cache)        IMAGE_CACHE="true"; shift ;;
    --identity-bootstrap) need_value "$1" "${2:-}"; IDENTITY_BOOTSTRAP="$2"; shift 2 ;;
    --app-secret-file)    need_value "$1" "${2:-}"; APP_SECRET_FILE="$2"; shift 2 ;;
    --cluster)            need_value "$1" "${2:-}"; CLUSTER="$2"; shift 2 ;;
    --dns-zone)           need_value "$1" "${2:-}"; DNS_ZONE="$2"; shift 2 ;;
    --zone-prefix)        need_value "$1" "${2:-}"; ZONE_PREFIX="$2"; shift 2 ;;
    --runner-label)       need_value "$1" "${2:-}"; RUNNER_LABEL="$2"; shift 2 ;;
    --work-dir)           need_value "$1" "${2:-}"; WORK_DIR="$2"; shift 2 ;;
    --k3s-image)          need_value "$1" "${2:-}"; K3S_IMAGE="$2"; shift 2 ;;
    --runner-image)       need_value "$1" "${2:-}"; RUNNER_IMAGE="$2"; shift 2 ;;
    -h|--help)            usage; exit 0 ;;
    *) echo "ERROR: Unknown argument: $1" >&2; usage >&2; exit 1 ;;
  esac
done

REPO_RE='^[A-Za-z0-9][A-Za-z0-9-]*/[A-Za-z0-9._-]+$'
[[ -n "$CORE_STACK_REPO" && -n "$CD_REPO" ]] || { echo "ERROR: --core-stack-repo and --cd-repo are required." >&2; usage >&2; exit 1; }
[[ "$CORE_STACK_REPO" =~ $REPO_RE ]] || error "--core-stack-repo '$CORE_STACK_REPO' is not in the form owner/name."
[[ "$CD_REPO" =~ $REPO_RE ]]         || error "--cd-repo '$CD_REPO' is not in the form owner/name."
[[ "$CLUSTER" =~ ^[a-z0-9][a-z0-9-]*$ ]]         || error "--cluster '$CLUSTER' is not a cluster name."
[[ "$DNS_ZONE" =~ ^[a-z0-9]([a-z0-9.-]*[a-z0-9])?$ ]] || error "--dns-zone '$DNS_ZONE' is not a DNS name."
[[ "$ZONE_PREFIX" =~ ^[a-z0-9][a-z0-9-]*$ ]]     || error "--zone-prefix '$ZONE_PREFIX' is not valid."
[[ "$RUNNER_LABEL" =~ ^[A-Za-z0-9][A-Za-z0-9_.-]*$ ]] || error "--runner-label '$RUNNER_LABEL' is not valid."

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
if [[ -z "$IDENTITY_BOOTSTRAP" ]]; then
  IDENTITY_BOOTSTRAP="$REPO_ROOT/../gitopsmanager-identity-bootstrap/entra/headlamp-oidc/create-headlamp-app.sh"
fi

# Git Bash on Windows rewrites arguments that look like Unix paths before a
# Windows program sees them: "kubectl get --raw /version" would ask for a
# file. Switch that off for the whole run, and hand real file paths to
# Windows programs in Windows form (native_path).
export MSYS_NO_PATHCONV=1
native_path() {
  if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf '%s' "$1"; fi
}

# =============================================================================
# 1. CHECKS -- all before anything is made
# =============================================================================
info "Checks"

PROBLEMS=""
K3S_EXISTS="false"
add_problem() { PROBLEMS="${PROBLEMS}${PROBLEMS:+
}  - $1"; }

# openssl is not in this list: only create-app.py uses it, and it looks
# beside git as well as on the PATH and says so itself when it finds none.
TOOLS="podman kubectl helm terraform gh python3 mkcert"
[[ "$SKIP_HEADLAMP" == "true" ]] || TOOLS="$TOOLS az"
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

# GitHub: signed in, and both repos visible.
if ! gh auth status --hostname github.com >/dev/null 2>&1; then
  add_problem "gh is not signed in to github.com. Run: gh auth login"
else
  for repo in "$CORE_STACK_REPO" "$CD_REPO"; do
    gh api "repos/$repo" --jq .full_name >/dev/null 2>&1 || add_problem "gh cannot see the repo $repo."
  done
  [[ -n "$PROBLEMS" ]] || success "GitHub: signed in, both repos visible."
fi

# The stack file names this cluster to the install workflow.
if [[ ! -f "$REPO_ROOT/stacks/$CLUSTER.json" ]]; then
  warn "There is no stacks/$CLUSTER.json in this checkout. The install workflow needs one in your core-stack repo."
else
  # What the stack file asks for and this run does not give it. Read from
  # this checkout: the install reads the copy in your core-stack repo.
  stack_wants() {
    python3 -c 'import json,sys
try: v=json.load(open(sys.argv[1],encoding="utf-8")).get(sys.argv[2])
except Exception: sys.exit(2)
sys.exit(0 if v is True else 1)' "$(native_path "$REPO_ROOT/stacks/$CLUSTER.json")" "$1" 2>/dev/null
  }
  if [[ "$IMAGE_CACHE" != "true" ]] && stack_wants install_example_app; then
    add_problem "stacks/$CLUSTER.json has \"install_example_app\": true, and that needs --image-cache: the example app's image is loaded into the registry $REGISTRY_CONTAINER. Run image-cache.sh fill and add --image-cache, or set it to false."
  fi
  if [[ "$SKIP_HEADLAMP" == "true" ]] && stack_wants install_headlamp; then
    warn "stacks/$CLUSTER.json has \"install_headlamp\": true, and this run has --skip-headlamp: Headlamp's install will fail unless the stack file, or the install's config, sets it to false."
  fi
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

if [[ "$SKIP_HEADLAMP" != "true" ]]; then
  if [[ ! -f "$IDENTITY_BOOTSTRAP" ]]; then
    add_problem "The identity bootstrap script was not found at $IDENTITY_BOOTSTRAP.
      Check out gitopsmanager/gitopsmanager-identity-bootstrap and pass
      --identity-bootstrap <path to entra/headlamp-oidc/create-headlamp-app.sh>,
      or pass --skip-headlamp."
  elif ! grep -q -- '--kube-namespace' "$IDENTITY_BOOTSTRAP"; then
    add_problem "$IDENTITY_BOOTSTRAP is too old: it has no --kube-namespace option. Update that checkout."
  fi
  if ! AZ_TENANT=$(az account show --query tenantId --output tsv 2>/dev/null) || [[ -z "$AZ_TENANT" ]]; then
    add_problem "The Azure CLI is not signed in. The Entra applications for Headlamp go in your tenant:
      az login --allow-no-subscriptions
      (or pass --skip-headlamp)"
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
if kubectl get secret global-cd-repo-secret --namespace "$SECRETS_NAMESPACE" >/dev/null 2>&1; then
  # Never written over: it holds the App's private key, shown only once.
  success "global-cd-repo-secret is already in the store; kept. No App was created."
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
  APP_ARGS=(--core-stack-repo "$CORE_STACK_REPO" --cd-repo "$CD_REPO"
            --namespace "$SECRETS_NAMESPACE" --kubeconfig "$KUBECONFIG")
  [[ -z "$ORG" ]] || APP_ARGS+=(--org "$ORG")
  python3 "$(native_path "$SCRIPT_DIR/create-app.py")" "${APP_ARGS[@]}" \
    || error "The GitHub App was not set up. Fix what it reports and run this again."
fi

# =============================================================================
# 4. HEADLAMP SIGN-IN
# =============================================================================
if [[ "$SKIP_HEADLAMP" == "true" ]]; then
  info "Headlamp sign-in: skipped (--skip-headlamp)"
  echo "       Set \"install_headlamp\": false in stacks/$CLUSTER.json."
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

# =============================================================================
# 7. THE RUNNER
# =============================================================================
info "Runner $RUNNER_NAME on $CORE_STACK_REPO"
# GOM_LOCAL_CLUSTER is what tells the workflows this is a local test cluster:
# no cloud sign-in, and the kubeconfig from the file named beside it.
# GOM_LOCAL_SECRETS_NAMESPACE names the secret store: a deploy
# (gitopsmanager/k8s-deploy) reads Argo CD's admin password from it, so no
# copy of the password is kept on GitHub.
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
if [[ "$RUNNER_KEPT" == "true" ]]; then
  success "The runner container is already there; kept."
else
podman rm --force "$RUNNER_CONTAINER" >/dev/null 2>&1 || true
RUNNER_TOKEN=$(gh api --method POST "repos/$CORE_STACK_REPO/actions/runners/registration-token" --jq .token) \
  || error "Could not get a runner registration token for $CORE_STACK_REPO. It needs admin rights on the repo."
podman create --name "$RUNNER_CONTAINER" --network "container:$K3S_CONTAINER" \
  -e GOM_LOCAL_CLUSTER=true \
  -e GOM_LOCAL_KUBECONFIG=/home/runner/gom/kubeconfig \
  -e "GOM_LOCAL_SECRETS_NAMESPACE=$SECRETS_NAMESPACE" \
  -e "RUNNER_TOKEN=$RUNNER_TOKEN" \
  "$RUNNER_IMAGE" bash -c \
  "cd /home/runner && { [ -f .runner ] || ./config.sh --unattended --url https://github.com/$CORE_STACK_REPO --token \"\$RUNNER_TOKEN\" --name $RUNNER_NAME --labels $RUNNER_LABEL --replace; } && unset RUNNER_TOKEN && exec ./run.sh" >/dev/null
unset RUNNER_TOKEN

# The runner reaches the cluster by its container name on the podman network.
mkdir -p "$RUNNER_TMP/gom"
sed 's#https://127\.0\.0\.1:6443#https://k3s:6443#' "$KUBECONFIG_FILE" > "$RUNNER_TMP/gom/kubeconfig"
podman cp "$(native_path "$RUNNER_TMP/gom")" "$RUNNER_CONTAINER:/home/runner/"
podman start "$RUNNER_CONTAINER" >/dev/null
podman exec --user 0 "$RUNNER_CONTAINER" chown -R runner:runner /home/runner/gom >/dev/null 2>&1 || true
fi

RUNNER_ONLINE="false"
for _ in $(seq 1 45); do
  status=$(gh api "repos/$CORE_STACK_REPO/actions/runners" --paginate \
    --jq ".runners[] | select(.name == \"$RUNNER_NAME\") | .status" 2>/dev/null || true)
  if [[ "$status" == "online" ]]; then RUNNER_ONLINE="true"; break; fi
  sleep 4
done
if [[ "$RUNNER_ONLINE" != "true" ]]; then
  podman logs --tail 20 "$RUNNER_CONTAINER" >&2 2>&1 || true
  error "The runner did not come online in 3 minutes. Its last lines are above."
fi
success "The runner is online with the label $RUNNER_LABEL."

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
if [[ "$IMAGE_CACHE" == "true" ]]; then
  echo " Example app:  on when the stack file has \"install_example_app\": true;"
  echo "               then https://$CLUSTER-python-hello-python-hello.$DNS_ZONE"
else
  echo " Example app:  needs --image-cache (its image is loaded into $REGISTRY_CONTAINER)."
  echo "               Set \"install_example_app\": false in the stack file."
fi
if [[ "$SKIP_HEADLAMP" == "true" ]]; then
  echo " Headlamp:     skipped. Set \"install_headlamp\": false in the stack file."
else
  echo " Headlamp:     Entra application $OIDC_CLIENT_ID;"
  echo "               every user who signs in is a cluster admin."
fi
echo ""
echo " Next:"
echo "   1. Check stacks/$CLUSTER.json in $CORE_STACK_REPO: cd_app_client_id"
echo "      and cd_app_key_secret must be the two lines create-app.py printed."
echo "   2. Install the stack:"
echo "        gh workflow run install-core-stack.yml --repo $CORE_STACK_REPO -f cluster=$CLUSTER"
echo "   3. When it has passed, open the run on GitHub: its summary ends with"
echo "      every address the cluster serves (Addresses). Headlamp is at"
echo "      https://$CLUSTER-headlamp-headlamp.$DNS_ZONE"
if [[ "$NO_TRUST" == "true" ]]; then
  echo "      The certificate's authority is not trusted on this PC (--no-trust),"
  echo "      so the browser warns once for each. To trust it: mkcert -install"
else
  echo "      Restart a browser that was open during the setup, so it reads the"
  echo "      trusted list again."
fi
echo "============================================================"
