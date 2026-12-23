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
#
# Run it on its own, as one downloaded file, or from a clone of your copy
# (examples/k3s). On its own, with --install, it goes on after the tools: it
# asks for your GitHub organization and the names of your two repos, opens
# GitHub's page to create each one that is not there yet (you press Create),
# clones the public repo, pushes it to your private copy, asks whether you
# have an Entra tenant for Headlamp, and writes the stack file. It is given
# no GitHub sign-in: git asks you for its own, and the script says so first.
#
#   --owner <org or user>        instead of being asked
#   --core-stack-repo <name>     default: core-stack
#   --cd-repo <name>             default: continuous-deployment
#   --folder <dir>               where your copy is cloned; default: here
#   --cluster <name>             default: k3s-local
#   --with-headlamp              you have an Entra tenant you administer:
#                                instead of being asked
#   --ssh                        git reaches GitHub over SSH, with your key
#
# Headlamp follows the stack file once there is one: "install_headlamp":
# false (no Entra tenant you administer) and the Azure CLI is not asked for.
#
# Without --install it only looks, and prints what is missing. With --install
# it installs the missing tools. It uses sudo for apt-get and asks for your password as sudo does.
#
# Where each tool comes from:
#   git, podman, python3, openssl, mkcert   your distribution's own packages
#   terraform, kubectl, az                  their makers' apt repositories,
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
WITH_HEADLAMP=false
USE_SSH=false
OWNER=""
CORE_NAME=""
CD_NAME=""
FOLDER=""
CLUSTER="k3s-local"
need_value() { [[ -n "${2:-}" ]] || { echo "$1 needs a value (see --help)" >&2; exit 2; }; }
while [[ $# -gt 0 ]]; do
  case "$1" in
    --install) INSTALL=true ;;
    --with-headlamp) WITH_HEADLAMP=true ;;
    --ssh) USE_SSH=true ;;
    --owner) need_value "$1" "${2:-}"; OWNER="$2"; shift ;;
    --core-stack-repo) need_value "$1" "${2:-}"; CORE_NAME="$2"; shift ;;
    --cd-repo) need_value "$1" "${2:-}"; CD_NAME="$2"; shift ;;
    --folder) need_value "$1" "${2:-}"; FOLDER="$2"; shift ;;
    --cluster) need_value "$1" "${2:-}"; CLUSTER="$2"; shift ;;
    -h|--help) sed -n '4,/^set -uo/p' "$0" | sed '$d' | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "Unknown option: $1 (see --help)" >&2; exit 2 ;;
  esac
  shift
done

# Run from a clone of your copy (examples/k3s in it), or on its own, as a
# single downloaded file: then it makes your copy and clones it.
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT=""
STANDALONE=true
if [[ -f "$SCRIPT_DIR/setup.sh" && -f "$SCRIPT_DIR/../../stacks/example-k3s.json" ]]; then
  REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
  STANDALONE=false
fi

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
    az)        echo "https://learn.microsoft.com/cli/azure/install-azure-cli-linux" ;;
  esac
}
install_command() { where_from "$1"; }

# Open a page in your browser: as you, when this is run with sudo.
open_page() { # <url>
  have xdg-open || return 1
  if [[ "$(id -u)" == 0 && -n "${SUDO_USER:-}" ]] && have sudo; then sudo -u "$SUDO_USER" -H xdg-open "$1" >/dev/null 2>&1
  else xdg-open "$1" >/dev/null 2>&1; fi
}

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

# The release name to ask a maker's repository for: this system's when the
# repository has a list for it, else the newest earlier release of the same
# distribution that it has. A new release (Debian 13, when this was written)
# is out before every maker has a list for it, and packages built for the
# release before install on it.
repo_release() { # <repository address>
  local base="$1" id candidates candidate
  id="$(. /etc/os-release 2>/dev/null && echo "${ID:-}")"
  case "$id" in
    debian) candidates="$CODENAME trixie bookworm" ;;
    ubuntu) candidates="$CODENAME noble jammy" ;;
    *)      candidates="$CODENAME" ;;
  esac
  for candidate in $candidates; do
    if curl -fsSIL -o /dev/null "$base/dists/$candidate/Release" 2>/dev/null; then
      [[ "$candidate" == "$CODENAME" ]] || echo "          $base has no list for $CODENAME yet; using its list for $candidate." >&2
      echo "$candidate"; return 0
    fi
  done
  echo "$CODENAME"
}

