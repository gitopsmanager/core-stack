#!/usr/bin/env python3
# Copyright (c) 2026 GitOps Manager, S.L.
# SPDX-License-Identifier: Apache-2.0
"""Check and filter a `helm template` render before it goes to the CD repo.

    filter.py <rendered.yaml in> <rendered.yaml out> [<render-drop.yaml>]

Every document is parsed (PyYAML), so the checks see objects, not lines. The
documents that are kept are written out byte for byte, so the output is
exactly what Helm rendered, minus the dropped ones.

1. Drop. render-drop.yaml (beside the chart's Chart.yaml, optional) lists
   upstream objects the wrapper replaces with its own, for example a Secret
   the upstream chart always renders with a generated key:

       drop:
         - kind: Secret
           name: aws-load-balancer-tls
           namespace: kube-system      # optional

   An entry that matches nothing fails the render: the upstream chart has
   changed, and whatever the wrapper put in its place may no longer line up.

2. Secrets. A Secret with no data and no stringData (metadata and type only)
   is allowed: an operator fills it on the cluster (ECK's
   elastic-webhook-server-cert, External Secrets' webhook certificate). Any
   Secret that carries data or stringData fails the render: its value would
   be in git. Secrets come from External Secrets.

Exits 1, with ::error:: lines for GitHub, on any failure.
"""
import re
import sys

import yaml

SEPARATOR = re.compile(r"(?m)^---[ \t]*(?:#.*)?$")


def split_documents(text):
    """The render's documents as (source text, parsed object) pairs, empty
    documents left out. Split on the document separator, then each part is
    parsed on its own; the count is checked against a parse of the whole
    file, so a separator inside a value cannot silently split an object."""
    parts = SEPARATOR.split(text)
    docs = []
    for part in parts:
        obj = yaml.safe_load(part)
        if obj is None:
            continue
        docs.append((part, obj))
    whole = [d for d in yaml.safe_load_all(text) if d is not None]
    if len(whole) != len(docs):
        raise ValueError(f"document split mismatch: {len(docs)} parts, {len(whole)} documents")
    return docs


def objects(obj):
    """The object itself, or a List's items."""
    if isinstance(obj, dict) and str(obj.get("kind", "")).endswith("List") and isinstance(obj.get("items"), list):
        return [i for i in obj["items"] if isinstance(i, dict)]
    return [obj] if isinstance(obj, dict) else []


def ident(o):
    md = o.get("metadata") or {}
    return f"{o.get('kind')}/{md.get('namespace', '')}/{md.get('name', '')}".replace("//", "/")


def matches(entry, o):
    md = o.get("metadata") or {}
    if entry.get("kind") != o.get("kind") or entry.get("name") != md.get("name"):
        return False
    if "apiVersion" in entry and entry["apiVersion"] != o.get("apiVersion"):
        return False
    if "namespace" in entry and entry["namespace"] != md.get("namespace"):
        return False
    return True


def load_drop(path):
    if not path:
        return []
    with open(path, encoding="utf-8") as f:
        spec = yaml.safe_load(f) or {}
    entries = spec.get("drop") or []
    for e in entries:
        if not isinstance(e, dict) or not e.get("kind") or not e.get("name"):
            raise ValueError(f"{path}: every drop entry needs kind and name, got {e!r}")
    return entries


def secret_carries_data(o):
    return o.get("kind") == "Secret" and str(o.get("apiVersion", "v1")) == "v1" and bool(o.get("data") or o.get("stringData"))


def run(src, dst, drop_path=None):
    """Returns a list of error messages; writes dst only when there are none."""
    with open(src, encoding="utf-8") as f:
        text = f.read()
    try:
        docs = split_documents(text)
        drop = load_drop(drop_path)
    except (yaml.YAMLError, ValueError) as e:
        return [f"could not parse the render: {e}"]

    errors = []
    used = [False] * len(drop)
    kept = []
    for part, obj in docs:
        dropped = False
        for i, entry in enumerate(drop):
            if isinstance(obj, dict) and matches(entry, obj):
                used[i] = True
                dropped = True
                print(f"dropped (render-drop.yaml): {ident(obj)}")
        if dropped:
            continue
        for o in objects(obj):
            if secret_carries_data(o):
                keys = sorted(set((o.get("data") or {}).keys()) | set((o.get("stringData") or {}).keys()))
                errors.append(f"plain Secret with data: {ident(o)} (keys: {', '.join(keys)}). "
                              "Use an ExternalSecret; only an empty Secret an operator fills is allowed.")
            elif o.get("kind") == "Secret":
                print(f"empty Secret allowed (filled on the cluster): {ident(o)}")
        kept.append(part)

    for i, entry in enumerate(drop):
        if not used[i]:
            errors.append(f"render-drop.yaml entry matched nothing: {entry!r}. The upstream chart has changed; "
                          "check what replaces that object still lines up.")
    if errors:
        return errors

    # Kept parts are rejoined with the separator Helm uses.
    out = "".join("---" + (p if p.startswith("\n") else "\n" + p) for p in kept)
    with open(dst, "w", encoding="utf-8", newline="\n") as f:
        f.write(out)
    print(f"{len(kept)} objects kept, {len(docs) - len(kept)} dropped")
    return []


def main(argv):
    if len(argv) not in (3, 4):
        print(__doc__.split("\n\n")[1], file=sys.stderr)
        return 2
    errors = run(argv[1], argv[2], argv[3] if len(argv) == 4 else None)
    for e in errors:
        print(f"::error::{e}")
    return 1 if errors else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
