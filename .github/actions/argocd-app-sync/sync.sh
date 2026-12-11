#!/usr/bin/env bash
# Copyright (c) 2026 GitOps Manager, S.L.
# SPDX-License-Identifier: Apache-2.0
# Create or update an Argo CD Application and wait for Synced + Healthy.
# Called by action.yml; every input arrives as an environment variable.
set -euo pipefail

: "${APP:?}" "${ARGO_NS:?}" "${PROJECT:?}" "${REPO_URL:?}" "${REVISION:?}" "${APP_PATH:?}" "${DEST_NS:?}" "${TIMEOUT:?}"

kubectl get namespace "$ARGO_NS" >/dev/null 2>&1 \
  || { echo "::error::No '$ARGO_NS' namespace: is Argo CD installed on this cluster?"; exit 1; }
kubectl -n "$ARGO_NS" get appproject "$PROJECT" >/dev/null 2>&1 \
  || { echo "::error::Argo CD project '$PROJECT' does not exist; the argo-cd component creates it (Terraform installs it with the cluster)."; exit 1; }

# ignoreDifferences, from a JSON array, as a YAML block for the spec below
# (JSON is YAML, so each entry goes in as one flow mapping). Checked here so a
# bad input stops before anything is applied.
ignore_block=""
respect_option=""
if [ -n "${IGNORE_DIFFERENCES:-}" ]; then
  ignore_block=$(python3 -c '
import json, sys
try:
    entries = json.loads(sys.argv[1])
except ValueError as e:
    sys.exit(f"::error::ignore_differences is not JSON: {e}")
if not isinstance(entries, list) or not all(isinstance(e, dict) and e.get("kind") for e in entries):
    sys.exit("::error::ignore_differences must be a JSON array of objects, each with a kind")
allowed = {"group", "kind", "name", "namespace", "jsonPointers", "jqPathExpressions", "managedFieldsManagers"}
for e in entries:
    extra = set(e) - allowed
    if extra:
        sys.exit(f"::error::ignore_differences: unknown field(s) {sorted(extra)} in {e}")
if entries:
    print("  ignoreDifferences:")
    for e in entries:
        print("    - " + json.dumps(e))
' "$IGNORE_DIFFERENCES")
  # Without it, a sync would still write the ignored fields back.
  if [ -n "$ignore_block" ]; then
    respect_option="      - RespectIgnoreDifferences=true"
  fi
fi

# A cluster's own folder (cd-files.yml): every YAML file under the path, minus
# the exclusions. A component's overlay is one folder, read as it is.
directory_block=""
if [ "${DIR_RECURSE:-false}" = true ]; then
  directory_block="    directory:
      recurse: true"
  if [ -n "${DIR_EXCLUDE:-}" ]; then
    directory_block="$directory_block
      exclude: '${DIR_EXCLUDE}'"
  fi
fi
namespace_option="      - CreateNamespace=true"
create_ns_json=true
if [ "${CREATE_NAMESPACE:-true}" != true ]; then
  namespace_option=""
  create_ns_json=false
fi

# Server-side apply, owned by this field manager: re-running updates the spec
# in place, and changes made by Argo CD itself (status, operation) are left alone.
kubectl apply --server-side --field-manager=core-stack --force-conflicts -f - <<EOF
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: ${APP}
  namespace: ${ARGO_NS}
  labels:
    app.kubernetes.io/part-of: core-stack
  annotations:
    # What this component was installed from. check-upgrade compares it with
    # the ref a whole-stack run is about to install.
    core-stack.gitopsmanager.io/ref: "${CORE_STACK_REF:-}"
  # No resources finalizer, on purpose: deleting this Application must not
  # take Traefik (or any core component) down with it. Removing a component
  # is a deliberate step of its own.
spec:
  project: ${PROJECT}
  source:
    repoURL: ${REPO_URL}
    targetRevision: ${REVISION}
    path: ${APP_PATH}
${directory_block}
  destination:
    # Argo CD runs in the cluster it manages.
    server: https://kubernetes.default.svc
    namespace: ${DEST_NS}
${ignore_block}
  # No automated sync and no self-heal, on purpose: infrastructure changes
  # only when a create, install or upgrade run syncs it (below). A commit to
  # the CD repo, or a hand edit on the cluster, waits for the next run; Argo CD
  # reports the drift as OutOfSync but does not act on it.
  syncPolicy:
    syncOptions:
      # CRDs (Traefik's are large) exceed the client-side annotation limit.
      - ServerSideApply=true
${namespace_option}
${respect_option}
EOF

field() { kubectl -n "$ARGO_NS" get application "$APP" -o jsonpath="$1" 2>/dev/null || true; }

# One sync operation, for the commit this run pushed (the branch head when no
# commit is given), as the UI's Sync button would start it. An operation still
# running from someone else is waited out first: Argo CD runs one at a time.
busy_deadline=$(( $(date +%s) + 300 ))
while [ -n "$(field '{.operation}')" ]; do
  [ "$(date +%s)" -ge "$busy_deadline" ] && { echo "::error::Another sync of $APP has been running for 5 minutes"; exit 1; }
  echo "Waiting for the sync already in progress on $APP"
  sleep 10
done

# Operations started before this point are not ours. A few seconds back, for
# clock skew between the runner and the Argo CD controller.
started_after=$(date -u -d "@$(( $(date +%s) - 5 ))" +%Y-%m-%dT%H:%M:%SZ)
# The last operation's state is cleared in the same patch, as Argo CD's own API
# does when it starts a sync (SetAppOperation). The controller stores the new
# state with a merge patch, which cannot remove the old syncResult: left in
# place, a sync that runs in more than one pass (a chart with hooks) takes the
# old results for its own and skips every object that already exists.
operation=$(python3 -c '
import json, sys
revision, respect, create_ns = sys.argv[1], sys.argv[2] == "true", sys.argv[3] == "true"
options = (["ServerSideApply=true"] + (["CreateNamespace=true"] if create_ns else [])
           + (["RespectIgnoreDifferences=true"] if respect else []))
print(json.dumps({
    "operation": {
        "initiatedBy": {"username": "core-stack"},
        "sync": {"revision": revision, "prune": True, "syncOptions": options},
        "retry": {"limit": 3, "backoff": {"duration": "10s", "factor": 2, "maxDuration": "2m"}},
    },
    "status": {"operationState": None},
}))
' "${EXPECTED_SHA:-$REVISION}" "$([ -n "$respect_option" ] && echo true || echo false)" "$create_ns_json")
kubectl -n "$ARGO_NS" patch application "$APP" --type merge -p "$operation" >/dev/null
echo "Sync of $APP started at ${EXPECTED_SHA:-$REVISION}"

report() {
  # Argo CD's own account of why: conditions (ComparisonError and the like),
  # the last operation's message, and every resource that is not Synced/Healthy.
  echo "---- Argo CD says ----"
  echo "sync:      $(field '{.status.sync.status}') at $(field '{.status.sync.revision}')"
  echo "health:    $(field '{.status.health.status}') $(field '{.status.health.message}')"
  echo "operation: $(field '{.status.operationState.phase}') $(field '{.status.operationState.message}')"
  kubectl -n "$ARGO_NS" get application "$APP" \
    -o jsonpath='{range .status.conditions[*]}condition: {.type}: {.message}{"\n"}{end}' 2>/dev/null || true
  kubectl -n "$ARGO_NS" get application "$APP" \
    -o jsonpath='{range .status.resources[?(@.status!="Synced")]}out of sync: {.kind}/{.namespace}/{.name}{"\n"}{end}' 2>/dev/null || true
  # Resources with no health of their own (ConfigMaps and the like) report
  # none, so only the states that mean something are listed.
  for h in Degraded Missing Progressing Unknown; do
    kubectl -n "$ARGO_NS" get application "$APP" \
      -o jsonpath="{range .status.resources[?(@.health.status==\"$h\")]}$h: {.kind}/{.namespace}/{.name} {.health.message}{\"\\n\"}{end}" 2>/dev/null || true
  done
}

deadline=$(( $(date +%s) + TIMEOUT ))
last=""
while :; do
  sync=$(field '{.status.sync.status}')
  rev=$(field '{.status.sync.revision}')
  health=$(field '{.status.health.status}')
  phase=$(field '{.status.operationState.phase}')
  op_started=$(field '{.status.operationState.startedAt}')
  pending=$(field '{.operation}')
  now="sync=$sync health=$health phase=$phase rev=${rev:0:7}"
  [ "$now" != "$last" ] && echo "$(date -u +%H:%M:%S) $now" && last="$now"

  at_rev=true
  [ -n "${EXPECTED_SHA:-}" ] && [ "$rev" != "$EXPECTED_SHA" ] && at_rev=false
  # Our operation has finished: it is no longer pending, and the state
  # recorded is one that started after it was asked for (ISO times compare as
  # strings).
  ours_done=false
  [ -z "$pending" ] && [ -n "$op_started" ] && [[ ! "$op_started" < "$started_after" ]] && [ "$phase" != Running ] && ours_done=true

  if $ours_done && [ "$phase" = Succeeded ] && $at_rev && [ "$sync" = Synced ] && [ "$health" = Healthy ]; then
    echo "$APP is Synced at ${rev:0:7} and Healthy."
    exit 0
  fi
  # Synced is enough when the folder holds objects this run did not touch: the
  # caller checks its own (cd-files.yml waits for each ExternalSecret).
  if [ "${REQUIRE_HEALTHY:-true}" != true ] && $ours_done && [ "$phase" = Succeeded ] && $at_rev && [ "$sync" = Synced ]; then
    echo "$APP is Synced at ${rev:0:7} (health: ${health:-none})."
    [ "$health" = Healthy ] || report
    exit 0
  fi
  # A failed or errored sync will not fix itself: nothing retries it now.
  if $ours_done && { [ "$phase" = Failed ] || [ "$phase" = Error ]; }; then
    echo "::error::$APP sync $phase at ${rev:0:7}"
    report
    exit 1
  fi
  if [ "$(date +%s)" -ge "$deadline" ]; then
    echo "::error::$APP was not Synced and Healthy at ${EXPECTED_SHA:0:7} within ${TIMEOUT}s"
    report
    exit 1
  fi
  sleep 10
done
