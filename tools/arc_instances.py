# Copyright (c) 2026 GitOps Manager, S.L.
# SPDX-License-Identifier: Apache-2.0
"""ARC runner sets as instances: what arc-runner-sets.yml renders.

Each GitHub organisation on a cluster has one release of the arc-runner-sets
component, arc-runner-sets-<org> (shared.enabled: the GitHub App secret, the
zone CA, the runners' service account), and any number of instances, each a
build or a deploy runner scale set, each its own release and Argo CD
Application, arc-<org>-<name>. Adding one renders one; deleting one removes
only its Application (remove-component.yml); the others are untouched.

    arc_instances.py plan --cd-root CD --cluster K --cloud C --mode add|all
                          --org O [--instances JSON] [--build-name N]
                          [--deploy-name N] [--group G] [--build-available]

  add   the organisation's release, and the instances given (none given: the
        defaults, as a first install). The GUI's "deploy runners".
  all   every organisation's release and every instance already in the CD
        repo (infra/<cluster>/arc-*/), rendered again as each was asked for
        (the gom-arc-instance-<release> ConfigMap in its render). The stack
        file's own organisation, when it has no release there yet, gets one
        with the default instances. A core stack install or upgrade.

Prints (and writes to GITHUB_OUTPUT) bases and instances, JSON lists, each
item with release, namespace, set_values and set_typed_values for
install-component.

An instance: {kind: build|deploy, name, group?, labels?, minRunners?,
maxRunners?, sku?}. Empty fields are left to the values files.
"""
import argparse
import hashlib
import json
import os
import re
import sys

import yaml

ORG = re.compile(r"^[a-z0-9]([a-z0-9-]{0,37}[a-z0-9])?$")
# A scale set's name: what runs-on targets. ARC allows at most 45 characters.
NAME = re.compile(r"^[a-z0-9]([a-z0-9-]{0,43}[a-z0-9])?$")
# --set splits on commas and treats = \ { } [ ] specially: none of them here.
GROUP = re.compile(r"^[A-Za-z0-9][A-Za-z0-9 ._-]{0,63}$")
LABEL = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,62}$")
SKU = re.compile(r"^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$")
KINDS = ("build", "deploy")
MAX_RELEASE = 53   # Helm's limit on a release name
MAX_RUNNERS = 1000


class Refused(Exception):
    pass


def need(ok, why):
    if not ok:
        raise Refused(why)


def base_release(org):
    return f"arc-runner-sets-{org}"


def release(org, name):
    """An instance's release and Application name: arc-<org>-<name>, or, past
    Helm's 53 characters, cut to 44 and ended with 8 hex characters of the
    SHA-256 of "<org>/<name>". The GUI computes the same (ArcInstances.Release)."""
    full = f"arc-{org}-{name}"
    if len(full) <= MAX_RELEASE:
        return full
    digest = hashlib.sha256(f"{org}/{name}".encode("utf-8")).hexdigest()[:8]
    return f"{full[:44].rstrip('-')}-{digest}"


def default_name(cloud, kind):
    return f"{cloud}-linux-self-hosted-{kind}-runner"


def count(v, what):
    if v in (None, ""):
        return ""
    try:
        n = int(str(v).strip())
    except ValueError:
        raise Refused(f"{what} must be a whole number, got {v!r}")
    need(0 <= n <= MAX_RUNNERS, f"{what} must be between 0 and {MAX_RUNNERS}, got {n}")
    return str(n)


def check_instance(org, i):
    need(isinstance(i, dict), "each instance must be an object")
    kind = str(i.get("kind") or "").strip()
    need(kind in KINDS, f"an instance's kind is build or deploy, got {kind!r}")
    name = str(i.get("name") or "").strip()
    need(NAME.match(name) is not None,
         f"{name!r} is not a runner scale set name (lower-case letters, digits and dashes, at most 45)")
    group = str(i.get("group") or "").strip()
    need(group == "" or GROUP.match(group) is not None, f"{group!r} is not a runner group name")
    labels = [x.strip() for x in str(i.get("labels") or "").split(",") if x.strip()]
    for x in labels:
        need(LABEL.match(x) is not None, f"{x!r} is not a runner label")
    lo, hi = count(i.get("minRunners"), "minRunners"), count(i.get("maxRunners"), "maxRunners")
    need(lo == "" or hi == "" or int(lo) <= int(hi), f"{name}: minRunners {lo} is above maxRunners {hi}")
    sku = str(i.get("sku") or "").strip()
    need(sku == "" or SKU.match(sku) is not None, f"{sku!r} is not a node pool sku")
    return {"org": org, "kind": kind, "name": name, "group": group, "labels": ",".join(labels),
            "minRunners": lo, "maxRunners": hi, "sku": sku}


