# Copyright (c) 2026 GitOps Manager, S.L.
# SPDX-License-Identifier: Apache-2.0
"""
The client ID of a platform component's managed identity on AKS, for a
cluster created with platform_identities on: Azure Service Operator made the
identity (components/platform-identities), so its client ID is not in the
stack file. Read from Azure at render time and written into the staged
values.<cluster>.yaml as global.gom.azure.<key>, where the component's
service account annotation reads it.

Used by components/external-secrets/pre-render.py (esoClientId,
<cluster>-external-secrets) and components/external-dns/pre-render.py
(externalDnsClientId, <cluster>-external-dns). Does nothing when:
  - the cloud is not azure
  - the workflow set the key (a client ID in the stack file wins)
  - platform_identities is off (global.gom.platformIdentities): the
    component's own check then asks for the client ID, as before

Inputs (environment): VALUES_DIR, CLOUD, CLUSTER, SET_VALUES. Uses the az CLI,
signed in by install-component.
"""
import json
import os
import subprocess
import sys

import yaml


def set_values():
    out = {}
    for line in os.environ.get("SET_VALUES", "").splitlines():
        k, sep, v = line.strip().partition("=")
        if sep:
            out[k] = v
    return out


def fill(key, component):
    cloud, cluster = os.environ.get("CLOUD", ""), os.environ.get("CLUSTER", "")
    sv = set_values()
    if cloud != "azure" or sv.get(f"global.gom.azure.{key}") or sv.get("global.gom.platformIdentities") != "true":
        return
    sub, rg = sv.get("global.gom.azure.clusterSubscriptionId", ""), sv.get("global.gom.azure.clusterResourceGroup", "")
    if not sub or not rg:
        print(f"::error::{component}: the cluster's subscription and resource group are needed to find its identity")
        sys.exit(1)
    name = f"{cluster}-{component}"
    r = subprocess.run(["az", "identity", "show", "--name", name, "--resource-group", rg, "--subscription", sub,
                        "--query", "clientId", "--output", "tsv"], capture_output=True, text=True)
    client_id = r.stdout.strip()
    if r.returncode != 0 or not client_id:
        print(f"::error::{component}: no managed identity {name} in {rg} ({r.stderr.strip()}). "
              "platform-identities makes it: has it run?")
        sys.exit(1)
    path = os.path.join(os.environ["VALUES_DIR"], f"values.{cluster}.yaml")
    doc = {}
    if os.path.isfile(path):
        with open(path, encoding="utf-8") as f:
            doc = yaml.safe_load(f) or {}
    doc.setdefault("global", {}).setdefault("gom", {}).setdefault("azure", {})[key] = client_id
    with open(path, "w", encoding="utf-8") as f:
        yaml.safe_dump(doc, f, sort_keys=False)
    print(f"{component}: client ID {client_id} from {name} (platform identity).")
    if os.environ.get("GITHUB_OUTPUT"):
        with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as out:
            out.write(f"note={component} identity {name}: {json.dumps(client_id)}\n")
