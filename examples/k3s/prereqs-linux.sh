#!/usr/bin/env bash
# Copyright (c) 2026 GitOps Manager, S.L.
# SPDX-License-Identifier: Apache-2.0
#
# Linux with apt (Ubuntu, Debian): check, and with --install put in place,
# what the PC needs before setup.sh can run. prereqs.ps1 is the same for
# Windows and prereqs-macos.sh for macOS.
#
#   bash prereqs-linux.sh             check only: changes nothing
#   bash prereqs-linux.sh --install   install what is missing, with apt-get
#   --skip-headlamp                   you will pass --skip-headlamp to the
#                                     setup: no Azure CLI, no identity bootstrap
#
# Without --install it only looks, and prints what is missing. With --install
# it installs the missing tools and clones the identity bootstrap next to this
# repo. It uses sudo for apt-get and asks for your password as sudo does.
#
# Where each tool comes from:
#   git, podman, python3, openssl, mkcert   your distribution's own packages
#   gh, terraform, kubectl, az              their makers' apt repositories,
#                                           added under /etc/apt/sources.list.d
#   helm                                    the release from get.helm.sh,
#                                           checked against its sha256, put in
#                                           /usr/local/bin
#
# There is no podman machine on Linux: containers run on the PC itself, and
# k3s needs rootful podman, so the setup is run as root (sudo). Run this the
# same way to have it check that podman.
#
# On another distribution (dnf, pacman, zypper) run it without --install: it
# lists what is missing, for you to install your own way.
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

KUBECTL_MINOR="v1.36"     # the apt repository is one per minor version
HELM_VERSION="v3.18.6"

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


[[ "$(uname -s)" == Linux ]] || { echo "This is the Linux script. Windows: prereqs.ps1. macOS: prereqs-macos.sh." >&2; exit 2; }

SUDO=""
[[ "$(id -u)" == 0 ]] || SUDO="sudo"
ARCH="$(dpkg --print-architecture 2>/dev/null || echo amd64)"
CODENAME="$(. /etc/os-release 2>/dev/null && echo "${VERSION_CODENAME:-}")"
KEYRINGS=/etc/apt/keyrings

# What to tell someone who installs by hand.
where_from() { # <tool>
  case "$1" in
    git|podman|python3|openssl) echo "sudo apt-get install $1" ;;
    mkcert)    echo "sudo apt-get install mkcert libnss3-tools" ;;
    kubectl)   echo "https://kubernetes.io/docs/tasks/tools/install-kubectl-linux/" ;;
    helm)      echo "https://helm.sh/docs/intro/install/" ;;
    terraform) echo "https://developer.hashicorp.com/terraform/install" ;;
    gh)        echo "https://github.com/cli/cli/blob/trunk/docs/install_linux.md" ;;
    az)        echo "https://learn.microsoft.com/cli/azure/install-azure-cli-linux" ;;
  esac
}
install_command() { where_from "$1"; }

# Add a maker's apt repository: its signing key, then its source line.
add_repo() { # <name> <key url> <dearmor: yes|no> <source line after the [options]>
  local name="$1" key_url="$2" dearmor="$3" line="$4" key="$KEYRINGS/$1.gpg" tmp
  tmp=$(mktemp)
  curl -fsSL "$key_url" -o "$tmp" || { rm -f "$tmp"; return 1; }
  if [[ "$dearmor" == yes ]]; then
    gpg --dearmor < "$tmp" | $SUDO tee "$key" >/dev/null || { rm -f "$tmp"; return 1; }
  else
    $SUDO cp "$tmp" "$key"
  fi
  rm -f "$tmp"
  $SUDO chmod 644 "$key"
  echo "deb [arch=$ARCH signed-by=$key] $line" | $SUDO tee "/etc/apt/sources.list.d/$name.list" >/dev/null
  $SUDO apt-get update -qq
}

