#!/usr/bin/env python3
# Copyright (c) 2026 GitOps Manager, S.L.
# SPDX-License-Identifier: Apache-2.0
"""Check and filter a `helm template` render before it goes to the CD repo.

    filter.py <rendered.yaml in> <rendered.yaml out> [<render-drop.yaml>]

Every document is parsed (PyYAML), so the checks see objects, not lines. The
documents that are kept are written out byte for byte, so the output is
exactly what Helm rendered, minus the dropped ones and except for the
quantities in 3.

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

3. Quantities. Kubernetes saves a CPU or memory size in its shortest form
   (1000m as 1, 2048Mi as 2Gi). An operator that saves its own custom
   resource back (ECK does) then holds "1" where git holds "1000m", and Argo
   CD, which does not know that field of a custom resource is a size, reports
   the object OutOfSync for ever. So under every resources.requests and
   resources.limits, in any kind, a size is written the way Kubernetes would
   save it:

       1000m, 2000m     ->  "1", "2"      thousandths that make a whole
       1024Mi, 2048Mi   ->  1Gi, 2Gi      a whole number of the next unit up
       0.5, 1.5         ->  500m, 1500m   a fraction, as thousandths
       1.5Gi            ->  1536Mi        a fraction, in the next unit down

   Anything else (500m, 1500m, 1000Mi, 10Gi) is already the short form and
   is left alone, and so is every value outside requests and limits. Only the
   one line is edited, and the edited document is parsed again: it must be
   the original with those values changed and nothing else. When it is not
   (the chart wrote the map on one line, say), the document is left as Helm
   rendered it and a ::warning:: names the object and the values.

Exits 1, with ::error:: lines for GitHub, on any failure.
"""
import copy
import re
import sys
from fractions import Fraction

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


# --------------------------------------------------------------------------
# Quantities
# --------------------------------------------------------------------------

BINARY = ["Ki", "Mi", "Gi", "Ti", "Pi", "Ei"]
QUANTITY = re.compile(r"^([0-9]+)(?:\.([0-9]+))?(m|Ki|Mi|Gi|Ti|Pi|Ei)?$")
# One "key: value" line, the value a number with an optional unit, quoted or not.
QUANTITY_LINE = re.compile(
    r"^(?P<pre>[ \t]*(?:-[ \t]+)?(?P<key>[A-Za-z0-9_./-]+):[ \t]+)(?P<q>[\"']?)(?P<value>[0-9][0-9.]*[A-Za-z]*)(?P=q)"
    r"(?P<post>[ \t]*(?:#.*)?)$")


