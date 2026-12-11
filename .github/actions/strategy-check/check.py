#!/usr/bin/env python3
# Copyright (c) 2026 GitOps Manager, S.L.
# SPDX-License-Identifier: Apache-2.0
"""Make way for a rollout strategy the sync is about to change.

A Deployment going to Recreate, or a StatefulSet going to OnDelete, may not
keep its rollingUpdate settings: the API server refuses the object. On a
workload whose chart never named a strategy, those settings are defaults the
API server filled in, which no field manager owns, and Argo CD's server-side
apply only removes fields it owns. The sync then fails on every retry with

    spec.strategy.rollingUpdate: Forbidden: may not be specified when
    strategy `type` is 'Recreate'

So, before the sync, for each such workload in the overlay Argo CD will apply:

  not on the cluster          nothing to do (a first install is not affected)
  on the cluster, with        its strategy is set to the type the render asks
  rollingUpdate settings      for, and nothing else

The strategy is not part of the pod template: setting it restarts nothing. The
sync then applies the rest. A DaemonSet needs none of this (OnDelete may keep
its rollingUpdate settings), and neither does the change back to RollingUpdate.

Called by action.yml; inputs are environment variables (OVERLAY, NAMESPACE,
FIELD_MANAGER). Uses kubectl (kube-context already set) and PyYAML.
"""
import json
import os
import shutil
import subprocess
import sys

import yaml

# kind -> (the field under spec, the type that may not carry rollingUpdate)
KINDS = {"Deployment": ("strategy", "Recreate"), "StatefulSet": ("updateStrategy", "OnDelete")}


def fail(msg):
    print(f"::error::{msg}")
    sys.exit(1)


def kubectl(*args):
    return subprocess.run(["kubectl", *args], capture_output=True, text=True)


def build(overlay):
    """The objects Argo CD will apply: the overlay, patches and all."""
    cmd = ["kustomize", "build", overlay] if shutil.which("kustomize") else ["kubectl", "kustomize", overlay]
    r = subprocess.run(cmd, capture_output=True, text=True)
    if r.returncode != 0:
        fail(f"The overlay {overlay} does not build: {r.stderr.strip()}")
    return [d for d in yaml.safe_load_all(r.stdout) if isinstance(d, dict)]


def wanted(doc):
    """(field, type) when this object asks for a strategy that may not carry
    rollingUpdate settings, else None."""
    if not str(doc.get("apiVersion", "")).startswith("apps/") or doc.get("kind") not in KINDS:
        return None
    field, kind_type = KINDS[doc["kind"]]
    strategy = (doc.get("spec") or {}).get(field) or {}
    if strategy.get("type") != kind_type or strategy.get("rollingUpdate") is not None:
        return None
    return field, kind_type


def in_the_way(live, field):
    """Whether the live object carries rollingUpdate settings."""
    return ((live.get("spec") or {}).get(field) or {}).get("rollingUpdate") is not None


def live_object(kind, name, namespace):
    r = kubectl("-n", namespace, "get", f"{kind.lower()}.apps", name, "-o", "json")
    if r.returncode != 0:
        if "NotFound" in r.stderr or "not found" in r.stderr:
            return None
        fail(f"kubectl get {kind} {namespace}/{name}: {r.stderr.strip()}")
    return json.loads(r.stdout)


def main():
    overlay = os.environ["OVERLAY"]
    default_ns = os.environ["NAMESPACE"]
    manager = os.environ.get("FIELD_MANAGER") or "core-stack"
    changed = []
    for doc in build(overlay):
        want = wanted(doc)
        if not want:
            continue
        field, kind_type = want
        kind, md = doc["kind"], doc.get("metadata") or {}
        name, ns = md.get("name"), md.get("namespace") or default_ns
        live = live_object(kind, name, ns)
        if live is None or not in_the_way(live, field):
            continue
        was = live["spec"][field].get("type", "RollingUpdate")
        patch = [{"op": "replace", "path": f"/spec/{field}", "value": {"type": kind_type}}]
        r = kubectl("-n", ns, "patch", f"{kind.lower()}.apps", name, f"--field-manager={manager}",
                    "--type=json", "-p", json.dumps(patch))
        if r.returncode != 0:
            fail(f"{kind} {ns}/{name}: could not set its {field} to {kind_type} ahead of the sync: "
                 f"{r.stderr.strip()}")
        changed.append(f"{kind} `{ns}/{name}`: {field} {was} -> {kind_type}")
        print(f"{kind} {ns}/{name}: {field} set to {kind_type} (was {was}) ahead of the sync")
    if not changed:
        print("No rollout strategy needs changing ahead of the sync.")
        return
    out = os.environ.get("GITHUB_STEP_SUMMARY")
    if out:
        with open(out, "a", encoding="utf-8") as f:
            f.write("### Rollout strategy changed ahead of the sync\n\n"
                    "The new render asks for it, and a server-side apply cannot make this change on its own. "
                    "Nothing was restarted by it.\n\n" + "\n".join(f"- {c}" for c in changed) + "\n")


if __name__ == "__main__":
    main()