install_tool() { # <tool>
  case "$1" in
    git|podman|python3|openssl)
      $SUDO apt-get install -y -qq "$1" ;;
    mkcert)
      $SUDO apt-get install -y -qq mkcert libnss3-tools ;;
    terraform)
      add_repo hashicorp https://apt.releases.hashicorp.com/gpg yes \
        "https://apt.releases.hashicorp.com $(repo_release https://apt.releases.hashicorp.com) main" && $SUDO apt-get install -y -qq terraform ;;
    kubectl)
      add_repo kubernetes "https://pkgs.k8s.io/core:/stable:/$KUBECTL_MINOR/deb/Release.key" yes \
        "https://pkgs.k8s.io/core:/stable:/$KUBECTL_MINOR/deb/ /" && $SUDO apt-get install -y -qq kubectl ;;
    az)
      add_repo azure-cli https://packages.microsoft.com/keys/microsoft.asc yes \
        "https://packages.microsoft.com/repos/azure-cli/ $(repo_release https://packages.microsoft.com/repos/azure-cli) main" && $SUDO apt-get install -y -qq azure-cli ;;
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

section "Tools"
TOOLS=(git podman python3 openssl mkcert terraform kubectl helm)
# The Azure CLI is not in the list: it is asked for under Headlamp, further on.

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

do_install() { install_tool "$1" >/dev/null; }
# One tool: there, or installed now, or reported. 0 when it is there.
ensure_tool() { # <tool>
  if present "$1"; then ok "$1"; return 0; fi
  if [[ "$CAN_INSTALL" == "true" ]]; then
    info "Installing $1 ..."
    do_install "$1"
    hash -r
    if present "$1"; then ok "$1"; return 0; fi
    missing "$1 did not install. By hand:  $(install_command "$1")"
  else
    missing "$1:  $(install_command "$1")"
  fi
  return 1
}
for tool in "${TOOLS[@]}"; do ensure_tool "$tool" || true; done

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

# === Your repos, Headlamp and the stack file =================================
# The same in prereqs-linux.sh and prereqs-macos.sh (and, in PowerShell, in
# prereqs.ps1): keep the three in step. Written for bash 3.2, which is what
# macOS has.
#
# Nothing here is given a GitHub sign-in. Whether a repo is there is asked
# with git, which uses its own sign-in on this PC. A repo is created by you,
# on GitHub's own page.
PUBLIC_REPO="gitopsmanager/core-stack"
PUBLIC_URL="https://github.com/$PUBLIC_REPO.git"
INTERACTIVE=false
[[ -t 0 ]] && INTERACTIVE=true
# Never left waiting for an answer nobody can give.
[[ "$INTERACTIVE" == "true" ]] || export GIT_TERMINAL_PROMPT=0
CD_FULL=""
STACK_WRITTEN=""
GIT_SAID=""
STATE=""
ANSWER=""

# git as you, also when this script is run with sudo: your sign-in, and files
# that are yours.
run_git() {
  if [[ "$(id -u)" == 0 && -n "${SUDO_USER:-}" ]] && have sudo; then sudo -u "$SUDO_USER" -H git "$@"; else git "$@"; fi
}
lower() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]'; }

