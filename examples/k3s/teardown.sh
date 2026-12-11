#!/usr/bin/env bash
# Copyright (c) 2026 GitOps Manager, S.L.
# SPDX-License-Identifier: Apache-2.0
# =============================================================================
# teardown.sh
#
# Removes the local k3s test cluster that setup.sh made, from this PC:
#
#   - the runner's registration on your core-stack repo
#   - the containers gom-runner and k3s
#   - the volume k3s-data (the whole cluster: every Secret and every disk)
#   - the podman network gom-local (kept when the image cache is on it)
#   - the Terraform state in examples/k3s/terraform
#   - the cluster's kubeconfig in the work folder
#
# It does NOT touch anything outside this PC, and says so at the end:
# the cluster's folder in your CD repo, the GitHub App, the Actions secret on
# your core-stack repo, and the two Entra applications.
#
# mkcert's certificate authority stays trusted on this PC, because other things
# on the PC may use it. --untrust removes it from the trusted list.
#
# The GitHub App's private key is only in the cluster. Once the volume is gone
# the key is gone, and the App has to be deleted and made again. To keep it
# for the next setup, pass --save-app-secret <file>; setup.sh takes the same
# file with --app-secret-file.
#
# Only for a local k3s test cluster. Run it from Git Bash on Windows, or bash
# on Linux or macOS.
# =============================================================================
set -euo pipefail

CLUSTER="k3s-local"
CORE_STACK_REPO=""
WORK_DIR="${GOM_K3S_WORK_DIR:-$HOME/.gom-k3s}"
SECRETS_NAMESPACE="gom-local-secrets"
SAVE_APP_SECRET=""
ASSUME_YES="false"
UNTRUST="false"

K3S_CONTAINER="k3s"
RUNNER_CONTAINER="gom-runner"
K3S_VOLUME="k3s-data"
NETWORK="gom-local"
REGISTRY_CONTAINER="gom-registry"

usage() {
  cat <<'USAGE'
Usage:
  teardown.sh --core-stack-repo <owner/name> [options]

  --core-stack-repo <owner/name>
                      Your copy of the core-stack repo, where the runner is
                      registered. Leave it out to skip removing the runner's
                      registration.
  --cluster <name>    The cluster's name (default: k3s-local).
  --save-app-secret <file>
                      Before anything is removed, write the GitHub App's Secret
                      (global-cd-repo-secret) to this file, for setup.sh
                      --app-secret-file. The file holds the App's private key:
                      keep it out of any repo and delete it when it is used.
  --work-dir <dir>    Where setup.sh put the kubeconfig (default: ~/.gom-k3s,
                      or GOM_K3S_WORK_DIR).
  --untrust           Also take mkcert's certificate authority off this PC's
                      trusted list (mkcert -uninstall). Every certificate
                      mkcert made on this PC then warns in the browser, not
                      only this cluster's. The authority's files are kept.
  --yes               Do not ask before removing.
  -h, --help          This text.
USAGE
}

info()    { echo -e "\n\033[1;34m[INFO]\033[0m $*"; }
success() { echo -e "\033[1;32m[OK]\033[0m $*"; }
warn()    { echo -e "\033[1;33m[WARN]\033[0m $*"; }
error()   { echo -e "\033[1;31m[ERROR]\033[0m $*" >&2; exit 1; }

need_value() { [[ -n "${2:-}" ]] || { echo "ERROR: $1 needs a value." >&2; exit 1; }; }

while [[ $# -gt 0 ]]; do
  case "$1" in
    --core-stack-repo) need_value "$1" "${2:-}"; CORE_STACK_REPO="$2"; shift 2 ;;
    --cluster)         need_value "$1" "${2:-}"; CLUSTER="$2"; shift 2 ;;
    --save-app-secret) need_value "$1" "${2:-}"; SAVE_APP_SECRET="$2"; shift 2 ;;
    --work-dir)        need_value "$1" "${2:-}"; WORK_DIR="$2"; shift 2 ;;
    --untrust)         UNTRUST="true"; shift ;;
    --yes)             ASSUME_YES="true"; shift ;;
    -h|--help)         usage; exit 0 ;;
    *) echo "ERROR: Unknown argument: $1" >&2; usage >&2; exit 1 ;;
  esac
done

[[ "$CLUSTER" =~ ^[a-z0-9][a-z0-9-]*$ ]] || error "--cluster '$CLUSTER' is not a cluster name."
if [[ -n "$CORE_STACK_REPO" && ! "$CORE_STACK_REPO" =~ ^[A-Za-z0-9][A-Za-z0-9-]*/[A-Za-z0-9._-]+$ ]]; then
  error "--core-stack-repo '$CORE_STACK_REPO' is not in the form owner/name."
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TF_DIR="$SCRIPT_DIR/terraform"
KUBECONFIG_FILE="$WORK_DIR/kubeconfig"
RUNNER_NAME="${CLUSTER}-runner"

