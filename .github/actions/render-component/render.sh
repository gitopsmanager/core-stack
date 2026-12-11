#!/usr/bin/env bash
# Copyright (c) 2026 GitOps Manager, S.L.
# SPDX-License-Identifier: Apache-2.0
# Render a wrapper chart with layered values into the CD repo folder for one
# component on one cluster (layout.py says what goes in it, and who owns which
# values and patch files). Called by action.yml; every input arrives as an
# environment variable.
set -euo pipefail

: "${CHART_DIR:?}" "${RELEASE:?}" "${COMPONENT:?}" "${NAMESPACE:?}" "${CLOUD:?}" "${ENVIRONMENT:?}" "${CLUSTER:?}" "${OUTPUT_DIR:?}"

[ -f "$CHART_DIR/Chart.yaml" ] || { echo "::error::No Chart.yaml in $CHART_DIR"; exit 1; }
case "$CLOUD" in aws|azure|gcp) ;; *) echo "::error::cloud must be aws, azure or gcp, got '$CLOUD'"; exit 1 ;; esac
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
names=(--cloud "$CLOUD" --environment "$ENVIRONMENT" --cluster "$CLUSTER" --component "$COMPONENT" --release "$RELEASE")

# Helm state of its own, so a reused runner never sees another job's repos.
export HELM_CONFIG_HOME="$RUNNER_TEMP/helm/config"
export HELM_CACHE_HOME="$RUNNER_TEMP/helm/cache"
export HELM_DATA_HOME="$RUNNER_TEMP/helm/data"

# Dependencies: every https repository named in Chart.yaml is added, then the
# pinned versions are fetched. Chart.lock, when present, is honoured by build.
i=0
while read -r repo; do
  [ -n "$repo" ] || continue
  i=$((i + 1))
  helm repo add "dep$i" "$repo" --force-update >/dev/null
done < <(grep -E '^[[:space:]]*repository:[[:space:]]*https?://' "$CHART_DIR/Chart.yaml" \
         | sed -E 's/^[[:space:]]*repository:[[:space:]]*//; s/["'\'']//g; s/[[:space:]]+$//' | sort -u)
if grep -qE '^dependencies:' "$CHART_DIR/Chart.yaml"; then
  helm dependency build "$CHART_DIR" >/dev/null
fi

# The folder is replaced: whatever the last run left (a values or patch file
# since deleted) must not survive into this one.
rm -rf "$OUTPUT_DIR"
mkdir -p "$OUTPUT_DIR"

# Values, last wins: ours (values.yaml, values-subscription.yaml in the
# subscription's copy only, values-<cloud>.yaml), then the client's
# (values.<environment>.yaml, values.<cluster>.yaml). Copied into the folder
# first; the render reads the copies, so the CD repo holds what was used.
python3 "$here/layout.py" stage --chart-dir "$CHART_DIR" --client-dir "${CLIENT_DIR:-}" --out-dir "$OUTPUT_DIR" "${names[@]}" >/dev/null

# A check that may adjust the values (eck-stack's adopts live storage into the
# copied values.<cluster>.yaml) or stop the run. After sign-in, before the render.
if [ -n "${PRE_RENDER:-}" ]; then
  VALUES_DIR="$OUTPUT_DIR/values" python3 "$PRE_RENDER"
fi
mapfile -t files < <(python3 "$here/layout.py" order --out-dir "$OUTPUT_DIR" "${names[@]}")

args=()
for f in "${files[@]}"; do args+=(-f "$f"); done
while IFS= read -r kv; do
  kv="${kv#"${kv%%[![:space:]]*}"}"; kv="${kv%"${kv##*[![:space:]]}"}"
  [ -n "$kv" ] || continue
  case "$kv" in *=*) ;; *) echo "::error::set_values line is not key=value: '$kv'"; exit 1 ;; esac
  # --set-string: an address or subnet list must never be read as a number.
  # Commas in the value are escaped, or Helm splits "subnet-a,subnet-b" into
  # a second key.
  key="${kv%%=*}"; val="${kv#*=}"
  args+=(--set-string "$key=${val//,/\\,}")
done <<< "${SET_VALUES:-}"

# Typed: --set, so 3 stays a number and true a boolean. For counts and
# switches; anything that must stay a string goes in set_values above.
while IFS= read -r kv; do
  kv="${kv#"${kv%%[![:space:]]*}"}"; kv="${kv%"${kv##*[![:space:]]}"}"
  [ -n "$kv" ] || continue
  case "$kv" in *=*) ;; *) echo "::error::set_typed_values line is not key=value: '$kv'"; exit 1 ;; esac
  key="${kv%%=*}"; val="${kv#*=}"
  args+=(--set "$key=${val//,/\\,}")
