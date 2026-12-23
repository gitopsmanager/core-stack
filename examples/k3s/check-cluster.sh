#!/usr/bin/env bash
# Copyright (c) 2026 GitOps Manager, S.L.
# SPDX-License-Identifier: Apache-2.0
#
# Check that what the local k3s cluster has stored still works: the GitHub App
# that writes your CD repo, and Argo CD's admin sign-in. Run it after a
# restart, before a workflow:
#
#   bash examples/k3s/check-cluster.sh
#
# Nothing to give it. It finds a Python that runs on this PC, whatever it is
# called (find-python.sh), reads your CD repo from the cluster's stack file,
# and uses the kubeconfig the setup wrote. The check itself is
# check-cluster.py, beside this; anything after the options below is passed
# on to it (--only app, --only argocd).
#
#   --cluster <name>   default: k3s-local (stacks/<name>.json)
#   --work-dir <dir>   where the setup wrote the kubeconfig (default:
#                      ~/.gom-k3s, or GOM_K3S_WORK_DIR)
set -euo pipefail

CLUSTER="k3s-local"
WORK_DIR="${GOM_K3S_WORK_DIR:-$HOME/.gom-k3s}"
PASS=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    --cluster)  [[ -n "${2:-}" ]] || { echo "ERROR: --cluster needs a value." >&2; exit 2; }; CLUSTER="$2"; shift 2 ;;
    --work-dir) [[ -n "${2:-}" ]] || { echo "ERROR: --work-dir needs a value." >&2; exit 2; }; WORK_DIR="$2"; shift 2 ;;
    -h|--help)  sed -n '4,/^set -euo/p' "$0" | sed '$d' | sed 's/^# \{0,1\}//'; exit 0 ;;
    *)          PASS+=("$1"); shift ;;
  esac
done

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
native_path() {
  if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf '%s' "$1"; fi
}

# shellcheck source=find-python.sh
source "$SCRIPT_DIR/find-python.sh"
find_python || { echo "ERROR: $PYTHON_PROBLEM" >&2; exit 1; }

STACK_FILE="$REPO_ROOT/stacks/$CLUSTER.json"
[[ -f "$STACK_FILE" ]] || { echo "ERROR: there is no stacks/$CLUSTER.json in $REPO_ROOT. Give the cluster's name with --cluster." >&2; exit 1; }
CD_REPO=$(python3 -c 'import json,sys
try: print(json.load(open(sys.argv[1],encoding="utf-8")).get("cd_repo") or "")
except Exception: pass' "$(native_path "$STACK_FILE")")
if [[ -z "$CD_REPO" || "$CD_REPO" == *"<"* ]]; then
  echo "ERROR: stacks/$CLUSTER.json does not name your CD repo (cd_repo)." >&2; exit 1
fi

KUBECONFIG_FILE="$WORK_DIR/kubeconfig"
[[ -f "$KUBECONFIG_FILE" ]] || { echo "ERROR: there is no kubeconfig at $KUBECONFIG_FILE. The setup (examples/k3s/setup.sh) writes it; give its folder with --work-dir." >&2; exit 1; }
command -v kubectl >/dev/null 2>&1 || { echo "ERROR: kubectl was not found on the PATH." >&2; exit 1; }
if ! kubectl --kubeconfig "$(native_path "$KUBECONFIG_FILE")" get --raw /version >/dev/null 2>&1; then
  echo "ERROR: the cluster does not answer. Start it first:" >&2
  echo "         podman machine start" >&2
  echo "         podman start gom-registry k3s" >&2
  echo "         podman start gom-runner" >&2
  exit 1
fi

echo "Cluster $CLUSTER, CD repo $CD_REPO"
exec python3 "$(native_path "$SCRIPT_DIR/check-cluster.py")" --cd-repo "$CD_REPO" --cluster "$CLUSTER" \
  --kubeconfig "$(native_path "$KUBECONFIG_FILE")" ${PASS[@]+"${PASS[@]}"}