# Git Bash on Windows rewrites arguments that look like Unix paths before a
# Windows program sees them. Everything podman and kubectl are given here is
# meant for the container or the API server, never a Windows file.
export MSYS_NO_PATHCONV=1

command -v podman >/dev/null || error "podman was not found."

exists_container() { podman container exists "$1" 2>/dev/null; }
exists_volume()    { podman volume exists "$1" 2>/dev/null; }
exists_network()   { podman network exists "$1" 2>/dev/null; }

# --- What is there ------------------------------------------------------------
info "What will be removed"
found="false"
for c in "$RUNNER_CONTAINER" "$K3S_CONTAINER"; do
  if exists_container "$c"; then echo "  - container $c"; found="true"; fi
done
if exists_volume "$K3S_VOLUME"; then echo "  - volume $K3S_VOLUME (the whole cluster and its data)"; found="true"; fi
if exists_network "$NETWORK" && ! exists_container "$REGISTRY_CONTAINER"; then echo "  - network $NETWORK"; found="true"; fi
if compgen -G "$TF_DIR/terraform.tfstate*" >/dev/null; then echo "  - the Terraform state in $TF_DIR"; found="true"; fi
if [[ -f "$KUBECONFIG_FILE" ]]; then echo "  - $KUBECONFIG_FILE"; found="true"; fi
if [[ -n "$CORE_STACK_REPO" ]]; then echo "  - the runner $RUNNER_NAME registered on $CORE_STACK_REPO, if it is there"; fi
if [[ -n "$CORE_STACK_REPO" ]]; then echo "  - a repo secret with this cluster's Argo CD password on $CORE_STACK_REPO, if an earlier setup left one"; fi
if [[ "$UNTRUST" == "true" ]]; then echo "  - mkcert's certificate authority, from this PC's trusted list"; fi
if [[ "$found" != "true" ]]; then echo "  (nothing of the cluster is on this PC)"; fi

if [[ "$ASSUME_YES" != "true" ]]; then
  echo ""
  read -r -p "Type the cluster's name ($CLUSTER) to remove all of it: " answer
  [[ "$answer" == "$CLUSTER" ]] || error "Not removed: '$answer' is not '$CLUSTER'."
fi

# --- The App's Secret, before the cluster goes --------------------------------
if [[ -n "$SAVE_APP_SECRET" ]]; then
  info "Saving the GitHub App's Secret"
  [[ ! -e "$SAVE_APP_SECRET" ]] || error "$SAVE_APP_SECRET already exists. Name a file that does not."
  exists_container "$K3S_CONTAINER" || error "The container $K3S_CONTAINER is not there, so there is no Secret to save."
  # Read from inside the container, so this works whether or not a kubeconfig
  # is still on this PC. Written with a mode only you can read.
  if [[ "$(podman inspect "$K3S_CONTAINER" --format '{{.State.Running}}')" != "true" ]]; then
    podman start "$K3S_CONTAINER" >/dev/null
    for _ in $(seq 1 60); do
      podman exec "$K3S_CONTAINER" kubectl get --raw /readyz >/dev/null 2>&1 && break
      sleep 2
    done
  fi
  ( umask 077
    podman exec "$K3S_CONTAINER" kubectl get secret global-cd-repo-secret \
      --namespace "$SECRETS_NAMESPACE" --output json > "$SAVE_APP_SECRET" ) \
    || { rm -f "$SAVE_APP_SECRET"; error "Could not read global-cd-repo-secret from $SECRETS_NAMESPACE. Nothing was removed."; }
  [[ -s "$SAVE_APP_SECRET" ]] || { rm -f "$SAVE_APP_SECRET"; error "global-cd-repo-secret came back empty. Nothing was removed."; }
  success "Saved to $SAVE_APP_SECRET. It holds the App's private key."
fi

# --- The runner's registration ------------------------------------------------
if [[ -n "$CORE_STACK_REPO" ]]; then
  info "Runner registration on $CORE_STACK_REPO"
  if ! command -v gh >/dev/null; then
    warn "gh was not found, so the registration is left. Remove $RUNNER_NAME under the repo's Settings -> Actions -> Runners."
  else
    runner_id=$(gh api "repos/$CORE_STACK_REPO/actions/runners" --paginate \
      --jq ".runners[] | select(.name == \"$RUNNER_NAME\") | .id" 2>/dev/null || true)
    if [[ -z "$runner_id" ]]; then
      success "No runner named $RUNNER_NAME is registered."
    elif gh api --method DELETE "repos/$CORE_STACK_REPO/actions/runners/$runner_id" >/dev/null 2>&1; then
      success "Removed the runner $RUNNER_NAME."
    else
      warn "Could not remove the runner $RUNNER_NAME. Remove it under the repo's Settings -> Actions -> Runners."
    fi
  fi