done <<< "${SET_TYPED_VALUES:-}"

# Base64: a JSON object of key -> string; each value is base64-encoded and
# passed with --set-string. For a value that spans lines (a PEM), which the
# one-per-line inputs above cannot carry. Applied last; empty values skipped.
if [ -n "${SET_BASE64_VALUES:-}" ]; then
  b64_lines=$(python3 -c '
import base64, json, re, sys
try:
    d = json.loads(sys.argv[1])
except ValueError as e:
    sys.exit(f"::error::set_base64_values is not JSON: {e}")
if not isinstance(d, dict):
    sys.exit("::error::set_base64_values must be a JSON object of key -> string")
for k, v in d.items():
    if not re.fullmatch(r"[A-Za-z0-9_.-]+", k) or not isinstance(v, str):
        sys.exit(f"::error::set_base64_values: bad key, or a value that is not a string, for {k!r}")
    if v.strip():
        print(k + "=" + base64.b64encode(v.encode()).decode())
' "$SET_BASE64_VALUES")
  while IFS= read -r kv; do
    [ -n "$kv" ] && args+=(--set-string "$kv")
  done <<< "$b64_lines"
fi

# A local test cluster (GOM_LOCAL_CLUSTER=true on the runner; examples/k3s).
# A render never sees the cluster, so the charts are told: the secret store
# and the StorageClass are the cluster's own instead of a cloud's.
if [ "${GOM_LOCAL_CLUSTER:-}" = true ]; then
  args+=(--set global.gom.local=true)
fi

printf '%s\n' "${files[@]}" | sed 's/^/values: /'
{
  echo "values_files<<EOF"
  printf '%s\n' "${files[@]}"
  echo "EOF"
} >> "$GITHUB_OUTPUT"

tmp="$RUNNER_TEMP/rendered-$RELEASE.yaml"
helm template "$RELEASE" "$CHART_DIR" --namespace "$NAMESPACE" --include-crds "${args[@]}" > "$tmp"

# Parsed, not grepped (filter.py): first drop the upstream objects the wrapper
# replaces (render-drop.yaml beside Chart.yaml, when there is one), then
# refuse any Secret carrying data or stringData, whose value would be in git.
# An empty Secret, which an operator fills on the cluster, is allowed.
filtered="$RUNNER_TEMP/filtered-$RELEASE.yaml"
drop=()
[ -f "$CHART_DIR/render-drop.yaml" ] && drop=("$CHART_DIR/render-drop.yaml")
if ! python3 "$here/filter.py" "$tmp" "$filtered" "${drop[@]}"; then
  rm -f "$tmp" "$filtered"
  exit 1
fi
rm -f "$tmp"
tmp="$filtered"

python3 "$here/layout.py" finish --rendered "$tmp" --chart-dir "$CHART_DIR" --client-dir "${CLIENT_DIR:-}" --out-dir "$OUTPUT_DIR" \
  "${names[@]}" --namespace "$NAMESPACE" \
  --core-stack-repo "${CORE_STACK_REPO:-}" --core-stack-ref "${CORE_STACK_REF:-}" \
  --cd-repo-url "${CD_REPO_URL:-}" --app-path "${APP_PATH:-}"
rm -f "$tmp"

# What Argo CD will apply: the overlay must build, patches and all, before
# anything is committed.
overlay="$OUTPUT_DIR/overlays/$ENVIRONMENT"
if command -v kustomize >/dev/null 2>&1; then
  build=(kustomize build "$overlay")
elif command -v kubectl >/dev/null 2>&1; then
  build=(kubectl kustomize "$overlay")
else
  echo "::error::Neither kustomize nor kubectl is installed: the overlay cannot be checked"; exit 1
fi
if ! "${build[@]}" > "$RUNNER_TEMP/overlay-$RELEASE.yaml" 2> "$RUNNER_TEMP/overlay-$RELEASE.err"; then
  echo "::error::The overlay does not build (a patch that matches nothing, or a bad patch): $(tr '\n' ' ' < "$RUNNER_TEMP/overlay-$RELEASE.err")"
  exit 1
fi
rm -f "$RUNNER_TEMP/overlay-$RELEASE.yaml" "$RUNNER_TEMP/overlay-$RELEASE.err"

crds=""
[ -f "$OUTPUT_DIR/base/crds.yaml" ] && crds="$OUTPUT_DIR/base/crds.yaml"
echo "crds_file=$crds" >> "$GITHUB_OUTPUT"
echo "Rendered into $OUTPUT_DIR"
