#!/usr/bin/env python3
# Copyright (c) 2026 GitOps Manager, S.L.
# SPDX-License-Identifier: Apache-2.0
"""
ECK storage and count check, run by the render once the values are staged
and before Helm runs (eck-stack.yml passes it as pre_render).

A client may grow the master or data volumes by hand -- editing the
Elasticsearch resource's volume claim template, or the PVCs -- and Elasticsearch
volumes can never shrink: ECK refuses a smaller claim template, so the next
sync would fail and every later install with it. So, per node set (master,
data), before rendering:

  storage   live = the larger of the claim template on the Elasticsearch
            resource and the largest bound PVC's capacity.
            live > values: ADOPT. The live size is written into the staged
                           copy of the client's values.<cluster>.yaml (the
                           component's CD repo folder, values/, comments
                           kept) and committed with the render, so the CD
                           repo matches the cluster. It is adopted again on
                           every run, with a warning, until the client puts
                           the size in components/eck-stack/values.<cluster>.yaml
                           in their core-stack repo.
            values > live: a requested expansion. Allowed only if the
                           StorageClass allows volume expansion.
  count     values < live: FAIL. Removing master or data nodes is a decision
                           (shards move, quorum changes), never an accident of
                           a values file. Raise the count in the values, or
                           scale down deliberately.

The normal way to grow storage is the values file: raise
elasticsearch.<master|data>.storage.size in values.<cluster>.yaml and run
eck-stack.yml; Argo CD updates the claim template and ECK expands the volumes.

First install (no Elasticsearch resource yet): nothing to compare, exits 0.

Inputs (environment): VALUES_DIR (the staged values; render-component's
layout.py), CLOUD, ENVIRONMENT, CLUSTER, NAMESPACE. Uses kubectl (kube-context
already set), yq and PyYAML. Writes to GITHUB_OUTPUT: note, when it adopted.
"""
import json
import os
import re
import subprocess
import sys

import yaml

# The node set names templates/elasticsearch.yaml renders, per values key.
NODE_SETS = {"master": "master-nodes", "data": "data-nodes"}

UNITS = {"": 1, "k": 1000, "M": 1000**2, "G": 1000**3, "T": 1000**4, "P": 1000**5,
         "Ki": 1024, "Mi": 1024**2, "Gi": 1024**3, "Ti": 1024**4, "Pi": 1024**5}


def fail(msg):
    print(f"::error::{msg}")
    sys.exit(1)


def to_bytes(quantity):
    m = re.fullmatch(r"\s*([0-9.]+)\s*([kMGTP]i?|)\s*", str(quantity))
    if not m:
        fail(f"Cannot read the storage quantity {quantity!r}")
    return float(m.group(1)) * UNITS[m.group(2)]


def kubectl_json(*args):
    r = subprocess.run(["kubectl", *args, "-o", "json"], capture_output=True, text=True)
    if r.returncode != 0:
        if "NotFound" in r.stderr or "not found" in r.stderr:
            return None
        fail(f"kubectl {' '.join(args)}: {r.stderr.strip()}")
    return json.loads(r.stdout)


def merge(a, b):
    # Helm's values merge: maps merge key by key, anything else replaces.
    if isinstance(a, dict) and isinstance(b, dict):
        out = dict(a)
        for k, v in b.items():
            out[k] = merge(a.get(k), v) if k in a else v
        return out
    return b


def effective_values(values_dir, cloud, environment, cluster):
    # The order the render applies them (layout.py): ours, then the client's.
    names = ["values.yaml", "values-subscription.yaml", f"values-{cloud}.yaml"]
    # A local test cluster: the same extra layer layout.py stages.
    if os.environ.get("GOM_LOCAL_CLUSTER") == "true":
        names.append("values-local.yaml")
    names += [f"values.{environment}.yaml", f"values.{cluster}.yaml"]
    files = [os.path.join(values_dir, n) for n in names]
    values = {}
    for f in files:
        if os.path.isfile(f):
            with open(f, encoding="utf-8") as fh:
                values = merge(values, yaml.safe_load(fh) or {})
    return values


