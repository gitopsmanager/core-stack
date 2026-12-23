#!/usr/bin/env bash
# Copyright (c) 2026 GitOps Manager, S.L.
# SPDX-License-Identifier: Apache-2.0
# =============================================================================
# image-cache.sh
#
# A local copy of every image the stack uses, for the k3s test cluster, so an
# install or an upgrade does not wait on, or fail on, the public registries.
#
#   fill     Starts a registry container (gom-registry) if there is none, then
#            for each image in the list: podman pull, podman push into the
#            registry. Images already in the registry are skipped. More images
#            can be named after the command; they are added to the list.
#   record   Writes a list of your own: everything the running k3s cluster
#            holds or names in a workload. Adds to the list; never takes a
#            line out.
#   status   What the list has, and which of it the registry holds.
#   remove   Removes the registry container and its volume: the whole cache.
#
# Which list: with --release <name>, the release's own, release/<name>/images.txt
# in this checkout (written by the release build from a render of every
# component at its pinned version, plus the images k3s itself runs). It is
# read, never written. For an upgrade test fill once for each release.
# Without --release, a list of your own in the work folder, which record and
# the names given to fill add to.
#
# The cluster uses the cache whenever setup.sh makes it: k3s is
# then told to ask gom-registry first for every registry the cache has images
# from. An image the cache does not have is pulled from its own registry as
# before, so a gap in the list costs a normal pull and nothing else.
#
# Nothing in the stack changes: image names, tags and pull policies stay as
# the charts have them. A pod with the pull policy Always asks the cache, not
# the internet. A moving tag (latest, or no tag) is therefore served as it was
# when "fill" ran; "fill --refresh" pulls every image again.
#
# The images are stored in the cache under the name of the registry they came
# from: docker.io/library/busybox:latest is gom-registry:5000/docker.io/library/busybox:latest.
#
# Only for a local k3s test cluster. Run it from Git Bash on Windows, or bash
# on Linux or macOS.
# =============================================================================
set -euo pipefail

WORK_DIR="${GOM_K3S_WORK_DIR:-$HOME/.gom-k3s}"
LIST_FILE=""
RELEASE=""
PORT=""
REFRESH="false"
ASSUME_YES="false"
REGISTRY_IMAGE="docker.io/library/registry:3"

REGISTRY_CONTAINER="gom-registry"
REGISTRY_VOLUME="gom-registry-data"
K3S_CONTAINER="k3s"
NETWORK="gom-local"

usage() {
  cat <<'USAGE'
Usage:
  image-cache.sh fill [options] [image ...]
  image-cache.sh record [options]
  image-cache.sh status [options]
  image-cache.sh remove [--yes]

  --release <name>    fill, status: use the release's list,
                      release/<name>/images.txt in this checkout (2026Q3).
  --list <file>       A list of your own, one image a line (default:
                      <work dir>/images.txt). Lines starting with # are notes.
  --work-dir <dir>    Default: ~/.gom-k3s, or GOM_K3S_WORK_DIR.
  --port <port>       The port the registry is published on, on this PC only,
                      for filling it. Default: 5000, or the next free port up
                      to 5010 when 5000 is taken (on a Mac, AirPlay Receiver
                      holds it). A registry that is already there keeps the
                      port it was made with, and that port is used.
  --refresh           fill: pull and push every image again, also the ones the
                      registry already holds.
  --registry-image <image>
                      Default: docker.io/library/registry:3
  --yes               remove: do not ask.
  -h, --help          This text.

Needs: podman and curl; record also needs the k3s container running.
USAGE
}

info()    { echo -e "\n\033[1;34m[INFO]\033[0m $*"; }
success() { echo -e "\033[1;32m[OK]\033[0m $*"; }
warn()    { echo -e "\033[1;33m[WARN]\033[0m $*"; }
error()   { echo -e "\033[1;31m[ERROR]\033[0m $*" >&2; exit 1; }

need_value() { [[ -n "${2:-}" ]] || { echo "ERROR: $1 needs a value." >&2; exit 1; }; }

COMMAND="${1:-}"
[[ -n "$COMMAND" ]] || { usage >&2; exit 1; }
shift
EXTRA_IMAGES=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    --list)           need_value "$1" "${2:-}"; LIST_FILE="$2"; shift 2 ;;
    --release)        need_value "$1" "${2:-}"; RELEASE="$2"; shift 2 ;;
    --work-dir)       need_value "$1" "${2:-}"; WORK_DIR="$2"; shift 2 ;;
    --port)           need_value "$1" "${2:-}"; PORT="$2"; shift 2 ;;
    --registry-image) need_value "$1" "${2:-}"; REGISTRY_IMAGE="$2"; shift 2 ;;
    --refresh)        REFRESH="true"; shift ;;
    --yes)            ASSUME_YES="true"; shift ;;
    -h|--help)        usage; exit 0 ;;
    -*) echo "ERROR: Unknown argument: $1" >&2; usage >&2; exit 1 ;;
    *)  EXTRA_IMAGES+=("$1"); shift ;;
  esac
