#!/usr/bin/env python3
# Copyright (c) 2026 GitOps Manager, S.L.
# SPDX-License-Identifier: Apache-2.0
"""One runner set's sizes, from the plain `sizing` block a values file holds,
put into the scale set's pod template before the render.

The client's values.arc-<org>-<name>.yaml (written by the GUI's ARC page,
or by hand) says only what differs, by container name:

    sizing:
      containers:
        runner:
          requests: {cpu: 750m, memory: 2000Mi}
          limits: {cpu: 8000m, memory: 8000Mi}
        buildkitd:            # build sets only
          requests: {cpu: 750m, memory: 2000Mi}
          limits: {cpu: 8000m, memory: 8000Mi}
      buildkitVolumeSize: 100Gi   # build sets only

Helm replaces a list whole, so a values file cannot change one container's
resources without repeating every container. This works out the template's
containers (and, for the volume size, volumes) as the render would merge them,
sets the sizes by name, and writes the complete lists into the staged
values.<release>.yaml, the last file layer. Everything else in the pod
template is still ours, at the version being installed.

Does nothing for an organisation's shared release (no instance.kind in
SET_VALUES) or when no file has a sizing block. Stops the render on a name
that is not in the template or a value that is not a Kubernetes quantity.

Inputs (environment): VALUES_DIR, RELEASE, CLOUD, ENVIRONMENT, CLUSTER,
SET_VALUES (install-component's render step).
"""
import os
import re
import sys

import yaml

QUANTITY = re.compile(r"^[0-9]+(\.[0-9]+)?(m|[kMGTPE]i?|[kMGTPE])?$")
RESOURCE_KEYS = {"requests", "limits"}
AMOUNT_KEYS = {"cpu", "memory", "ephemeral-storage"}
BUILDKIT_VOLUME = "buildkit-ephemeral"


def fail(msg):
    print(f"::error::arc-runner-sets sizing: {msg}")
    sys.exit(1)


def merge(a, b):
    if isinstance(a, dict) and isinstance(b, dict):
        out = dict(a)
        for k, v in b.items():
            out[k] = merge(a[k], v) if k in a else v
        return out
    return b


def set_values(text):
    out = {}
    for line in (text or "").splitlines():
        k, sep, v = line.strip().partition("=")
        if sep:
            out[k] = v
    return out


def layer_names(cloud, environment, cluster, release):
    """As layout.py layers(): ours, then the client's, last wins."""
    names = ["values.yaml", "values-subscription.yaml", f"values-{cloud}.yaml",
             f"values.{environment}.yaml", f"values.{cluster}.yaml", f"values.{release}.yaml"]
    return list(dict.fromkeys(names))


def load(path):
    if not os.path.isfile(path):
        return None
    with open(path, encoding="utf-8") as f:
        return yaml.safe_load(f) or {}


def check_resources(name, res):
    if not isinstance(res, dict) or not res or set(res) - RESOURCE_KEYS:
        fail(f"sizing.containers.{name} takes requests and/or limits, got {res!r}")
    for part, amounts in res.items():
        if not isinstance(amounts, dict) or set(amounts) - AMOUNT_KEYS:
            fail(f"sizing.containers.{name}.{part} takes cpu, memory or ephemeral-storage, got {amounts!r}")
        for k, v in amounts.items():
            if not QUANTITY.match(str(v)):
                fail(f"sizing.containers.{name}.{part}.{k}: '{v}' is not a quantity (e.g. 750m, 2000Mi)")


def apply(merged, kind):
    """The pod template's lists with the sizing applied: {containers, volumes?},
    or None when there is nothing to do."""
    sizing = merged.get("sizing") or {}
    if not isinstance(sizing, dict):
        fail("sizing must be a map")
    unknown = set(sizing) - {"containers", "buildkitVolumeSize"}
    if unknown:
        fail(f"sizing has unknown keys: {', '.join(sorted(unknown))}")
    wanted = sizing.get("containers") or {}
    size = str(sizing.get("buildkitVolumeSize") or "").strip()
    if not wanted and not size:
        return None

    spec = ((merged.get(kind) or {}).get("template") or {}).get("spec") or {}
    out = {}
    if wanted:
        if not isinstance(wanted, dict):
            fail("sizing.containers must be a map of container name to resources")
        containers = [dict(c) for c in spec.get("containers") or []]
        names = [c.get("name") for c in containers]
        for name, res in wanted.items():
            if name not in names:
                fail(f"the {kind} set has no container '{name}' (it has: {', '.join(n for n in names if n)})")
            check_resources(name, res)
            c = containers[names.index(name)]
            c["resources"] = merge(c.get("resources") or {}, {k: {a: str(v) for a, v in amt.items()}
                                                               for k, amt in res.items()})
        out["containers"] = containers
    if size:
        if not QUANTITY.match(size):
            fail(f"buildkitVolumeSize: '{size}' is not a quantity (e.g. 100Gi)")
        volumes = [dict(v) for v in spec.get("volumes") or []]
        hit = [v for v in volumes if v.get("name") == BUILDKIT_VOLUME and "ephemeral" in v]
        if not hit:
            fail(f"buildkitVolumeSize is set but the {kind} set has no {BUILDKIT_VOLUME} volume "
                 "(only build sets build images)")
        v = hit[0]
        v["ephemeral"] = merge(v["ephemeral"], {"volumeClaimTemplate": {"spec": {"resources": {
            "requests": {"storage": size}}}}})
        out["volumes"] = volumes
    return out


def main(env=os.environ):
    sv = set_values(env.get("SET_VALUES", ""))
    kind = sv.get("instance.kind", "")
    if kind not in ("build", "deploy"):
        return None
    d = env["VALUES_DIR"]
    release = env["RELEASE"]
    merged = {}
    for n in layer_names(env["CLOUD"], env["ENVIRONMENT"], env["CLUSTER"], release):
        doc = load(os.path.join(d, n))
        if doc is not None:
            merged = merge(merged, doc)
    lists = apply(merged, kind)
    if lists is None:
        return None
    path = os.path.join(d, f"values.{release}.yaml")
    doc = load(path) or {}
    spec = doc.setdefault(kind, {}).setdefault("template", {}).setdefault("spec", {})
    spec.update(lists)
    with open(path, "w", encoding="utf-8") as f:
        yaml.safe_dump(doc, f, sort_keys=False)
    print(f"{release}: {kind} sizing applied ({', '.join(lists)})")
    return lists


if __name__ == "__main__":
    main()