def main():
    values_dir = os.environ["VALUES_DIR"]
    cloud, environment = os.environ["CLOUD"], os.environ["ENVIRONMENT"]
    cluster, namespace = os.environ["CLUSTER"], os.environ["NAMESPACE"]
    out = os.environ.get("GITHUB_OUTPUT")

    values = effective_values(values_dir, cloud, environment, cluster)
    es_name = values["names"]["elasticsearch"]

    es = kubectl_json("-n", namespace, "get", "elasticsearch.elasticsearch.k8s.elastic.co", es_name)
    if es is None:
        print(f"No Elasticsearch {namespace}/{es_name} yet: first install, nothing to compare.")
        return

    live_sets = {ns.get("name"): ns for ns in es.get("spec", {}).get("nodeSets", [])}
    adopted, notes = {}, []

    for key, set_name in NODE_SETS.items():
        want = values["elasticsearch"][key]
        live = live_sets.get(set_name)
        if live is None:
            continue

        # Count: never lower than what runs.
        live_count = int(live.get("count", 0))
        if int(want["count"]) < live_count:
            fail(f"elasticsearch.{key}.count is {want['count']} but {live_count} {set_name} run on the cluster. "
                 f"Lowering it removes nodes; set it to {live_count} in components/eck-stack/values.{cluster}.yaml, "
                 f"or scale down deliberately first.")

        # Storage: the larger of the claim template and the bound PVCs.
        sizes = []
        for t in live.get("volumeClaimTemplates", []):
            s = t.get("spec", {}).get("resources", {}).get("requests", {}).get("storage")
            if s:
                sizes.append(s)
        pvcs = kubectl_json("-n", namespace, "get", "pvc", "-l",
                            f"elasticsearch.k8s.elastic.co/cluster-name={es_name},"
                            f"elasticsearch.k8s.elastic.co/statefulset-name={es_name}-es-{set_name}") or {}
        for p in pvcs.get("items", []):
            s = p.get("status", {}).get("capacity", {}).get("storage")
            if s:
                sizes.append(s)
        if not sizes:
            continue
        live_size = max(sizes, key=to_bytes)

        want_size = str(want["storage"]["size"])
        if to_bytes(live_size) > to_bytes(want_size):
            adopted[key] = live_size
            notes.append(f"{key} {live_size} (was {want_size})")
        elif to_bytes(want_size) > to_bytes(live_size):
            sc_name = want["storage"].get("storageClassName", "")
            sc = kubectl_json("get", "storageclass", sc_name) if sc_name else None
            if not sc or not sc.get("allowVolumeExpansion"):
                fail(f"elasticsearch.{key}.storage.size asks for {want_size} (live {live_size}), but StorageClass "
                     f"{sc_name or '(none)'} does not allow volume expansion.")
            print(f"{key}: expanding {live_size} -> {want_size} (StorageClass {sc_name} allows it)")

    if not adopted:
        print("Storage and counts match the cluster or grow it; nothing adopted.")
        return

    # Into the client's cluster file, in place, keeping its comments.
    path = os.path.join(values_dir, f"values.{cluster}.yaml")
    if not os.path.exists(path):
        open(path, "w").close()
    for key, size in adopted.items():
        r = subprocess.run(["yq", "-i", f'.elasticsearch.{key}.storage.size = "{size}"', path],
                           capture_output=True, text=True)
        if r.returncode != 0:
            fail(f"yq could not update {path}: {r.stderr.strip()}")

    note = "adopt live ECK storage: " + ", ".join(notes)
    print(f"::warning::{note} -- recorded in the CD repo's copy ({path}). Put it in "
          f"components/eck-stack/values.{cluster}.yaml in your core-stack repo to stop this warning.")
    if out:
        with open(out, "a") as fh:
            fh.write(f"note={note}\n")


if __name__ == "__main__":
    main()
