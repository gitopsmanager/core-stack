#!/usr/bin/env bash
# Copyright (c) 2026 GitOps Manager, S.L.
# SPDX-License-Identifier: Apache-2.0
#
# macOS: check, and with --install put in place, what the Mac needs before
# setup.sh can run. prereqs.ps1 is the same for Windows and prereqs-linux.sh
# for Linux.
#
#   bash prereqs-macos.sh             check only: changes nothing
#   bash prereqs-macos.sh --install   install what is missing, with Homebrew
#   --skip-headlamp                   you will pass --skip-headlamp to the
#                                     setup: no Azure CLI, no identity bootstrap
#
# Without --install it only looks, and prints the command for each thing that
# is missing. With --install it installs the missing tools with Homebrew,
# clones the identity bootstrap next to this repo, makes podman's machine when
# there is none (rootful) and starts it when it is stopped. It never changes a
# machine that already exists and never signs you in: it says what to run.
#
# Run it again at any time. What is already there is left alone.
set -uo pipefail

INSTALL=false
SKIP_HEADLAMP=false
while [[ $# -gt 0 ]]; do
  case "$1" in
    --install) INSTALL=true ;;
    --skip-headlamp) SKIP_HEADLAMP=true ;;
    -h|--help) sed -n '4,/^set -uo/p' "$0" | sed '$d' | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "Unknown option: $1 (see --help)" >&2; exit 2 ;;
  esac
  shift
done

if [[ -t 1 ]]; then RED=$'\033[31m'; GREEN=$'\033[32m'; YELLOW=$'\033[33m'; CYAN=$'\033[36m'; OFF=$'\033[0m'
else RED=""; GREEN=""; YELLOW=""; CYAN=""; OFF=""; fi
PROBLEMS=()
WARNINGS=0
ok()      { echo "${GREEN}[OK]${OFF}      $*"; }
missing() { echo "${RED}[MISSING]${OFF} $*"; PROBLEMS+=("$*"); }
warn()    { echo "${YELLOW}[WARN]${OFF}    $*"; WARNINGS=$((WARNINGS + 1)); }
info()    { echo "          $*"; }
section() { echo ""; echo "${CYAN}$*${OFF}"; }
have()    { command -v "$1" >/dev/null 2>&1; }


[[ "$(uname -s)" == Darwin ]] || { echo "This is the macOS script. Windows: prereqs.ps1. Linux: prereqs-linux.sh." >&2; exit 2; }

# The Homebrew formula for each tool.
formula() { # <tool>
  case "$1" in
    git) echo git ;; podman) echo podman ;; kubectl) echo kubernetes-cli ;; helm) echo helm ;;
    # Homebrew's own terraform stopped at 1.5; HashiCorp's tap has the current one.
    terraform) echo hashicorp/tap/terraform ;;
    gh) echo gh ;; python3) echo python ;; mkcert) echo mkcert ;; az) echo azure-cli ;; openssl) echo openssl ;;
  esac
}

python_command() {
  local c
  for c in python3 python; do
    if have "$c" && "$c" -c 'import sys' >/dev/null 2>&1; then echo "$c"; return 0; fi
  done
  return 1
}

present() { # <tool>
  if [[ "$1" == python3 ]]; then python_command >/dev/null; else have "$1"; fi
}

present() { # <tool>
  if [[ "$1" == python3 ]]; then python_command >/dev/null; else have "$1"; fi
}

section "Tools"
TOOLS=(git podman kubectl helm terraform gh python3 mkcert openssl)
[[ "$SKIP_HEADLAMP" == "true" ]] || TOOLS+=(az)

CAN_INSTALL=false
if [[ "$INSTALL" == "true" ]]; then
  if have brew; then CAN_INSTALL=true
  else missing "Homebrew was not found, so nothing can be installed. See https://brew.sh"; fi
fi

for tool in "${TOOLS[@]}"; do
  if present "$tool"; then ok "$tool"; continue; fi
  if [[ "$CAN_INSTALL" == "true" ]]; then
    info "Installing $tool ..."
    brew install "$(formula "$tool")"
    hash -r
    if present "$tool"; then ok "$tool"; else missing "$tool did not install:  brew install $(formula "$tool")"; fi
  else
    missing "$tool:  brew install $(formula "$tool")"
  fi
done
install_command() { echo "brew install $(formula "$1")"; }

