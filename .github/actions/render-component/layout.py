#!/usr/bin/env python3
# Copyright (c) 2026 GitOps Manager, S.L.
# SPDX-License-Identifier: Apache-2.0
"""The CD repo folder for one component on one cluster, around the Helm render.

    layout.py stage   --chart-dir D --out-dir O --cloud C --environment E --cluster K
                      --component N --release R
    layout.py order   --out-dir O --cloud C --environment E --cluster K --component N --release R
    layout.py finish  --rendered F --chart-dir D --out-dir O --cloud C --environment E
                      --cluster K --component N --release R --namespace S
                      [--core-stack-repo ... --core-stack-ref ... --cd-repo-url ...
                       --app-path ...]

The folder (infra/<cluster>/<namespace>/<release>/ in the CD repo), replaced
on every run:

    values/              copies of the values files the render used
    patches/             copies of the patch files applied
    base/rendered.yaml   the render, without CRDs
    base/crds.yaml       the render's CRDs, applied by the workflow, never by
                         Argo CD (absent when the chart has none)
    base/kustomization.yaml
    overlays/<env>/kustomization.yaml   base + the patches; Argo CD's path
    create.json          what this is and what made it

Ownership is the file name, in components/<component>/ of the core-stack repo:
no suffix is GitOps Manager's (overwritten by every sync), a dotted suffix is
the client's (never shipped, never touched):

    values.yaml, values-subscription.yaml, values-<cloud>.yaml      ours
    values-local.yaml       ours, only on a local test cluster (the runner
                            has GOM_LOCAL_CLUSTER=true; examples/k3s)
    values.<environment>.yaml, values.<cluster>.yaml                theirs
    values.<release>.yaml   theirs, only for a component installed more than
                            once per cluster (arc-runner-sets-<org>)
    patches/patch.yaml, patches/patch-<cloud>.yaml                  ours
    patches/patch.<environment>.yaml, patch.<cluster>.yaml,
    patch.<release>.yaml (as above)                                 theirs

Ours are read from --chart-dir (the core-stack checkout at the version being
installed), theirs from --client-dir when given (the same component folder in
the client's main branch: a release tag never contains their files), else
from --chart-dir too.

Later wins, in that order. A patch file holds strategic-merge patches (one or
more YAML documents, each an object with apiVersion, kind and metadata.name),
or a list of Kustomize patch entries ({patch: ..., target: {...}}), for JSON
patches or patches matched by label. Patches change the render; they cannot
change CRDs, which are not in it.
"""
import argparse
import json
import os
import re
import shutil
import sys

import yaml

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from filter import split_documents  # noqa: E402

NAME = re.compile(r"[A-Za-z0-9][A-Za-z0-9_.-]*")
PATCH_KEYS = {"patch", "target", "options"}


def fail(msg):
    print(f"::error::{msg}")
    sys.exit(1)


def check_names(a):
    for what in ("cloud", "environment", "cluster", "component", "release"):
        v = getattr(a, what)
        if not NAME.fullmatch(v or ""):
            fail(f"{what} '{v}' is not a usable file name part")


def source(a, name, sub=""):
    """Where a file comes from: the client's checkout for theirs (a dotted
    suffix), ours otherwise."""
    theirs = name.count(".") > 1
    base = a.client_dir if theirs and a.client_dir else a.chart_dir
    return os.path.join(base, sub, name) if sub else os.path.join(base, name)


def layers(a, prefix):
    """The file names, in order, for values (prefix 'values') or patches ('patch')."""
    if prefix == "values":
        ours = ["values.yaml", "values-subscription.yaml", f"values-{a.cloud}.yaml"]
        # A local test cluster (GOM_LOCAL_CLUSTER=true on the runner;
        # examples/k3s): what cannot run without a cloud is scaled to zero or
        # pointed at the cluster itself. Never read on a cloud runner.
        if os.environ.get("GOM_LOCAL_CLUSTER") == "true":
            ours.append("values-local.yaml")
    else:
        ours = ["patch.yaml", f"patch-{a.cloud}.yaml"]
    theirs = [a.environment, a.cluster] + ([a.release] if a.release != a.component else [])
    names = ours + [f"{prefix}.{t}.yaml" for t in theirs]
    seen, out = set(), []
    for n in names:
        if n not in seen:
            seen.add(n)
            out.append(n)
    return out


def stage(a):
    """Copy the values files that apply into <out>/values/, in place of nothing:
    the render reads the copies, so the CD repo holds exactly what was used."""
    dst = os.path.join(a.out_dir, "values")
    os.makedirs(dst, exist_ok=True)
    if not os.path.isfile(os.path.join(a.chart_dir, "values.yaml")):
        fail(f"{a.chart_dir} has no values.yaml")
    for n in layers(a, "values"):
        src = source(a, n)
        if os.path.isfile(src):
            with open(src, encoding="utf-8") as f:
                try:
                    v = yaml.safe_load(f)
                except yaml.YAMLError as e:
                    fail(f"{src} is not valid YAML: {e}")
            if v is not None and not isinstance(v, dict):
                fail(f"{src} must be a YAML map of values")
            shutil.copyfile(src, os.path.join(dst, n))
    order(a)


def order(a):
    """The staged values files, in the order the render applies them."""
    d = os.path.join(a.out_dir, "values")
    for n in layers(a, "values"):
        p = os.path.join(d, n)
        if os.path.isfile(p):
            print(p)


