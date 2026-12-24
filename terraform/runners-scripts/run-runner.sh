#!/bin/bash
# Copyright (c) 2026 GitOps Manager, S.L.
# SPDX-License-Identifier: Apache-2.0
#
# The runner container: run ONE job with the configuration the register
# container wrote, then exit. On ECS that stops the task and the service starts
# a fresh one; on a Container App, the container is restarted and takes the
# sidecar's next configuration. While the job runs, the task is protected from scale-in and from
# deployments (ECS task scale-in protection, set from the runner's job-started
# hook), so lowering the count or an upgrade only ever stops idle runners.
#
#   JIT_FILE           the configuration from the register container, or
#   JIT_CONFIG         the configuration itself (Cloud Run job executions)
#   IDLE_EXIT_SECONDS  optional: exit if no job has started by then (a long-job
#                      task the scaler started for a job another runner took;
#                      without it, it would wait, and bill, for ever)
#
# GOM_* (SaaS only): when the M2M settings are injected, workflows on this
# runner can report to the GitOps Manager API; without them they don't try.
set -euo pipefail

hooks=/tmp/gom-hooks
mkdir -p "$hooks"
cat > "$hooks/job-started.sh" <<'EOF'
#!/bin/bash
touch /tmp/gom-hooks/started
# Protected for at most two hours: longer than any ad-hoc command.
[ -n "${ECS_AGENT_URI:-}" ] || exit 0
curl -fsS -X PUT "$ECS_AGENT_URI/task-protection/v1/state" \
  -H "Content-Type: application/json" \
  -d '{"ProtectionEnabled":true,"ExpiresInMinutes":120}' >/dev/null \
  || echo "::warning::Could not set ECS task scale-in protection"
EOF
chmod +x "$hooks/job-started.sh"
export ACTIONS_RUNNER_HOOK_JOB_STARTED="$hooks/job-started.sh"

# The configuration: given outright (JIT_CONFIG, a Cloud Run job execution
# started by the scaler, which made it), or from the register container's file.
# From the file: wait for it (a sidecar may still be writing it), take it, and
# remove it so the sidecar writes the next runner's. On ECS the volume is
# read-only here and the file is already there; the removal just fails.
if [ -n "${JIT_CONFIG:-}" ]; then
  config="$JIT_CONFIG"
  unset JIT_CONFIG
else
  for _ in $(seq 1 90); do [ -s "$JIT_FILE" ] && break; sleep 2; done
  [ -s "$JIT_FILE" ] || { echo "No runner configuration at $JIT_FILE after 3 minutes (is the register container failing?)" >&2; exit 1; }
  config=$(cat "$JIT_FILE")
  rm -f "$JIT_FILE" 2>/dev/null || true
fi
cd /home/runner
if [ -z "${IDLE_EXIT_SECONDS:-}" ]; then
  exec ./run.sh --jitconfig "$config"
fi
./run.sh --jitconfig "$config" &
pid=$!
(
  sleep "$IDLE_EXIT_SECONDS"
  if [ ! -e "$hooks/started" ]; then
    echo "No job started in ${IDLE_EXIT_SECONDS}s: another runner took it. Exiting."
    kill -TERM "$pid" 2>/dev/null || true
  fi
) &
status=0
wait "$pid" || status=$?
[ -e "$hooks/started" ] || exit 0
exit "$status"