# --- Versions ----------------------------------------------------------------
if have terraform; then
  tf=$(terraform version 2>/dev/null | head -1 | sed -n 's/.*v\([0-9][0-9]*\.[0-9][0-9]*\).*/\1/p')
  if [[ -n "$tf" ]]; then
    major=${tf%%.*}; minor=${tf##*.}
    if (( major < 1 || (major == 1 && minor < 11) )); then
      missing "terraform is $tf; 1.11 or newer is needed:  $(install_command terraform)"
    fi
  fi
fi
if py=$(python_command); then
  "$py" -c 'import sys; sys.exit(0 if sys.version_info >= (3, 11) else 1)' \
    || missing "python is $("$py" -c 'import platform; print(platform.python_version())'); 3.11 or newer is needed:  $(install_command python3)"
fi

# --- podman ------------------------------------------------------------------
section "podman"
if have podman; then
  if [[ -z "$(podman machine list --format '{{.Name}}' 2>/dev/null)" ]]; then
    if [[ "$INSTALL" == "true" ]]; then
      info "Making podman's machine (rootful, 16 GB of memory) ..."
      podman machine init --rootful --memory 16384 || missing "podman machine init did not finish."
    else
      missing "podman has no machine:  podman machine init --rootful --memory 16384"
    fi
  fi
  if ! podman info >/dev/null 2>&1 && [[ "$INSTALL" == "true" ]]; then
    info "Starting podman's machine ..."
    podman machine start
  fi
  if ! podman info >/dev/null 2>&1; then
    missing "podman does not answer:  podman machine start"
  else
    ok "podman answers"
    if [[ "$(podman info --format '{{.Host.Security.Rootless}}' 2>/dev/null)" == "false" ]]; then
      ok "podman's machine is rootful"
    else
      missing "podman's machine is rootless, and k3s needs a rootful one:  podman machine stop; podman machine set --rootful; podman machine start"
    fi
    mem=$(podman info --format '{{.Host.MemTotal}}' 2>/dev/null || echo 0)
    [[ "$mem" =~ ^[0-9]+$ ]] || mem=0
    gb=$(( mem / 1073741824 ))
    tenths=$(( mem * 10 / 1073741824 ))   # a "16 GB" machine reports a little under
    if (( tenths >= 150 )); then ok "podman has ${gb} GB of memory"
    elif (( tenths >= 75 )); then warn "podman has about ${gb} GB of memory: enough without the Elastic stack (\"install_eck\": false), not with it (16 GB):  podman machine stop; podman machine set --memory 16384; podman machine start"
    else missing "podman has about ${gb} GB of memory; 8 GB is the least (16 GB with the Elastic stack):  podman machine stop; podman machine set --memory 16384; podman machine start"
    fi
  fi
else
  info "podman is not installed yet; it is checked once it is."
fi

# --- Sign-ins ----------------------------------------------------------------
section "Sign-ins"
if have gh; then
  if gh auth status --hostname github.com >/dev/null 2>&1; then ok "gh is signed in to github.com"
  else missing "gh is not signed in:  gh auth login"; fi
fi
if [[ "$SKIP_HEADLAMP" != "true" ]] && have az; then
  tenant=$(az account show --query tenantId --output tsv 2>/dev/null | tr -d '\r')
  if [[ -n "$tenant" ]]; then ok "The Azure CLI is signed in. Headlamp's Entra applications will be made in tenant $tenant"
  else missing "The Azure CLI is not signed in:  az login --allow-no-subscriptions"; fi
fi

# --- The identity bootstrap ---------------------------------------------------
# setup.sh runs its create-headlamp-app.sh for Headlamp's sign-in, and looks
# for the checkout next to this repo.
if [[ "$SKIP_HEADLAMP" != "true" ]]; then
  section "Identity bootstrap"
  SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  PARENT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
  IDENTITY_DIR="$PARENT/gitopsmanager-identity-bootstrap"
  IDENTITY_URL="https://github.com/gitopsmanager/gitopsmanager-identity-bootstrap.git"
  if [[ -f "$IDENTITY_DIR/entra/headlamp-oidc/create-headlamp-app.sh" ]]; then
    ok "The identity bootstrap is checked out at $IDENTITY_DIR"
  elif [[ -e "$IDENTITY_DIR" ]]; then
    missing "$IDENTITY_DIR is there but has no entra/headlamp-oidc/create-headlamp-app.sh. Update that checkout (git pull), or name the script to the setup with --identity-bootstrap."
  elif [[ "$INSTALL" == "true" ]] && have git; then
    info "Cloning the identity bootstrap to $IDENTITY_DIR ..."
    if git clone --quiet "$IDENTITY_URL" "$IDENTITY_DIR"; then ok "The identity bootstrap is checked out at $IDENTITY_DIR"
    else missing "The identity bootstrap could not be cloned:  git clone $IDENTITY_URL \"$IDENTITY_DIR\""; fi
  else
    missing "The identity bootstrap is not checked out:  git clone $IDENTITY_URL \"$IDENTITY_DIR\""
  fi
fi

# --- Ports -------------------------------------------------------------------
section "Ports"
port_in_use() { lsof -nP -iTCP:"$1" -sTCP:LISTEN >/dev/null 2>&1; }
if have podman && podman ps --format '{{.Names}}' 2>/dev/null | grep -qx k3s; then
  ok "A k3s cluster from an earlier setup is running and holds the ports. The setup carries on with it."
else
  busy=()
  for port in 80 443 6443; do port_in_use "$port" && busy+=("$port"); done
  if (( ${#busy[@]} == 0 )); then ok "Ports 80, 443 and 6443 are free"
  else missing "In use on this PC: port ${busy[*]}. The cluster needs 80, 443 and 6443: stop what is listening there."; fi
fi

# --- Result ------------------------------------------------------------------
echo ""
if (( ${#PROBLEMS[@]} == 0 )); then
  echo "${GREEN}Everything the setup needs is here.${OFF}"
  (( WARNINGS > 0 )) && echo "${YELLOW}$WARNINGS warning(s) above.${OFF}"
  echo "Next: follow the steps in examples/k3s/README.md, from 'The stack file'."
  exit 0
fi
echo "${RED}${#PROBLEMS[@]} thing(s) to put right:${OFF}"
for p in "${PROBLEMS[@]}"; do echo "  - $p"; done
if [[ "$INSTALL" != "true" ]]; then
  echo ""
  echo "Run each command above, or let this script install the tools:  bash prereqs-macos.sh --install"
fi
exit 1
