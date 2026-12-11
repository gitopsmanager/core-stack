#!/usr/bin/env python3
# Copyright (c) 2026 GitOps Manager, S.L.
# SPDX-License-Identifier: Apache-2.0
"""
The agent's UpdateEnvMapGithubARC for one cluster (client-daemon task.py,
create_envmap_overlay): for each namespace whose name starts with arc-,
except arc-system, apply

    ConfigMap env-map  data.ENV_MAP = json.dumps(env_map, indent=2)

server-side. A namespace that fails is reported and the others still run; the
step fails at the end if any did. Standard library only; uses kubectl.
"""
import json
import os
import subprocess
import sys


def main():
    try:
        env_map = json.loads(os.environ["ENV_MAP_JSON"])
    except (KeyError, ValueError) as e:
        print(f"::error::env_map is not JSON: {e}")
        sys.exit(1)

    r = subprocess.run(["kubectl", "get", "namespaces", "-o", "jsonpath={.items[*].metadata.name}"],
                       capture_output=True, text=True)
    if r.returncode != 0:
        print(f"::error::Could not list namespaces: {r.stderr.strip()}")
        sys.exit(1)
    targets = [n for n in r.stdout.split() if n.startswith("arc-") and n != "arc-system"]
    if not targets:
        print("No arc-* namespaces on this cluster; nothing to update.")
        return

    data = json.dumps(env_map, indent=2)
    failed = []
    for ns in targets:
        manifest = json.dumps({
            "apiVersion": "v1",
            "kind": "ConfigMap",
            "metadata": {"name": "env-map", "namespace": ns},
            "data": {"ENV_MAP": data + "\n"},
        })
        r = subprocess.run(["kubectl", "apply", "--server-side", "--force-conflicts",
                            "--field-manager=core-stack", "-f", "-"],
                           input=manifest, capture_output=True, text=True)
        if r.returncode == 0:
            print(f"{ns}: {r.stdout.strip()}")
        else:
            print(f"::error::{ns}: {r.stderr.strip()}")
            failed.append(ns)

    if failed:
        sys.exit(1)


if __name__ == "__main__":
    main()