def patch_entries(path):
    with open(path, encoding="utf-8") as f:
        text = f.read()
    try:
        docs = [d for d in yaml.safe_load_all(text) if d is not None]
    except yaml.YAMLError as e:
        fail(f"{path} is not valid YAML: {e}")
    entries = []
    for d in docs:
        if isinstance(d, list):
            for e in d:
                if not isinstance(e, dict) or not isinstance(e.get("patch"), str) or set(e) - PATCH_KEYS:
                    fail(f"{path}: each patch entry is a map with patch (a string) and optionally target "
                         f"and options; got {e!r}. A file path is not allowed: put the patch inline.")
                if "target" in e and not isinstance(e["target"], dict):
                    fail(f"{path}: target must be a map, got {e['target']!r}")
                entries.append(e)
        elif isinstance(d, dict):
            md = d.get("metadata") or {}
            if not d.get("apiVersion") or not d.get("kind") or not md.get("name"):
                fail(f"{path}: a strategic-merge patch needs apiVersion, kind and metadata.name")
            entries.append({"patch": yaml.safe_dump(d, sort_keys=False)})
        else:
            fail(f"{path}: expected patch objects or a list of patch entries, got {type(d).__name__}")
    return entries


def chart_info(chart_dir):
    with open(os.path.join(chart_dir, "Chart.yaml"), encoding="utf-8") as f:
        c = yaml.safe_load(f) or {}
    return c.get("name", ""), str(c.get("version", "")), [
        {"name": d.get("name"), "version": str(d.get("version", ""))} for d in (c.get("dependencies") or [])]


def write(path, text):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8", newline="\n") as f:
        f.write(text)


def join(parts):
    return "".join("---" + (p if p.startswith("\n") else "\n" + p) for p in parts)


def finish(a):
    with open(a.rendered, encoding="utf-8") as f:
        text = f.read()
    try:
        docs = split_documents(text)
    except (yaml.YAMLError, ValueError) as e:
        fail(f"could not parse the render: {e}")

    crds, rest, crd_names = [], [], []
    for part, obj in docs:
        if isinstance(obj, dict) and obj.get("kind") == "CustomResourceDefinition" \
                and str(obj.get("apiVersion", "")).startswith("apiextensions.k8s.io/"):
            crds.append(part)
            crd_names.append((obj.get("metadata") or {}).get("name", ""))
        else:
            rest.append(part)

    base = os.path.join(a.out_dir, "base")
    write(os.path.join(base, "rendered.yaml"), join(rest))
    if crds:
        write(os.path.join(base, "crds.yaml"), join(crds))
    write(os.path.join(base, "kustomization.yaml"),
          "apiVersion: kustomize.config.k8s.io/v1beta1\nkind: Kustomization\n"
          + ("resources:\n  - rendered.yaml\n" if rest else "resources: []\n"))

    # Patches: copied for the record, and put inline in the overlay (Kustomize
    # will not read a file outside the overlay's own folder).
    entries, patch_files = [], []
    for n in layers(a, "patch"):
        src = source(a, n, "patches")
        if os.path.isfile(src):
            found = patch_entries(src)
            os.makedirs(os.path.join(a.out_dir, "patches"), exist_ok=True)
            shutil.copyfile(src, os.path.join(a.out_dir, "patches", n))
            patch_files.append(n)
            entries += found
            print(f"patches: {n} ({len(found)})")

    overlay = {"apiVersion": "kustomize.config.k8s.io/v1beta1", "kind": "Kustomization",
               "resources": ["../../base"]}
    if entries:
        overlay["patches"] = entries
    write(os.path.join(a.out_dir, "overlays", a.environment, "kustomization.yaml"),
          yaml.safe_dump(overlay, sort_keys=False, width=10**6))

    values_files = [os.path.basename(p) for p in
                    (os.path.join(a.out_dir, "values", n) for n in layers(a, "values")) if os.path.isfile(p)]
    chart, chart_version, deps = chart_info(a.chart_dir)
    # The same shape as k8s-helm-deploy's create.json (cluster, namespace,
    # overlay_dir, applications), plus what made this one. Nothing that changes
    # from run to run (no run link, no requester: those are in the commit
    # message), so a run that changes nothing commits nothing. k8s-restore-cluster
    # reads only <cluster>/, never infra/: core-stack is installed by its own
    # plan, in order, not recreated in parallel.
    record = {
        "cluster": a.cluster,
        "namespace": a.namespace,
        "overlay_dir": a.environment,
        "applications": [{"name": a.release, "repo": a.cd_repo_url, "path": a.app_path}],
        "coreStack": {
            "repo": a.core_stack_repo,
            "ref": a.core_stack_ref,
            "component": a.component,
            "chart": chart,
            "chartVersion": chart_version,
            "dependencies": deps,
            "cloud": a.cloud,
            "values": values_files,
            "patches": patch_files,
            "crds": crd_names,
        },
    }
    write(os.path.join(a.out_dir, "create.json"), json.dumps(record, indent=2) + "\n")
    print(f"base: {len(rest)} objects, {len(crds)} CRDs; overlay {a.environment}: {len(entries)} patches")


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("command", choices=["stage", "order", "finish"])
    p.add_argument("--chart-dir", default="")
    p.add_argument("--client-dir", default="", help="the client's copy of the component folder, for their files")
    p.add_argument("--out-dir", required=True)
    p.add_argument("--rendered", default="")
    for k in ("cloud", "environment", "cluster", "component", "release"):
        p.add_argument(f"--{k}", required=True)
    for k in ("namespace", "core-stack-repo", "core-stack-ref", "cd-repo-url", "app-path"):
        p.add_argument(f"--{k}", default="")
    a = p.parse_args()
    check_names(a)
    if a.command == "stage":
        stage(a)
    elif a.command == "order":
        order(a)
    else:
        if not a.rendered or not a.chart_dir:
            fail("finish needs --rendered and --chart-dir")
        finish(a)


if __name__ == "__main__":
    main()
