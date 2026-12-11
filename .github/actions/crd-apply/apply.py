#!/usr/bin/env python3
# Copyright (c) 2026 GitOps Manager, S.L.
# SPDX-License-Identifier: Apache-2.0
"""Apply a component's CRDs, each decided from the cluster:

  not on the cluster   created (first install, or new in this version)
  on the cluster       applied over, unless it would drop a version the
                       cluster still has objects stored in (status.storedVersions):
                       the API server refuses that anyway, this says why first

Then waits for every CRD to be Established. Called by action.yml; inputs are
environment variables (CRDS_FILE, FIELD_MANAGER, TIMEOUT). Uses kubectl
(kube-context already set) and PyYAML.
"""
import json
import os
import subprocess
import sys

import yaml


def fail(msg):
    print(f"::error::{msg}")
    sys.exit(1)


def kubectl(*args, stdin=None):
    return subprocess.run(["kubectl", *args], input=stdin, capture_output=True, text=True)


def live_crd(name):
    r = kubectl("get", "crd", name, "-o", "json")
    if r.returncode != 0:
        if "NotFound" in r.stderr or "not found" in r.stderr:
            return None
        fail(f"kubectl get crd {name}: {r.stderr.strip()}")
    return json.loads(r.stdout)


def check(new, live):
    """Problems with applying new over live, as messages."""
    name = new["metadata"]["name"]
    versions = {v.get("name") for v in new.get("spec", {}).get("versions", [])}
    stored = live.get("status", {}).get("storedVersions", [])
    problems = [f"{name}: version {v} is dropped, but objects are stored in it (status.storedVersions "
                f"{stored}). Migrate them to a version this release keeps first (docs/upgrading.md)."
                for v in stored if v not in versions]
    if new.get("spec", {}).get("scope") != live.get("spec", {}).get("scope"):
        problems.append(f"{name}: scope changes from {live['spec'].get('scope')} to {new['spec'].get('scope')}, "
                        "which Kubernetes does not allow.")
    return problems


def main():
    path, manager, timeout = os.environ["CRDS_FILE"], os.environ["FIELD_MANAGER"], os.environ["TIMEOUT"]
    with open(path, encoding="utf-8") as f:
        crds = [d for d in yaml.safe_load_all(f) if d]
    if not crds:
        print("No CRDs.")
        return

    created, updated, problems = [], [], []
    for c in crds:
        name = c["metadata"]["name"]
        live = live_crd(name)
        if live is None:
            created.append(name)
        else:
            updated.append(name)
            problems += check(c, live)
    if problems:
        for p in problems:
            print(f"::error::{p}")
        fail("Nothing was applied.")

    with open(path, encoding="utf-8") as f:
        r = kubectl("apply", "--server-side", f"--field-manager={manager}", "--force-conflicts", "-f", "-",
                    stdin=f.read())
    print(r.stdout.strip())
    if r.returncode != 0:
        fail(f"Applying the CRDs failed: {r.stderr.strip()}")

    names = [f"crd/{c['metadata']['name']}" for c in crds]
    r = kubectl("wait", "--for=condition=Established", f"--timeout={timeout}s", *names)
    if r.returncode != 0:
        fail(f"CRDs not Established within {timeout}s: {r.stderr.strip()}")

    print(f"created: {len(created)}, applied over: {len(updated)}")
    out = os.environ.get("GITHUB_OUTPUT")
    if out:
        with open(out, "a", encoding="utf-8") as fh:
            fh.write("created<<EOF\n" + "".join(n + "\n" for n in created) + "EOF\n")
            fh.write("updated<<EOF\n" + "".join(n + "\n" for n in updated) + "EOF\n")


if __name__ == "__main__":
    main()