install_tool() { # <tool>
  case "$1" in
    git|podman|python3|openssl)
      $SUDO apt-get install -y -qq "$1" ;;
    mkcert)
      $SUDO apt-get install -y -qq mkcert libnss3-tools ;;
    gh)
      add_repo github-cli https://cli.github.com/packages/githubcli-archive-keyring.gpg no \
        "https://cli.github.com/packages stable main" && $SUDO apt-get install -y -qq gh ;;
    terraform)
      add_repo hashicorp https://apt.releases.hashicorp.com/gpg yes \
        "https://apt.releases.hashicorp.com $CODENAME main" && $SUDO apt-get install -y -qq terraform ;;
    kubectl)
      add_repo kubernetes "https://pkgs.k8s.io/core:/stable:/$KUBECTL_MINOR/deb/Release.key" yes \
        "https://pkgs.k8s.io/core:/stable:/$KUBECTL_MINOR/deb/ /" && $SUDO apt-get install -y -qq kubectl ;;
    az)
      add_repo azure-cli https://packages.microsoft.com/keys/microsoft.asc yes \
        "https://packages.microsoft.com/repos/azure-cli/ $CODENAME main" && $SUDO apt-get install -y -qq azure-cli ;;
    helm)
      local dir file="helm-$HELM_VERSION-linux-$ARCH.tar.gz"
      dir=$(mktemp -d)
      ( cd "$dir" \
        && curl -fsSLO "https://get.helm.sh/$file" \
        && curl -fsSLO "https://get.helm.sh/$file.sha256sum" \
        && sha256sum --check --quiet "$file.sha256sum" \
        && tar -xzf "$file" \
        && $SUDO install -m 755 "linux-$ARCH/helm" /usr/local/bin/helm )
      local rc=$?
      rm -rf "$dir"
      return $rc ;;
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
TOOLS=(git podman python3 openssl mkcert gh terraform kubectl helm)
[[ "$SKIP_HEADLAMP" == "true" ]] || TOOLS+=(az)

CAN_INSTALL=false
if [[ "$INSTALL" == "true" ]]; then
  if ! have apt-get; then
    missing "apt-get was not found, so nothing can be installed by this script. Install what is listed below your distribution's way."
  elif [[ -n "$SUDO" ]] && ! have sudo; then
    missing "sudo was not found. Run this as root."
  else
    CAN_INSTALL=true
    info "Reading the package lists (apt-get update) ..."
    $SUDO apt-get update -qq
    # What adding a repository and fetching helm need.
    $SUDO apt-get install -y -qq ca-certificates curl gnupg >/dev/null
    $SUDO install -d -m 755 "$KEYRINGS"
  fi
fi

for tool in "${TOOLS[@]}"; do
  if present "$tool"; then ok "$tool"; continue; fi
  if [[ "$CAN_INSTALL" == "true" ]]; then
    info "Installing $tool ..."
    install_tool "$tool" >/dev/null
    hash -r
    if present "$tool"; then ok "$tool"; else missing "$tool did not install. By hand:  $(where_from "$tool")"; fi
  else
    missing "$tool:  $(where_from "$tool")"
  fi
done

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
  if ! podman info >/dev/null 2>&1; then
    missing "podman does not answer. Run this the way you will run the setup: as root (sudo)."
  else
    ok "podman answers"
    if [[ "$(podman info --format '{{.Host.Security.Rootless}}' 2>/dev/null)" == "false" ]]; then
      ok "podman is rootful"
    else
      missing "podman is rootless here, and k3s needs rootful podman: run this and the setup as root (sudo)."
    fi
    mem=$(podman info --format '{{.Host.MemTotal}}' 2>/dev/null || echo 0)
    [[ "$mem" =~ ^[0-9]+$ ]] || mem=0
    gb=$(( mem / 1073741824 ))
    tenths=$(( mem * 10 / 1073741824 ))   # a "16 GB" machine reports a little under
    if (( tenths >= 150 )); then ok "podman has ${gb} GB of memory"
    elif (( tenths >= 75 )); then warn "podman has about ${gb} GB of memory: enough without the Elastic stack (\"install_eck\": false), not with it (16 GB)."
    else missing "podman has about ${gb} GB of memory; 8 GB is the least (16 GB with the Elastic stack)."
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
port_in_use() {
  if have ss; then ss -ltnH "sport = :$1" 2>/dev/null | grep -q .; else return 1; fi
}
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
if [[ "$INSTALL" != "true" ]] && have apt-get; then
  echo ""
  echo "Run each command above, or let this script install the tools:  bash prereqs-linux.sh --install"
fi
exit 1