fi

# --- Argo CD's password on the repo -------------------------------------------
# An earlier setup.sh copied Argo CD's password to a secret on the repo. It
# no longer does (a deploy reads the password from the cluster's own secret
# store); one left from then is removed here with its cluster.
if [[ -n "$CORE_STACK_REPO" ]] && command -v gh >/dev/null; then
  ARGOCD_SECRET="ARGOCD_PASSWORD_$(printf '%s' "$CLUSTER" | tr '[:lower:]-' '[:upper:]_')"
  repo_secrets=$(gh secret list --repo "$CORE_STACK_REPO" --json name --jq '.[].name' 2>/dev/null || true)
  if grep -qx -- "$ARGOCD_SECRET" <<< "$repo_secrets"; then
    if gh secret delete "$ARGOCD_SECRET" --repo "$CORE_STACK_REPO" >/dev/null 2>&1; then
      success "Removed the repo secret $ARGOCD_SECRET."
    else
      warn "Could not remove the repo secret $ARGOCD_SECRET. Remove it: gh secret delete $ARGOCD_SECRET --repo $CORE_STACK_REPO"
    fi
  fi
fi

# --- Containers, volume, network ----------------------------------------------
info "Containers"
for c in "$RUNNER_CONTAINER" "$K3S_CONTAINER"; do
  if exists_container "$c"; then
    podman rm --force "$c" >/dev/null
    success "Removed the container $c."
  fi
done
if exists_volume "$K3S_VOLUME"; then
  podman volume rm "$K3S_VOLUME" >/dev/null
  success "Removed the volume $K3S_VOLUME."
fi
if exists_network "$NETWORK"; then
  # The image cache (image-cache.sh) is on this network and outlives the
  # cluster: that is what it is for.
  if exists_container "$REGISTRY_CONTAINER"; then
    success "Kept the network $NETWORK: the image cache $REGISTRY_CONTAINER is on it."
  else
    podman network rm "$NETWORK" >/dev/null
    success "Removed the network $NETWORK."
  fi
fi

# --- Files on this PC ---------------------------------------------------------
info "Files"
# The state describes a cluster that no longer exists, and holds the old Argo
# CD admin password. The provider lock file stays: it is not about the cluster.
if compgen -G "$TF_DIR/terraform.tfstate*" >/dev/null; then
  rm -f "$TF_DIR"/terraform.tfstate*
  success "Removed the Terraform state."
fi
if [[ -f "$KUBECONFIG_FILE" ]]; then
  rm -f "$KUBECONFIG_FILE"
  success "Removed $KUBECONFIG_FILE."
fi

# --- mkcert's authority -------------------------------------------------------
if [[ "$UNTRUST" == "true" ]]; then
  info "mkcert's certificate authority"
  if ! command -v mkcert >/dev/null 2>&1; then
    warn "mkcert was not found, so the trusted list is left as it is."
  elif mkcert -uninstall >/dev/null 2>&1; then
    success "Taken off this PC's trusted list."
  else
    warn "mkcert could not take its authority off the trusted list. Try: mkcert -uninstall"
  fi
fi

# --- What is left -------------------------------------------------------------
echo ""
echo "============================================================"
echo " The local cluster $CLUSTER is removed from this PC"
echo "============================================================"
echo " Left alone, for you to remove if you are finished with them:"
echo "   - infra/$CLUSTER (the stack) and $CLUSTER/ (the example app and any"
echo "     app of your own) in your CD repo. Remove the folders and commit,"
echo "     or the next install finds the old files there."
echo "   - the GitHub App, and the Actions secret CD_APP_PRIVATE_KEY_LOCAL"
echo "     on your core-stack repo."
echo "   - the Entra applications headlamp and"
echo "     gitopsmanager-headlamp-patch-url, and this cluster's redirect"
echo "     address on the first one."
echo "   - the container images podman downloaded."
if [[ "$UNTRUST" != "true" ]]; then
  echo "   - mkcert's certificate authority, still trusted on this PC. To"
  echo "     stop trusting it: mkcert -uninstall"
fi
if exists_container "$REGISTRY_CONTAINER"; then
  echo "   - the image cache $REGISTRY_CONTAINER, its volume and the network"
  echo "     $NETWORK, for the next setup.sh. To remove it:"
  echo "     image-cache.sh remove"
fi
if [[ -z "$SAVE_APP_SECRET" ]]; then
  echo " The GitHub App's private key went with the cluster. Before the next"
  echo " setup, delete the App on GitHub so setup.sh can make it again."
fi
echo "============================================================"