def common_values(cloud, cluster, zone_prefix, org, arc_push_client_id):
    v = [f"global.gom.cloud={cloud}", f"global.gom.cluster={cluster}",
         f"global.gom.zonePrefix={zone_prefix}", f"global.gom.githubOrg={org}"]
    if cloud == "azure":
        v.append(f"global.gom.azure.arcPushClientId={arc_push_client_id}")
    return v


def base_item(org, cloud, cluster, zone_prefix, arc_push_client_id, env_map=None):
    """env_map: (environment, dns zone, container registry) when the release
    must write the deploy runners' env-map ConfigMap itself. Without the
    subscription nothing else writes it, and a runner pod does not start
    without it."""
    v = common_values(cloud, cluster, zone_prefix, org, arc_push_client_id)
    t = ["shared.enabled=true", "build.enabled=false", "deploy.enabled=false"]
    if env_map:
        environment, dns_zone, registry = env_map
        v += [f"envMap.environment={environment}", f"envMap.dnsZone={dns_zone}",
              f"envMap.containerRegistry={registry}"]
        t.append("envMap.create=true")
    return {"org": org, "release": base_release(org), "namespace": f"arc-{org}",
            "set_values": "\n".join(v), "set_typed_values": "\n".join(t)}


def placement(prefix, sku):
    """The runner sku a set's pods (and its listener) are placed on, as the
    whole affinity and toleration lists: --set replaces a list, never merges."""
    term = f"{prefix}.spec.affinity.nodeAffinity.requiredDuringSchedulingIgnoredDuringExecution.nodeSelectorTerms[0].matchExpressions[0]"
    return [f"{term}.key=sku", f"{term}.operator=In", f"{term}.values[0]={sku}",
            f"{prefix}.spec.tolerations[0].key=sku", f"{prefix}.spec.tolerations[0].operator=Equal",
            f"{prefix}.spec.tolerations[0].value={sku}", f"{prefix}.spec.tolerations[0].effect=NoSchedule",
            f"{prefix}.spec.tolerations[1].key=kubernetes.azure.com/scalesetpriority",
            f"{prefix}.spec.tolerations[1].operator=Equal", f"{prefix}.spec.tolerations[1].value=spot",
            f"{prefix}.spec.tolerations[1].effect=NoSchedule"]


def instance_item(i, cloud, cluster, zone_prefix, arc_push_client_id):
    org, kind, name = i["org"], i["kind"], i["name"]
    other = "deploy" if kind == "build" else "build"
    v = common_values(cloud, cluster, zone_prefix, org, arc_push_client_id)
    v += [f"instance.{k}={i[k]}" for k in ("org", "kind", "name", "group", "labels", "minRunners", "maxRunners", "sku")]
    v += [f"{kind}.githubConfigUrl=https://github.com/{org}",
          f"{kind}.githubConfigSecret=global-arc-runner-{org}",
          f"{kind}.runnerScaleSetName={name}"]
    if i["group"]:
        v.append(f"{kind}.runnerGroup={i['group']}")
    for n, label in enumerate(x for x in i["labels"].split(",") if x):
        v.append(f"{kind}.scaleSetLabels[{n}]={label}")
    if i["sku"]:
        v += placement(f"{kind}.listenerTemplate", i["sku"]) + placement(f"{kind}.template", i["sku"])
    t = ["shared.enabled=false", f"{kind}.enabled=true", f"{other}.enabled=false"]
    if i["minRunners"]:
        t.append(f"{kind}.minRunners={i['minRunners']}")
    if i["maxRunners"]:
        t.append(f"{kind}.maxRunners={i['maxRunners']}")
    return {"org": org, "kind": kind, "name": name, "release": release(org, name), "namespace": f"arc-{org}",
            "set_values": "\n".join(v), "set_typed_values": "\n".join(t)}


