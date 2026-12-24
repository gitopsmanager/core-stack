#!/bin/bash
# Copyright (c) 2026 GitOps Manager, S.L.
# SPDX-License-Identifier: Apache-2.0
#
# The register container: a runner's just-in-time configuration, written to a
# volume it shares with the runner container. The only container that sees the
# GitHub App's private key: it is injected here alone, and the runner
# container (which runs the job) never has it. Two modes:
#   once (ECS task, Container Apps job): write one configuration and exit;
#        the runner container starts after it.
#   REGISTER_LOOP=1 (Container App replica): a sidecar that writes a fresh
#        configuration whenever the runner has taken the last one -- Container
#        Apps restarts only the runner container after its job, so an init
#        container would not run again.
#
#   APP_SECRET_JSON  the organisation's App secret: a Secret manifest as JSON,
#                    data.github_app_id / github_app_installation_id /
#                    github_app_private_key / github_org_url, base64 (the same
#                    store entry the ARC runner sets read)
#   RUNNER_LABELS    comma-separated, e.g. gom-aws-adhoc
#   RUNNER_GROUP_ID  the runner group's id (1 is Default)
#   RUNNER_PREFIX    the runner's name, before a random suffix
#   JIT_FILE         where the configuration goes
#
# Uses only what the runner image has: python3 (JSON, base64), openssl (the
# App's JWT, RS256) and curl.
set -euo pipefail
api=https://api.github.com
work=$(mktemp -d /dev/shm/register.XXXXXX 2>/dev/null || mktemp -d)
trap 'rm -rf "$work"' EXIT

register() {

python3 - "$work" <<'PY'
import base64, json, os, sys
work = sys.argv[1]
d = json.loads(os.environ["APP_SECRET_JSON"]).get("data", {})
get = lambda k: base64.b64decode(d[k]).decode().strip()
org = get("github_org_url").rstrip("/").rsplit("/", 1)[-1]
open(os.path.join(work, "key.pem"), "w").write(get("github_app_private_key") + "\n")
open(os.path.join(work, "vars"), "w").write(
    f"app_id={get('github_app_id')}\ninstallation_id={get('github_app_installation_id')}\norg={org}\n")
PY
. "$work/vars"

b64url() { openssl base64 -A | tr '+/' '-_' | tr -d '='; }
now=$(date +%s)
header=$(printf '{"alg":"RS256","typ":"JWT"}' | b64url)
payload=$(printf '{"iat":%d,"exp":%d,"iss":"%s"}' "$((now - 60))" "$((now + 540))" "$app_id" | b64url)
signature=$(printf '%s.%s' "$header" "$payload" | openssl dgst -sha256 -sign "$work/key.pem" -binary | b64url)
jwt="$header.$payload.$signature"

gh() { curl -fsS --retry 3 -H "Accept: application/vnd.github+json" -H "X-GitHub-Api-Version: 2022-11-28" "$@"; }
token=$(gh -X POST -H "Authorization: Bearer $jwt" "$api/app/installations/$installation_id/access_tokens" |
  python3 -c 'import json,sys; print(json.load(sys.stdin)["token"])')

name="${RUNNER_PREFIX}-$(python3 -c 'import uuid; print(uuid.uuid4().hex[:10])')"
body=$(python3 - "$name" <<'PY'
import json, os, sys
labels = [l.strip() for l in os.environ["RUNNER_LABELS"].split(",") if l.strip()]
print(json.dumps({"name": sys.argv[1], "runner_group_id": int(os.environ["RUNNER_GROUP_ID"]),
                  "labels": labels, "work_folder": "_work"}))
PY
)
gh -X POST -H "Authorization: Bearer $token" "$api/orgs/$org/actions/runners/generate-jitconfig" -d "$body" |
  python3 -c 'import json,sys; print(json.load(sys.stdin)["encoded_jit_config"])' > "$JIT_FILE.tmp"
chmod 644 "$JIT_FILE.tmp"
mv "$JIT_FILE.tmp" "$JIT_FILE"
echo "Registered runner $name in $org with labels $RUNNER_LABELS."
}

if [ "${REGISTER_LOOP:-}" = 1 ]; then
  while true; do
    if [ ! -e "$JIT_FILE" ]; then
      register || { echo "Registration failed; retrying in 30 seconds." >&2; sleep 30; continue; }
    fi
    sleep 2
  done
else
  register
fi