def short_form(value):
    """The size as Kubernetes saves it, or None when it is already that (or
    is a form this does not handle: it is then left as written)."""
    m = QUANTITY.match(str(value))
    if not m:
        return None
    whole, fraction, unit = m.group(1), m.group(2), m.group(3)
    number = Fraction(f"{whole}.{fraction}") if fraction else Fraction(int(whole))
    if unit == "m":
        # Thousandths that make a whole number.
        if fraction or number == 0 or number % 1000 or number >= 1000000:
            return None
        return str(int(number // 1000))
    if unit is None:
        # A fraction, as thousandths; a whole number is already short.
        if not fraction:
            return None
        milli = number * 1000
        if milli.denominator != 1 or milli == 0:
            return None
        return str(int(milli // 1000)) if milli % 1000 == 0 else f"{int(milli)}m"
    i = BINARY.index(unit)
    if number == 0:
        return None
    start = (number, i)
    while number.denominator != 1 and i > 0:
        number, i = number * 1024, i - 1
    if number.denominator != 1:
        return None
    while number % 1024 == 0 and i < len(BINARY) - 1:
        number, i = number // 1024, i + 1
    if (number, i) == start:
        return None
    return f"{int(number)}{BINARY[i]}"


def quantity_changes(obj, path=""):
    """Every size under a resources.requests or resources.limits that is not
    in its short form: (path, key, old, new), in the object's own order."""
    found = []
    if isinstance(obj, dict):
        resources = obj.get("resources")
        if isinstance(resources, dict):
            for section in ("requests", "limits"):
                sizes = resources.get(section)
                if isinstance(sizes, dict):
                    for key, value in sizes.items():
                        if isinstance(value, bool) or not isinstance(value, (str, int, float)):
                            continue
                        new = short_form(value)
                        if new is not None:
                            found.append((f"{path}/resources/{section}", key, value, new))
        for key, value in obj.items():
            found.extend(quantity_changes(value, f"{path}/{key}"))
    elif isinstance(obj, list):
        for i, value in enumerate(obj):
            found.extend(quantity_changes(value, f"{path}[{i}]"))
    return found


def with_short_forms(obj):
    """A copy of the object with every such size in its short form."""
    obj = copy.deepcopy(obj)

    def walk(node):
        if isinstance(node, dict):
            resources = node.get("resources")
            if isinstance(resources, dict):
                for section in ("requests", "limits"):
                    sizes = resources.get(section)
                    if isinstance(sizes, dict):
                        for key, value in list(sizes.items()):
                            if isinstance(value, bool) or not isinstance(value, (str, int, float)):
                                continue
                            new = short_form(value)
                            if new is not None:
                                sizes[key] = new
            for value in node.values():
                walk(value)
        elif isinstance(node, list):
            for value in node:
                walk(value)

    walk(obj)
    return obj


SIZES_PARENT = re.compile(r"^[ \t]*(?:-[ \t]+)?(?:requests|limits):[ \t]*(?:#.*)?$")


def under_sizes(lines, n):
    """Is line n directly under a "requests:" or "limits:" line? The nearest
    line above with less indentation must be one."""
    indent = len(lines[n]) - len(lines[n].lstrip(" \t"))
    for above in reversed(lines[:n]):
        text = above.rstrip("\r\n")
        if not text.strip() or text.lstrip().startswith("#"):
            continue
        if len(text) - len(text.lstrip(" \t")) < indent:
            return bool(SIZES_PARENT.match(text))
    return False


def shorten_quantities(part, obj):
    """The document's text with its sizes in short form. Returns (text,
    changes made, changes that could not be made)."""
    changes = quantity_changes(obj)
    if not changes:
        return part, [], []
    keys = {key for _, key, _, _ in changes}
    lines = part.splitlines(keepends=True)
    for n, line in enumerate(lines):
        body = line.rstrip("\r\n")
        m = QUANTITY_LINE.match(body)
        if not m or m.group("key") not in keys or not under_sizes(lines, n):
            continue
        new = short_form(m.group("value"))
        if new is None:
            continue
        # A whole number stays a string: some custom resources refuse a number.
        quote = m.group("q") or ('"' if new.isdigit() else "")
        lines[n] = f"{m.group('pre')}{quote}{new}{quote}{m.group('post')}" + line[len(body):]
    edited = "".join(lines)
    try:
        same = yaml.safe_load(edited) == with_short_forms(obj)
    except yaml.YAMLError:
        same = False
    if not same:
        return part, [], changes
    return edited, changes, []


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
        part, made, not_made = shorten_quantities(part, obj)
        name = ident(obj) if isinstance(obj, dict) else "?"
        for path, key, old, new in made:
            print(f"quantity: {name} {path.lstrip('/')}/{key} {old} -> {new}")
        if not_made:
            listed = ", ".join(f"{path.lstrip('/')}/{key} {old} (Kubernetes saves {new})" for path, key, old, new in not_made)
            print(f"::warning::{name}: a size is not in the form Kubernetes saves, and could not be rewritten "
                  f"safely; it is left as rendered. If an operator saves this object back, Argo CD will report it "
                  f"OutOfSync. Write the short form in the values: {listed}")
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