done
[[ -z "$PORT" || "$PORT" =~ ^[0-9]+$ ]] || error "--port '$PORT' is not a port."
# A release's list belongs to the release: read here, written only by the
# release build.
if [[ -n "$RELEASE" ]]; then
  [[ "$RELEASE" =~ ^[A-Za-z0-9._-]+$ ]] || error "--release '$RELEASE' is not a release name."
  [[ -z "$LIST_FILE" ]] || error "Give --release or --list, not both."
  [[ "$COMMAND" == "fill" || "$COMMAND" == "status" ]] || error "--release is for fill and status."
  [[ ${#EXTRA_IMAGES[@]} -eq 0 ]] || error "With --release the list is the release's. Name extra images in a run without it."
  REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
  LIST_FILE="$REPO_ROOT/release/$RELEASE/images.txt"
  [[ -f "$LIST_FILE" ]] || error "There is no $LIST_FILE. This checkout has: $(cd "$REPO_ROOT/release" 2>/dev/null && ls | tr '
' ' ')"
fi
[[ -n "$LIST_FILE" ]] || LIST_FILE="$WORK_DIR/images.txt"
if [[ "$COMMAND" != "fill" && ${#EXTRA_IMAGES[@]} -gt 0 ]]; then
  error "Only fill takes image names: ${EXTRA_IMAGES[*]}"
fi

# Git Bash on Windows rewrites arguments that look like Unix paths before a
# Windows program sees them. Nothing podman is given here is a Windows file.
export MSYS_NO_PATHCONV=1

command -v podman >/dev/null || error "podman was not found."
podman info >/dev/null 2>&1 || error "podman does not answer. Start its machine: podman machine start"

# The port the registry is published on, on this PC. Only this script uses
# it, to fill and to look: the cluster reaches the registry by its name on
# podman's network, on the registry's own port, whatever this one is.
#   - A registry that is already there: the port it was made with.
#   - A new one: --port, or 5000, or the next port nothing is listening on.
# remove and record do not use it.
port_in_use() { (exec 3<>"/dev/tcp/127.0.0.1/$1") 2>/dev/null; }
if [[ "$COMMAND" != "fill" && "$COMMAND" != "status" ]]; then
  PORT="${PORT:-5000}"
elif podman container exists "$REGISTRY_CONTAINER" 2>/dev/null; then
  PUBLISHED=$(podman inspect "$REGISTRY_CONTAINER" \
    --format '{{with index .HostConfig.PortBindings "5000/tcp"}}{{(index . 0).HostPort}}{{end}}' 2>/dev/null || true)
  [[ "$PUBLISHED" =~ ^[0-9]+$ ]] || error "Could not read the port the registry $REGISTRY_CONTAINER is published on. Remove it (image-cache.sh remove) and fill it again."
  if [[ -n "$PORT" && "$PORT" != "$PUBLISHED" ]]; then
    error "The registry $REGISTRY_CONTAINER is already there, published on port $PUBLISHED, not $PORT. Leave --port out, or remove the registry first (image-cache.sh remove)."
  fi
  PORT="$PUBLISHED"
elif [[ -z "$PORT" ]]; then
  for candidate in 5000 5001 5002 5003 5004 5005 5006 5007 5008 5009 5010; do
    if ! port_in_use "$candidate"; then PORT="$candidate"; break; fi
  done
  [[ -n "$PORT" ]] || error "Ports 5000 to 5010 are all in use on this PC. Name a free one with --port."
  if [[ "$PORT" != "5000" && "$COMMAND" == "fill" ]]; then
    echo "Port 5000 is in use on this PC (on a Mac, AirPlay Receiver holds it), so the registry will be published on port $PORT."
  fi
fi
LOCAL="localhost:$PORT"

# An image name in full: registry/path:tag. "busybox" is
# docker.io/library/busybox:latest, the way Kubernetes and podman read it.
# Prints nothing for a name pinned by digest: a pull and a push cannot be
# relied on to keep the digest, so those are left to their own registry.
full_name() {
  local ref="$1" host rest last
  [[ "$ref" != *@* ]] || return 0
  host="${ref%%/*}"
  if [[ "$ref" == */* && ( "$host" == *.* || "$host" == *:* || "$host" == "localhost" ) ]]; then
    rest="${ref#*/}"
  else
    host="docker.io"; rest="$ref"
  fi
  # Docker Hub's official images live under library/, named or not.
  if [[ "$host" == "docker.io" && "$rest" != */* ]]; then rest="library/$rest"; fi
  last="${rest##*/}"
  [[ "$last" == *:* ]] || rest="$rest:latest"
  printf '%s/%s\n' "$host" "$rest"
}

# The list's images, in full, once each.
read_list() {
  [[ -f "$LIST_FILE" ]] || return 0
  local line
  while IFS= read -r line || [[ -n "$line" ]]; do
    line="${line%%#*}"; line="${line//[[:space:]]/}"
    [[ -n "$line" ]] || continue
    full_name "$line"
  done < "$LIST_FILE" | sort -u
}

# Add names to the list, keeping what is there. Prints how many were new.
add_to_list() {
  mkdir -p "$(dirname "$LIST_FILE")"
  [[ -f "$LIST_FILE" ]] || printf '# Images for image-cache.sh fill, one a line.\n' > "$LIST_FILE"
  local have name new=0
  have="$(read_list)"
  while IFS= read -r name; do
    [[ -n "$name" ]] || continue
    if ! grep -qxF -- "$name" <<<"$have"; then
      printf '%s\n' "$name" >> "$LIST_FILE"
      have="$have"$'\n'"$name"
      new=$((new + 1))
    fi
  done
  echo "$new"
}

# Does the registry hold this image (registry/path:tag)?
in_registry() {
  local name="$1" code
  code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 20 -I \
    -H 'Accept: application/vnd.oci.image.manifest.v1+json' \
    -H 'Accept: application/vnd.oci.image.index.v1+json' \
    -H 'Accept: application/vnd.docker.distribution.manifest.v2+json' \
    -H 'Accept: application/vnd.docker.distribution.manifest.list.v2+json' \
    "http://$LOCAL/v2/${name%:*}/manifests/${name##*:}" || true)
  [[ "$code" == "200" ]]
}

registry_running() {
  podman container exists "$REGISTRY_CONTAINER" 2>/dev/null \
    && [[ "$(podman inspect "$REGISTRY_CONTAINER" --format '{{.State.Running}}')" == "true" ]]
}

wait_for_registry() {
  for _ in $(seq 1 30); do
    [[ "$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 "http://$LOCAL/v2/" || true)" == "200" ]] && return 0
    sleep 1
  done
  podman logs --tail 20 "$REGISTRY_CONTAINER" >&2 2>&1 || true
  error "The registry does not answer on http://$LOCAL. Its last lines are above."
}

start_registry() {
  command -v curl >/dev/null || error "curl was not found."
  if podman container exists "$REGISTRY_CONTAINER" 2>/dev/null; then
    registry_running || podman start "$REGISTRY_CONTAINER" >/dev/null
  else
    # On the cluster's network, so k3s reaches it by name. The port is
    # published on this PC only, for the pushes.
    podman network exists "$NETWORK" 2>/dev/null || podman network create "$NETWORK" >/dev/null
    podman run -d --name "$REGISTRY_CONTAINER" --hostname "$REGISTRY_CONTAINER" \
      --network "$NETWORK" --restart unless-stopped \
      -p "127.0.0.1:$PORT:5000" \
      -v "$REGISTRY_VOLUME:/var/lib/registry" \
      "$REGISTRY_IMAGE" >/dev/null
    success "Started the registry $REGISTRY_CONTAINER (volume $REGISTRY_VOLUME)."
  fi
  wait_for_registry
}

case "$COMMAND" in
# =============================================================================
record)
  info "Images of the running cluster"
  podman container exists "$K3S_CONTAINER" 2>/dev/null || error "There is no container named $K3S_CONTAINER."
  # What the node holds (everything pulled so far, old versions too), and what
  # the workloads name (also the ones scaled to nothing, never pulled).
  held=$(podman exec "$K3S_CONTAINER" crictl images 2>/dev/null \
    | awk 'NR > 1 && $1 != "<none>" && $2 != "<none>" { print $1 ":" $2 }') \
    || error "Could not list the images in $K3S_CONTAINER."
  named=$(podman exec "$K3S_CONTAINER" kubectl get pods,deployments,statefulsets,daemonsets,cronjobs,jobs \
    --all-namespaces \
    --output 'jsonpath={range .items[*]}{range ..containers[*]}{.image}{"\n"}{end}{range ..initContainers[*]}{.image}{"\n"}{end}{end}' 2>/dev/null) \
    || error "Could not read the workloads in $K3S_CONTAINER."
  digests=$(printf '%s\n%s\n' "$held" "$named" | grep -c '@' || true)
  names=$(printf '%s\n%s\n' "$held" "$named" | while IFS= read -r ref; do
    [[ -n "$ref" ]] && full_name "$ref"
  done | sort -u)
  new=$(add_to_list <<<"$names")
  success "$LIST_FILE: $(read_list | wc -l | tr -d ' ') images, $new of them new."
  [[ "$digests" == "0" ]] || warn "$digests names are pinned by digest and were left out; those are pulled from their own registry."
  ;;

# =============================================================================
fill)
  if [[ ${#EXTRA_IMAGES[@]} -gt 0 ]]; then
    for image in "${EXTRA_IMAGES[@]}"; do
      [[ -n "$(full_name "$image")" ]] || error "$image is pinned by digest; the cache holds names with a tag only."
    done
    new=$(for image in "${EXTRA_IMAGES[@]}"; do full_name "$image"; done | add_to_list)
    [[ "$new" == "0" ]] || success "Added $new to $LIST_FILE."
  fi
  [[ -f "$LIST_FILE" ]] || error "There is no list at $LIST_FILE. Use --release <name>, or run: image-cache.sh record"
  mapfile -t IMAGES < <(read_list)
  [[ ${#IMAGES[@]} -gt 0 ]] || error "$LIST_FILE names no images."

  info "Registry"
  start_registry
  success "The registry answers on http://$LOCAL."

  info "Images: ${#IMAGES[@]} in $LIST_FILE"
  mkdir -p "$WORK_DIR"
  pushed=0; skipped=0; FAILED=""
  for name in "${IMAGES[@]}"; do
    if [[ "$REFRESH" != "true" ]] && in_registry "$name"; then
      skipped=$((skipped + 1)); continue
    fi
    # podman's own copy is only a stopover: it is taken away again, unless
    # podman had the image before.
    had="false"; podman image exists "$name" 2>/dev/null && had="true"
    if ! podman pull --quiet "$name" >/dev/null 2>"$WORK_DIR/.image-cache.err"; then
      warn "pull failed: $name ($(tail -1 "$WORK_DIR/.image-cache.err" | cut -c1-200))"
      FAILED="$FAILED $name"; continue
    fi
    if podman push --quiet --tls-verify=false "$name" "$LOCAL/$name" >/dev/null 2>"$WORK_DIR/.image-cache.err"; then
      echo "  pushed  $name"; pushed=$((pushed + 1))
    else
      warn "push failed: $name ($(tail -1 "$WORK_DIR/.image-cache.err" | cut -c1-200))"
      FAILED="$FAILED $name"
    fi
    [[ "$had" == "true" ]] || podman rmi "$name" >/dev/null 2>&1 || true
  done
  rm -f "$WORK_DIR/.image-cache.err"
  success "$pushed pushed, $skipped already there."
  if [[ -n "$FAILED" ]]; then
    error "Not in the cache:$FAILED
Run fill again when the registry they come from can be reached."
  fi
  ;;

# =============================================================================
status)
  command -v curl >/dev/null || error "curl was not found."
  registry_running || error "The registry $REGISTRY_CONTAINER is not running. Run: image-cache.sh fill"
  wait_for_registry
  mapfile -t IMAGES < <(read_list)
  there=0; missing=0
  for name in "${IMAGES[@]}"; do
    if in_registry "$name"; then there=$((there + 1)); else echo "  missing  $name"; missing=$((missing + 1)); fi
  done
  echo "$LIST_FILE: ${#IMAGES[@]} images; $there in the registry, $missing missing."
  # setup.sh gives k3s its registry settings as /gom-registries.yaml.
  if ! podman container exists "$K3S_CONTAINER" 2>/dev/null; then
    echo "No cluster yet: setup.sh makes one that asks the cache first."
  elif podman exec "$K3S_CONTAINER" sh -c 'test -f /gom-registries.yaml || test -f /etc/rancher/k3s/registries.yaml' 2>/dev/null; then
    echo "The cluster $K3S_CONTAINER asks the cache first."
  else
    echo "The cluster $K3S_CONTAINER has no registry settings, so it does not ask the cache. Make it again with setup.sh."
  fi
  ;;

# =============================================================================
remove)
  if [[ "$ASSUME_YES" != "true" ]]; then
    read -r -p "Type 'remove' to remove the registry $REGISTRY_CONTAINER and every image in it: " answer
    [[ "$answer" == "remove" ]] || error "Not removed."
  fi
  if podman container exists "$REGISTRY_CONTAINER" 2>/dev/null; then
    podman rm --force "$REGISTRY_CONTAINER" >/dev/null
    success "Removed the container $REGISTRY_CONTAINER."
  fi
  if podman volume exists "$REGISTRY_VOLUME" 2>/dev/null; then
    podman volume rm "$REGISTRY_VOLUME" >/dev/null
    success "Removed the volume $REGISTRY_VOLUME."
  fi
  echo "The list $LIST_FILE is left. The cluster pulls from the public registries again."
  ;;

*) echo "ERROR: Unknown command: $COMMAND" >&2; usage >&2; exit 1 ;;
esac