ask() { # <question> <default>   -> ANSWER
  local answer=""
  ANSWER="$2"
  [[ "$INTERACTIVE" == "true" ]] || return 0
  if [[ -n "$2" ]]; then read -r -p "$1 [$2]: " answer || true
  else read -r -p "$1: " answer || true; fi
  answer=$(printf '%s' "$answer" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
  [[ -z "$answer" ]] || ANSWER="$answer"
}

stop_now() { # <why>
  echo ""
  echo "Stopped: $1 Nothing more was changed. Run this again when you are ready."
  exit 1
}

repo_url() { # <owner/name>
  if [[ "$USE_SSH" == "true" ]]; then echo "git@github.com:$1.git"; else echo "https://github.com/$1.git"; fi
}

# STATE none: git gets no answer (not there, or this PC's sign-in cannot read
# it). empty: there, with no branch yet. content: there, with files. What git
# itself said on a "none" is kept in GIT_SAID, to show: "not found", a sign-in
# that was cancelled and a sign-in that cannot see the repo look the same
# otherwise.
remote_state() { # <url>
  local out rc
  out=$(run_git ls-remote "$1" 2>&1)
  rc=$?
  GIT_SAID=""
  if (( rc != 0 )); then
    GIT_SAID=$(printf '%s' "$out" | tr '\n' ' ')
    STATE="none"
  elif printf '%s\n' "$out" | grep -q 'refs/heads/'; then STATE="content"
  else STATE="empty"; fi
}

wait_for_repo() { # <owner/name> <note> <may carry on: true|false>   -> STATE
  local full="$1" note="$2" may_carry_on="$3" url create_url choices answer
  url=$(repo_url "$full")
  create_url="https://github.com/new?owner=${full%%/*}&name=${full##*/}&visibility=private"
  remote_state "$url"
  while [[ "$STATE" == "none" ]]; do
    info "$full does not answer: it is not there yet, or git's sign-in on this PC cannot read it."
    [[ -z "$GIT_SAID" ]] || info "git said: $GIT_SAID"
    info "If it is not there yet, create it here, with the owner, the name and Private already filled in:"
    info "  $create_url"
    info "$note"
    info "If it is there, git is signed in to GitHub as an account that cannot see it: sign in as one that can, then look again."
    [[ "$INTERACTIVE" == "true" ]] || break
    choices="Enter = open that page;  r = look again"
    [[ "$may_carry_on" != "true" ]] || choices="$choices;  c = it is there, carry on"
    choices="$choices;  q = stop this script"
    read -r -p "          $choices: " answer || answer="q"
    answer=$(lower "$(printf '%s' "$answer" | tr -d '[:space:]')")
    if [[ "$answer" == "q" || "$answer" == "quit" ]]; then stop_now "you chose to stop at $full."; fi
    if [[ "$answer" == "c" && "$may_carry_on" == "true" ]]; then STATE="assumed"; return 0; fi
    if [[ -z "$answer" ]]; then
      open_page "$create_url" || info "The page could not be opened from here: open the link above yourself."
      read -r -p "          Press Enter when you have pressed Create: " answer || true
    fi
    remote_state "$url"
  done
}

same_repo() { # <origin url> <owner/name>
  local o
  o=$(lower "$1" | sed 's/[[:space:]]*$//; s#/*$##; s/\.git$//')
  [[ "$o" == *"github.com/$(lower "$2")" || "$o" == *"github.com:$(lower "$2")" ]]
}

held_release() { run_git -C "$1" describe --tags --abbrev=0 2>/dev/null || true; }
public_release() {
  run_git -c versionsort.suffix=- ls-remote --tags --refs --sort=-v:refname "$PUBLIC_URL" 2>/dev/null \
    | head -1 | sed -n 's#.*refs/tags/##p'
}

# What a stack file that is already there says, as text: '' when the key is
# not in it.
stack_value() { # <root> <key>
  local stack="$1/stacks/$CLUSTER.json"
  [[ -f "$stack" ]] || return 0
  sed -n 's/.*"'"$2"'"[[:space:]]*:[[:space:]]*"\{0,1\}\([^",[:space:]}]*\).*/\1/p' "$stack" | head -1
}

# The cluster's stack file is yours: made once from the example, never
# overwritten.
set_stack_file() { # <root> <owner/cd repo> <headlamp: true|false>
  local root="$1" cd_full="$2" headlamp="$3" stack example have cloud
  stack="$root/stacks/$CLUSTER.json"
  example="$root/stacks/example-k3s.json"
  if [[ -f "$stack" ]]; then
    have=$(stack_value "$root" cd_repo)
    if [[ "$(lower "$have")" == "$(lower "$cd_full")" ]]; then ok "stacks/$CLUSTER.json names your CD repo, $cd_full"
    else warn "stacks/$CLUSTER.json is already there and its cd_repo is '$have', not $cd_full. It was left as it is: edit that line yourself if it is wrong."; fi
    cloud=$(stack_value "$root" cloud)
    if [[ "$cloud" != "local" ]]; then
      missing "stacks/$CLUSTER.json has \"cloud\": \"$cloud\". A local cluster has no cloud: its stack file says \"cloud\": \"local\", with no AWS, Azure or Google Cloud settings (see stacks/example-k3s.json). Change it, commit and push."
    fi
    return 0
  fi
  if [[ ! -f "$example" ]]; then
    missing "stacks/example-k3s.json is not in $root, so the stack file could not be written. Is this a copy of $PUBLIC_REPO?"
    return 0
  fi
  # The three values are names already checked: letters, digits, dot, hyphen,
  # underscore and one slash.
  sed -e 's#\("cd_repo"[[:space:]]*:[[:space:]]*"\)[^"]*"#\1'"$cd_full"'"#' \
      -e 's#\("cluster"[[:space:]]*:[[:space:]]*"\)[^"]*"#\1'"$CLUSTER"'"#' \
      -e 's#\("install_headlamp"[[:space:]]*:[[:space:]]*\)[a-z]*#\1'"$headlamp"'#' \
      "$example" > "$stack"
  if [[ "$(id -u)" == 0 && -n "${SUDO_USER:-}" ]]; then chown "$SUDO_USER" "$stack" 2>/dev/null || true; fi
  STACK_WRITTEN="stacks/$CLUSTER.json"
  ok "Wrote stacks/$CLUSTER.json from the example: your CD repo $cd_full, \"install_headlamp\": $headlamp. It is not committed yet."
}

# Make your private copy and clone it; check your CD repo. Sets REPO_ROOT and
# CD_FULL when it gets that far.
new_copy() {
  local name_pattern='^[A-Za-z0-9][A-Za-z0-9._-]*$' owner core cd into n core_full cd_full dest core_url
  local have_clone=false from_public=false origin="" held latest answer
  owner="$OWNER"
  if [[ -z "$owner" ]]; then ask "Your GitHub organization, or your user name" ""; owner="$ANSWER"; fi
  if [[ ! "$owner" =~ ^[A-Za-z0-9][A-Za-z0-9-]*$ ]]; then
    missing "No GitHub organization or user name was given (letters, digits and hyphens). Give it with --owner."
    return 0
  fi
  core="$CORE_NAME"
  if [[ -z "$core" ]]; then ask "Name for your private copy of this repo" "core-stack"; core="$ANSWER"; fi
  cd="$CD_NAME"
  if [[ -z "$cd" ]]; then ask "Name of your CD repo" "continuous-deployment"; cd="$ANSWER"; fi
  into="$FOLDER"
  if [[ -z "$into" ]]; then ask "Folder to clone into" "$PWD"; into="$ANSWER"; fi
  for n in "$core" "$cd"; do
    if [[ ! "$n" =~ $name_pattern ]]; then missing "'$n' is not a repo name (letters, digits, dot, hyphen, underscore)."; return 0; fi
  done
  if [[ ! "$CLUSTER" =~ ^[a-z0-9][a-z0-9-]*$ ]]; then missing "'$CLUSTER' is not a cluster name (lower-case letters, digits, hyphens)."; return 0; fi
  if [[ "$(lower "$core")" == "$(lower "$cd")" ]]; then missing "The copy and the CD repo cannot be the same repo ($core)."; return 0; fi
  core_full="$owner/$core"
  cd_full="$owner/$cd"
  if [[ "$(lower "$core_full")" == "$(lower "$PUBLIC_REPO")" ]]; then missing "$PUBLIC_REPO is the public repo. Your copy goes in your own organization or account."; return 0; fi
  if [[ ! -d "$into" ]]; then missing "The folder $into is not there."; return 0; fi
  into=$(cd "$into" && pwd)
  dest="$into/$core"
  core_url=$(repo_url "$core_full")

  info "Your copy      $core_full  (private), cloned to $dest"
  info "Your CD repo   $cd_full  (private)"
  echo ""
  echo "${YELLOW}          Next, git looks on GitHub for those two repos.${OFF}"
  if [[ "$USE_SSH" == "true" ]]; then
    info "git reaches GitHub over SSH (--ssh), with the SSH key this PC already has on GitHub."
  else
    info "If git on this PC is not signed in to GitHub yet, it asks you to sign in: in a browser"
    info "window when a credential manager is set up, otherwise here, for your GitHub user name"
    info "and a personal access token (GitHub takes no password). If you use an SSH key with"
    info "GitHub, stop here and run this again with --ssh."
  fi
  info "  Why:    both repos are private. git needs your sign-in to see them, to clone your"
  info "          copy and to push the public repo's files into it."
  info "  Whose:  git's own, kept by git on this PC. This script is not given it and cannot"
  info "          read it."
  info "  Reach:  the same as git on any PC: every repo your GitHub account can reach. This"
  info "          script runs git on these two repos and on the public $PUBLIC_REPO only."
  if [[ "$INTERACTIVE" == "true" ]]; then
    read -r -p "          Press Enter to go on, or q to stop this script: " answer || answer="q"
    answer=$(lower "$(printf '%s' "$answer" | tr -d '[:space:]')")
    if [[ "$answer" == "q" || "$answer" == "quit" ]]; then stop_now "you chose to stop before git looked on GitHub."; fi
  fi

  # A folder from an earlier run is carried on with, when it is that clone.
  if [[ -e "$dest" ]]; then
    [[ ! -d "$dest/.git" ]] || origin=$(run_git -C "$dest" remote get-url origin 2>/dev/null || true)
    if ! same_repo "$origin" "$core_full" && ! same_repo "$origin" "$PUBLIC_REPO"; then
      missing "$dest is already there and is not a clone of $core_full or of $PUBLIC_REPO. Move it away, or choose another folder with --folder."
      return 0
    fi
    have_clone=true
    if same_repo "$origin" "$PUBLIC_REPO"; then from_public=true; fi
  fi

  wait_for_repo "$core_full" 'Leave "Add a README file" unticked: the copy must start empty.' false
  if [[ "$STATE" == "none" ]]; then
    missing "$core_full does not answer, so your copy was not made. Create it, then run this again."
    return 0
  fi

  if [[ "$STATE" == "content" ]]; then
    if [[ "$have_clone" == "true" && "$from_public" == "true" ]]; then
      missing "$core_full already has files, and $dest is a clone of the public repo. Move $dest away and run this again: your copy is then cloned as it is."
      return 0
    fi
    if [[ "$have_clone" != "true" ]]; then
      info "$core_full already has files: cloning it as it is ..."
      if ! run_git clone "$core_url" "$dest"; then missing "$core_full could not be cloned:  git clone $core_url \"$dest\""; return 0; fi
    fi
    if [[ ! -f "$dest/examples/k3s/setup.sh" ]]; then
      missing "$core_full has no examples/k3s/setup.sh: it is not a copy of $PUBLIC_REPO. Choose another name with --core-stack-repo."
      return 0
    fi
    ok "Your copy $core_full is cloned at $dest"
    held=$(held_release "$dest")
    latest=$(public_release)
    if [[ -n "$held" && -n "$latest" && "$held" == "$latest" ]]; then ok "It holds $held, the newest public release"
    elif [[ -n "$held" ]]; then warn "Your copy holds $held; the public repo is at $latest. This script does not update a copy."
    else warn "Your copy has no release tag, so its release cannot be told (the public repo is at $latest). This script does not update a copy."; fi
  else
    if [[ "$have_clone" != "true" ]]; then
      info "Cloning $PUBLIC_REPO to $dest ..."
      if ! run_git clone "$PUBLIC_URL" "$dest"; then missing "The public repo could not be cloned:  git clone $PUBLIC_URL \"$dest\""; return 0; fi
    fi
    run_git -C "$dest" remote set-url origin "$core_url"
    info "Pushing it to $core_full ..."
    if ! run_git -C "$dest" push -u origin main --follow-tags; then
      missing "The push to $core_full did not finish (see the message above). When it is put right:  git -C \"$dest\" push -u origin main --follow-tags"
      return 0
    fi
    held=$(held_release "$dest")
    if [[ -n "$held" ]]; then ok "Your copy $core_full holds $held and is cloned at $dest"
    else ok "Your copy $core_full is made, and cloned at $dest"; fi
  fi

  wait_for_repo "$cd_full" 'Tick "Add a README file": the CD repo needs a first commit.' true
  case "$STATE" in
    none)    missing "Your CD repo $cd_full does not answer. Create it (private, with a README), then run this again." ;;
    empty)   missing "Your CD repo $cd_full has no first commit. Add a README file to it on GitHub, then run this again." ;;
    assumed) warn "Your CD repo $cd_full was not seen by git on this PC; carried on because you said it is there." ;;
    *)       ok "Your CD repo $cd_full answers" ;;
  esac

  CD_FULL="$cd_full"
  REPO_ROOT="$dest"
}