def recorded(cd_root, cluster):
    """What the CD repo has: {org: [instance, ...]} for every organisation
    whose release is there, read from each instance's ConfigMap."""
    found = {}
    top = os.path.join(cd_root, "infra", cluster)
    if not os.path.isdir(top):
        return found
    for ns in sorted(os.listdir(top)):
        if not ns.startswith("arc-") or ns == "arc-system" or not os.path.isdir(os.path.join(top, ns)):
            continue
        org = ns[4:]
        if not os.path.isdir(os.path.join(top, ns, base_release(org))):
            continue
        found[org] = []
        for rel in sorted(os.listdir(os.path.join(top, ns))):
            path = os.path.join(top, ns, rel, "base", "rendered.yaml")
            if rel == base_release(org) or not os.path.isfile(path):
                continue
            with open(path, encoding="utf-8") as f:
                for doc in yaml.safe_load_all(f):
                    if isinstance(doc, dict) and doc.get("kind") == "ConfigMap" \
                            and ((doc.get("metadata") or {}).get("labels") or {}).get("gitopsmanager.io/arc-instance") == "true":
                        found[org].append(check_instance(org, doc.get("data") or {}))
    return found


# Where the default deploy set runs without the subscription's build set: the
# general pool, which every cluster has (Traefik runs there). The runners' own
# pool, sku=arc, comes with the subscription's cluster layout; the bootstraps'
# from-nothing clusters do not make one, and a set placed there would never
# start. With the build set the default is left to the values file (arc).
FREE_DEPLOY_SKU = "general"


def defaults(org, cloud, build_name, deploy_name, group, build_available):
    out = [{"kind": "deploy", "name": deploy_name or default_name(cloud, "deploy"), "group": group,
            "sku": "" if build_available else FREE_DEPLOY_SKU}]
    if build_available:
        out.insert(0, {"kind": "build", "name": build_name or default_name(cloud, "build"), "group": group})
    return [check_instance(org, i) for i in out]


def plan(a):
    org = (a.org or "").strip().lower()
    need(ORG.match(org) is not None, f"{a.org!r} is not a GitHub organisation name this can use")
    if a.mode == "add":
        given = json.loads(a.instances) if (a.instances or "").strip() else []
        need(isinstance(given, list), "--instances must be a JSON list")
        wanted = {org: [check_instance(org, i) for i in given]
                  or defaults(org, a.cloud, a.build_name, a.deploy_name, a.group, a.build_available)}
    else:
        wanted = recorded(a.cd_root, a.cluster)
        if org not in wanted:
            wanted[org] = defaults(org, a.cloud, a.build_name, a.deploy_name, a.group, a.build_available)
    # Without the subscription nothing else writes the deploy runners' env map.
    environment = (getattr(a, "environment", "") or "").strip()
    env_map = None
    if not a.build_available and environment:
        env_map = (environment, getattr(a, "dns_zone", "") or "", getattr(a, "container_registry", "") or "")
    bases, instances, seen = [], [], set()
    for o in sorted(wanted):
        bases.append(base_item(o, a.cloud, a.cluster, a.zone_prefix, a.arc_push_client_id, env_map))
        for i in wanted[o]:
            item = instance_item(i, a.cloud, a.cluster, a.zone_prefix, a.arc_push_client_id)
            need(item["release"] not in seen, f"{o}: two instances named {i['name']}")
            seen.add(item["release"])
            instances.append(item)
    return bases, instances


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = p.add_subparsers(dest="cmd", required=True)
    q = sub.add_parser("plan")
    q.add_argument("--cd-root", default="cd")
    q.add_argument("--cluster", required=True)
    q.add_argument("--cloud", required=True, choices=("aws", "azure", "gcp", "local"))
    q.add_argument("--mode", required=True, choices=("add", "all"))
    q.add_argument("--org", required=True)
    q.add_argument("--zone-prefix", default="")
    q.add_argument("--arc-push-client-id", default="")
    q.add_argument("--instances", default="")
    q.add_argument("--build-name", default="")
    q.add_argument("--deploy-name", default="")
    q.add_argument("--group", default="")
    q.add_argument("--environment", default="", help="for the env map written without the subscription")
    q.add_argument("--dns-zone", default="")
    q.add_argument("--container-registry", default="")
    q.add_argument("--build-available", action="store_true",
                   help="the build set's values (values-subscription.yaml) are in this release")
    a = p.parse_args()
    try:
        bases, instances = plan(a)
    except (Refused, ValueError) as e:
        print(f"::error::{e}", file=sys.stderr)
        return 1
    for b in bases:
        print(f"organisation {b['org']}: {b['release']}")
    for i in instances:
        print(f"  {i['kind']} {i['name']}: {i['release']}")
    out = os.environ.get("GITHUB_OUTPUT")
    if out:
        with open(out, "a", encoding="utf-8") as f:
            f.write("bases=" + json.dumps(bases, separators=(",", ":")) + "\n")
            f.write("instances=" + json.dumps(instances, separators=(",", ":")) + "\n")
    return 0


if __name__ == "__main__":
    sys.exit(main())
