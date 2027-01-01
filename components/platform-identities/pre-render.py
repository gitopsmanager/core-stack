#!/usr/bin/env python3
# Copyright (c) 2026 GitOps Manager, S.L.
# SPDX-License-Identifier: Apache-2.0
"""
Platform identities: what the templates need from the cloud, read by the
render once the values are staged and before Helm runs (platform-identities.yml
passes it as pre_render), and written into the staged values.<cluster>.yaml as
`resolved:` -- so the CD repo's values/ shows exactly what was rendered.

  AWS    accountId       the cluster's account (eks describe-cluster)
         secretsRoleArn  External Secrets' hop, from global.gom.aws.secretsRoleArn
                         (the core stack's secrets_role_arn: EKSManagerAgentRole
                         in the shared services account). Empty when there is
                         no hop: the secrets are in the cluster's own account
  Azure  location, issuer  the cluster's region and OIDC issuer (az aks show)
         keyVaultId      the vault named by global.gom.azure.keyVaultName
         dnsZoneIds      the cluster's zone (global.gom.azure.dnsZone* and
                         dnsZoneType: private unless "public", as V67)

Inputs (environment): VALUES_DIR, CLOUD, CLUSTER, SET_VALUES. Uses the aws or
az CLI, signed in by install-component. Writes to GITHUB_OUTPUT: note.
"""
import json
import os
import subprocess
import sys

import yaml


def fail(msg):
    print(f"::error::platform-identities pre-render: {msg}")
    sys.exit(1)


def run_json(cmd):
    r = subprocess.run(cmd, capture_output=True, text=True)
    if r.returncode != 0:
        fail(f"{' '.join(cmd[:4])}: {r.stderr.strip()}")
    return json.loads(r.stdout or "null")


def set_values():
    """global.gom.* from the workflow's set_values (k=v lines)."""
    out = {}
    for line in os.environ.get("SET_VALUES", "").splitlines():
        k, sep, v = line.strip().partition("=")
        if sep:
            out[k] = v
    return out


def zone_ids(sv):
    """The external-dns zone's resource ID, from the core stack's dns_zone
    inputs (the zone's own subscription and resource group)."""
    zone = sv.get("global.gom.azure.dnsZone", "").strip()
    sub = sv.get("global.gom.azure.dnsZoneSubscriptionId", "") or sv.get("global.gom.azure.subscriptionId", "")
    rg = sv.get("global.gom.azure.dnsZoneResourceGroup", "").strip()
    if not zone or not rg:
        fail("global.gom.azure.dnsZone and dnsZoneResourceGroup are required for external-dns's identity")
    kind = "dnszones" if sv.get("global.gom.azure.dnsZoneType", "private").lower() == "public" else "privateDnsZones"
    return [f"/subscriptions/{sub}/resourceGroups/{rg}/providers/Microsoft.Network/{kind}/{zone}"]


def resolve(cloud, cluster, sv):
    if cloud == "aws":
        region = sv.get("global.gom.aws.region") or os.environ.get("AWS_REGION", "")
        c = run_json(["aws", "eks", "describe-cluster", "--name", cluster, "--region", region, "--output", "json"])["cluster"]
        return {"accountId": c["arn"].split(":")[4], "secretsRoleArn": sv.get("global.gom.aws.secretsRoleArn", "")}
    if cloud == "azure":
        sub = sv.get("global.gom.azure.subscriptionId", "")
        rg = sv.get("global.gom.azure.resourceGroup", "")
        if not sub or not rg:
            fail("global.gom.azure.subscriptionId and global.gom.azure.resourceGroup are required")
        aks = run_json(["az", "aks", "show", "--name", cluster, "--resource-group", rg, "--subscription", sub,
                        "--output", "json"])
        issuer = ((aks.get("oidcIssuerProfile") or {}).get("issuerUrl") or "")
        vault = sv.get("global.gom.azure.keyVaultName", "").strip()
        if not vault:
            fail("global.gom.azure.keyVaultName is required for External Secrets' identity")
        kv = run_json(["az", "keyvault", "show", "--name", vault, "--output", "json"])
        return {"location": aks["location"], "issuer": issuer, "keyVaultId": kv["id"], "dnsZoneIds": zone_ids(sv)}
    fail(f"platform-identities is for aws or azure, not {cloud!r}")


def main():
    vdir, cloud, cluster = os.environ["VALUES_DIR"], os.environ["CLOUD"], os.environ["CLUSTER"]
    path = os.path.join(vdir, f"values.{cluster}.yaml")
    doc = {}
    if os.path.isfile(path):
        with open(path, encoding="utf-8") as f:
            doc = yaml.safe_load(f) or {}
    doc["resolved"] = resolve(cloud, cluster, set_values())
    with open(path, "w", encoding="utf-8") as f:
        yaml.safe_dump(doc, f, sort_keys=False)
    note = ", ".join(f"{k}={v}" for k, v in doc["resolved"].items() if k != "dnsZoneIds")
    if os.environ.get("GITHUB_OUTPUT"):
        with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as out:
            out.write(f"note=platform identities for {cluster}: {note}\n")
    print(f"Resolved for {cluster}: {note}")


if __name__ == "__main__":
    main()