# --- Your repos --------------------------------------------------------------
# Everything about the PC is done above: GitHub comes into it only here.
section "Your repos"
if [[ "$STANDALONE" == "true" ]]; then
  if [[ "$INSTALL" != "true" ]]; then
    missing "This is not run from a clone of your copy of $PUBLIC_REPO. With --install this script makes that copy and clones it."
  elif (( ${#PROBLEMS[@]} > 0 )); then
    # The PC first: nothing is asked of GitHub until everything above is right.
    info "Your repos are made once the PC is ready. Put right what is marked [MISSING] above and run this again."
  elif ! have git; then
    missing "git is needed to make your copy. Put the tools above right, then run this again."
  else
    new_copy
  fi
else
  origin=""
  if have git; then origin=$(run_git -C "$REPO_ROOT" remote get-url origin 2>/dev/null || true); fi
  if same_repo "$origin" "$PUBLIC_REPO"; then
    missing "This clone's origin is the public repo. Create a private, empty repo of your own (https://github.com/new?name=core-stack&visibility=private), then:  git remote set-url origin https://github.com/<your-org>/core-stack.git;  git push -u origin main --follow-tags"
  elif [[ -n "$origin" ]]; then ok "This clone's origin is $origin"
  else warn "This clone's origin could not be read."; fi
fi

# --- Headlamp ----------------------------------------------------------------
# Headlamp signs people in with two applications in an Entra tenant, which the
# setup makes with the Azure CLI. That needs a tenant you administer (no Azure
# subscription). Without one, Headlamp is left out of the cluster. A stack
# file that is already there has the answer; otherwise it is asked, and
# written into the new stack file.
section "Headlamp"
HEADLAMP=false
STACK_THERE=false
[[ -z "$REPO_ROOT" || ! -f "$REPO_ROOT/stacks/$CLUSTER.json" ]] || STACK_THERE=true
if [[ "$STACK_THERE" == "true" ]]; then
  # Not in the file means the default, which is to install it.
  if [[ "$(stack_value "$REPO_ROOT" install_headlamp)" == "false" ]]; then
    ok "stacks/$CLUSTER.json leaves Headlamp out (\"install_headlamp\": false): nothing is needed from Azure"
    [[ "$WITH_HEADLAMP" != "true" ]] || warn "--with-headlamp was given, and stacks/$CLUSTER.json has \"install_headlamp\": false. The stack file decides: set it to true to install Headlamp."
  else
    HEADLAMP=true
    info "stacks/$CLUSTER.json installs Headlamp."
  fi
elif [[ "$WITH_HEADLAMP" == "true" ]]; then
  HEADLAMP=true
elif [[ "$INSTALL" == "true" && -n "$CD_FULL" ]]; then
  info "Headlamp is the cluster's web console. Its sign-in is two applications in a Microsoft Entra"
  info "tenant, which the setup makes. That needs a tenant where you are an administrator (Global"
  info "Administrator or Privileged Role Administrator). No Azure subscription is needed. Without"
  info "such a tenant, say no: the cluster is installed without Headlamp, and everything else works."
  ask "Do you have an Entra tenant you administer? (y/n)" "n"
  case "$(lower "$ANSWER")" in y|yes) HEADLAMP=true ;; esac
else
  # Nothing decided yet, and no stack file to write the answer into.
  info "Headlamp needs an Entra tenant you administer, and the Azure CLI. This script asks about it when it writes your stack file (run on its own, with --install); otherwise the stack file's \"install_headlamp\" says."
fi
if [[ "$HEADLAMP" == "true" ]]; then
  if ensure_tool az; then
    tenant=$(az account show --query tenantId --output tsv 2>/dev/null | tr -d '\r')
    if [[ -n "$tenant" ]]; then
      ok "The Azure CLI is signed in. Headlamp's Entra applications will be made in tenant $tenant"
    else
      missing "The Azure CLI is not signed in:  az login --allow-no-subscriptions"
      info "Why: the setup makes Headlamp's two applications in your Entra tenant with it."
      info "Whose: the Azure CLI's own sign-in, kept by it on this PC. This script is not given it."
      info "Reach: whatever your account can do in that tenant. The setup makes the two applications and nothing else."
    fi
  fi
elif [[ "$STACK_THERE" != "true" && "$INSTALL" == "true" && -n "$CD_FULL" ]]; then
  ok "Headlamp is left out: nothing is needed from Azure"
fi

# --- The stack file ----------------------------------------------------------
if [[ -n "$REPO_ROOT" && -n "$CD_FULL" ]]; then
  section "Stack file"
  set_stack_file "$REPO_ROOT" "$CD_FULL" "$HEADLAMP"
elif [[ -n "$REPO_ROOT" && "$STANDALONE" != "true" ]]; then
  section "Stack file"
  if [[ "$STACK_THERE" == "true" ]]; then
    cloud=$(stack_value "$REPO_ROOT" cloud)
    if [[ "$cloud" == "local" ]]; then ok "stacks/$CLUSTER.json is there, for a local cluster. Its CD repo: $(stack_value "$REPO_ROOT" cd_repo)"
    else missing "stacks/$CLUSTER.json has \"cloud\": \"$cloud\". A local cluster has no cloud: its stack file says \"cloud\": \"local\", with no AWS, Azure or Google Cloud settings (see stacks/example-k3s.json). Change it, commit and push."; fi
  else
    missing "There is no stacks/$CLUSTER.json. Copy stacks/example-k3s.json to it, set cd_repo to your CD repo (and \"install_headlamp\": false if you have no Entra tenant you administer), commit and push."
  fi
fi
# === end of the part the two scripts share ===================================

# --- Kernel ------------------------------------------------------------------
# k3s runs in a container here, on this PC's own kernel (Windows and macOS
# have podman's machine, whose kernel has all of this). A container cannot
# load kernel modules, so what k3s needs must be loaded on the PC first, and
# a small kernel (some cloud and VM images ship one) may not have a module
# at all. Each module is: loaded (or built into the kernel), there but not
# loaded, or not in this kernel.
section "Kernel"
PATH="$PATH:/sbin:/usr/sbin"
KERNEL="$(uname -r)"
MODULES_FILE=/etc/modules-load.d/gom-k3s.conf
module_state() { # <module>   -> loaded | available | absent
  local name="${1//-/_}"
  if [[ -d "/sys/module/$name" ]]; then echo loaded; return; fi
  if grep -qE "/${name//_/[-_]}\.ko" "/lib/modules/$KERNEL/modules.builtin" 2>/dev/null; then echo loaded; return; fi
  if have modinfo && modinfo "$1" >/dev/null 2>&1; then echo available; else echo absent; fi
}
# <module> <what it is for>. Loads it with --install, and has it loaded at
# each start of the PC.
need_module() {
  local module="$1" what="$2"
  case "$(module_state "$module")" in
    loaded) ok "kernel module $module ($what)" ;;
    available)
      if [[ "$INSTALL" == "true" ]] && $SUDO modprobe "$module" 2>/dev/null; then
        grep -qx "$module" "$MODULES_FILE" 2>/dev/null || echo "$module" | $SUDO tee -a "$MODULES_FILE" >/dev/null
        ok "kernel module $module ($what): loaded now, and at each start ($MODULES_FILE)"
      else
        missing "The kernel module $module ($what) is not loaded:  sudo modprobe $module  (and add it to $MODULES_FILE to have it after a restart)"
      fi ;;
    *) missing "This kernel ($KERNEL) has no module $module ($what). A small cloud or VM kernel leaves modules out: install the distribution's full kernel (Debian: linux-image-amd64 or linux-image-arm64; Ubuntu: linux-image-generic), restart, and run this again." ;;
  esac
}
need_module overlay      "container file systems"
need_module br_netfilter "pod traffic through Kubernetes services"
need_module vxlan        "Flannel, the pod network"
need_module nf_conntrack "connection tracking for services"
# The service rules (kube-proxy, and ServiceLB for ports 80 and 443) are
# written with iptables, in either of its two kernel forms.
if [[ "$(module_state nf_tables)" == loaded || "$(module_state iptable_nat)" == loaded ]]; then
  ok "kernel firewall rules (nf_tables or iptables), for services and ServiceLB"
elif [[ "$(module_state nf_tables)" == available ]]; then
  need_module nf_tables "service rules and ServiceLB"
else
  need_module iptable_nat "service rules and ServiceLB"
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
  echo "Next:"
  echo "  cd $REPO_ROOT"
  if [[ -n "$STACK_WRITTEN" ]]; then
    echo "  git add $STACK_WRITTEN"
    echo "  git commit -m \"$CLUSTER stack file\""
    echo "  git push"
    echo "Then follow examples/k3s/README.md from 'Fill the image cache'."
  else
    echo "Then follow the steps in examples/k3s/README.md."
  fi
  exit 0
fi
echo "${RED}${#PROBLEMS[@]} thing(s) to put right:${OFF}"
for p in "${PROBLEMS[@]}"; do echo "  - $p"; done
if [[ "$INSTALL" != "true" ]] && have apt-get; then
  echo ""
  echo "Run each command above, or let this script do it:  bash $0 --install"
fi
exit 1
