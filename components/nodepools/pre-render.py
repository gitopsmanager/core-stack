#!/usr/bin/env python3
# Copyright (c) 2026 GitOps Manager, S.L.
# SPDX-License-Identifier: Apache-2.0
"""
Node pools: the file's pool entries resolved into what the operator needs, run
by the render once the values are staged and before Helm runs (nodepools.yml
passes it as pre_render).

The cluster's pools are in components/nodepools/values.<cluster>.yaml in the
client's core-stack repo, as `pools:`, one entry per pool (README.md: Name, Sku,
VMSize, Min, Max ...), plus, for a pool taken over, the live `NodegroupName` (AWS) / `SubnetId`
(Azure) / `AmiType` (AWS). No version: see below. This resolves
each entry exactly as the agent's create did -- names, labels, taints, AMI,
subnets -- and writes the result into the staged copy of
values.<cluster>.yaml as `resolved:`, which the templates render. So the CD
repo's values/ shows what each pool became, and the render needs no logic of
its own.

Ported, not redesigned:
  AWS    awsapi.create_all_nodepools / ensure_nodegroup / _build_eks_labels_and_taints /
         nodegroup_name_for_subnets; the AMI choice is terraform/create-cluster
         2-nodepools' (AL2 has no AMIs from Kubernetes 1.33)
  Azure  azureapi.create_all_nodepools / create_nodepool / _build_aks_labels_and_taints
  GCP    gkemanager-bootstrap terraform/create-cluster 2-nodepools (there is no agent
         on Google Cloud): labelled sku=<pool>, no sku taint, GKE_METADATA,
         auto-repair and auto-upgrade on, the cluster's node service
         account; Config Connector ContainerNodePools

Differences, each forced by the operator owning the pool:
  - a pool's file always carries min and max; the count is the starting size
    only (AWS desiredSize = Min, which ACK then leaves to the autoscaler;
    Azure omits count while autoscaling, as AKS reads it as fixed)
  - a system pool's CriticalAddonsOnly taint is in the spec from the start on
    both clouds (the agent tainted an AKS system pool after creating it; AKS
    accepts CriticalAddonsOnly at create, it refused only custom NoSchedule
    taints)
  - the file holds no version. An existing pool renders at its live version
    (read here), a new one at the cluster's -- both clouds' own default, and
    what the agent's create used. Upgrades are the agent's (or AKS
    auto-upgrade's); a render after one simply follows the cloud, so nothing
    ever asks an operator for a downgrade. A `Version` an older file still
    carries is ignored.
    GKE is apart: its pools render with no version at all. GKE upgrades the
    nodes itself (auto-upgrade, in the cluster's maintenance window), and a
    version in the CD repo would have Config Connector ask for the old one
    back after each upgrade.

Inputs (environment): VALUES_DIR (the staged values), CLOUD, CLUSTER,
ENVIRONMENT, SET_VALUES (global.gom.* the workflow sets: the region, or the
subscription and resource group). Uses the aws or az CLI, signed in by
install-component. Writes to GITHUB_OUTPUT: note.
"""
import json
import os
import re
import subprocess
import sys

import yaml

# terraform/create-cluster/2-nodepools' families.
GPU_FAMILIES = {"g4dn", "g5", "g6", "g6e", "p3", "p4d", "p4de", "p5"}
ARM_FAMILIES = {"t4g", "m6g", "m6gd", "c6g", "c6gd", "c6gn", "r6g", "r6gd", "m7g", "c7g", "r7g",
                "x2g", "im4g", "is4g"}
MAJOR_MINOR = re.compile(r"^(\d+)\.(\d+)")


def fail(msg):
    print(f"::error::{msg}")
    sys.exit(1)


# ── Shared ────────────────────────────────────────────────────────────────────

def parse_kv(text, where="", field=""):
    """ "team:red, env:prod" -> [("team", "red"), ("env", "prod")]; "gpu" -> [("gpu", "")].

    key:value, never key=value: "tier=day2" used to become the key "tier=day2"
    with no value, which the cloud then refused (GKE: HTTP 400, Invalid field
    'cluster.node_config.labels.key'). """
    out = []
    for part in (p.strip() for p in (str(text or "")).split(",") if p.strip()):
        k, _, v = part.partition(":")
        k, v = k.strip(), v.strip()
        if "=" in k:
            guess = k.replace("=", ":", 1)
            fail(f"{where}: {field} {part!r} is written with '='; use ':' between the key and the value, "
                 f"as in '{guess}'")
        if k:
            out.append((k, v))
    return out


# The keys a pool entry may have, per cloud (README.md). Anything else is a
# mistake, often a misspelt or borrowed name (Labels for ExtraLabels), and
# used to be ignored without a word.
POOL_KEYS = {
    # Sku and Count are common: GitOps Manager's pool contract carries both
    # for every cloud, also where this cloud's pools do not read one of them.
    "common": {"Name", "Sku", "VMSize", "Count", "Min", "Max", "Spot", "System", "ExtraLabels",
               "ExtraTaints", "DiskSize", "NodegroupName", "Version"},
    "aws": {"Subnets", "AmiType"},
    "azure": {"AutoScale", "NodeZones", "DiskType", "MaxIPs", "SpotPrice", "SubnetId", "noGpu"},
    "gcp": {"AutoScale", "NodeZones"},
}


def check_keys(pools, cloud):
    allowed = POOL_KEYS["common"] | POOL_KEYS.get(cloud, set())
    for i, p in enumerate(pools):
        if not isinstance(p, dict):
            fail(f"pools[{i}]: a pool is a mapping of fields (Name, VMSize, ...), got {p!r}")
        where = f"pools[{i}] ({p.get('Name')})"
        for k in p:
            if k in allowed:
                continue
            hint = ""
            if k in ("Labels", "Taints", "Label", "Taint"):
                hint = f"; did you mean Extra{k.rstrip('s')}s"
            elif k in set().union(*POOL_KEYS.values()):
                hint = f"; {k} is not a field on {cloud}"
            fail(f"{where}: unknown field {k!r}{hint}. Fields on {cloud}: {', '.join(sorted(allowed - {'Version'}))}")


def k8s_name(name):
    """The pool's resource name: a DNS-1123 label (the cloud name may not be one)."""
    n = re.sub(r"[^a-z0-9-]", "-", name.lower()).strip("-")[:63]
    return n or "pool"


def check_common(p, where):
    for f in ("Name", "VMSize"):
        if not str(p.get(f) or "").strip():
            fail(f"{where}: {f} is required")
    mn, mx = int(p.get("Min", 0)), int(p.get("Max", 0))
    if mn < 0 or mx < 1 or mn > mx:
        fail(f"{where}: Min {mn} and Max {mx} must satisfy 0 <= Min <= Max, Max >= 1")
    return mn, mx


# ── AWS ───────────────────────────────────────────────────────────────────────

def ami_type(instance_type):
    fam = instance_type.split(".")[0]
    if fam in GPU_FAMILIES:
        return "AL2023_x86_64_NVIDIA"
    if fam in ARM_FAMILIES:
        return "AL2023_ARM_64_STANDARD"
    return "AL2023_x86_64_STANDARD"


def eks_labels_and_taints(sku, extra_labels, extra_taints, system, where=""):
    """_build_eks_labels_and_taints, with the system taint first as create_task added it."""
    labels = {"sku": sku}
    for k, v in parse_kv(extra_labels, where, "ExtraLabels"):
        if k not in labels:
            labels[k] = v
    taints = [{"key": "sku", "value": sku, "effect": "NO_SCHEDULE"}]
    if system:
        taints.insert(0, {"key": "CriticalAddonsOnly", "value": "true", "effect": "NO_SCHEDULE"})
    for k, v in parse_kv(extra_taints, where, "ExtraTaints"):
        taints.append({"key": k, "value": v, "effect": "NO_SCHEDULE"})
    return labels, taints


def eks_name(p, sku, pool_subnets, all_subnets, az_of):
    """nodegroup_name_for_subnets, then ensure_nodegroup's spot suffix. A name the
    file gives (NodegroupName) is final."""
    if p.get("NodegroupName"):
        return p["NodegroupName"]
    name = p["Name"]
    if not (name and sku and name != sku):
        if pool_subnets and set(pool_subnets) != set(all_subnets):
            suffixes = sorted(az_of[s][-2:] for s in pool_subnets if az_of.get(s))
            name = name + "".join(suffixes)
    if p.get("Spot"):
        name += "s"
    return name


def resolve_aws(pools, cluster_info, az_of, account_id, tags):
    all_subnets = cluster_info["subnets"]
    out, seen = [], set()
    for i, p in enumerate(pools):
        where = f"pools[{i}] ({p.get('Name')})"
        mn, mx = check_common(p, where)
        sku = p.get("Sku") or p["Name"]
        subnets = [s.strip() for s in str(p.get("Subnets") or "").split(",") if s.strip()] or list(all_subnets)
        unknown = [s for s in subnets if s not in az_of]
        if unknown:
            fail(f"{where}: subnets {unknown} are not the cluster's")
        name = eks_name(p, sku, subnets if p.get("Subnets") else [], all_subnets, az_of)
        if name in seen or k8s_name(name) in seen:
            fail(f"{where}: two pools resolve to the node group name {name}")
        seen.update({name, k8s_name(name)})
        labels, taints = eks_labels_and_taints(sku, p.get("ExtraLabels"), p.get("ExtraTaints"), p.get("System"), where)
        out.append({
            "name": name,
            "k8sName": k8s_name(name),
            "sku": sku,
            "system": bool(p.get("System")),
            "instanceType": p["VMSize"],
            "amiType": p.get("AmiType") or ami_type(p["VMSize"]),
            "capacityType": "SPOT" if p.get("Spot") else "ON_DEMAND",
            # 80 when the file gives none, as ensure_nodegroup's default. A pool
            # taken over with no disk size of its own (0) keeps none: diskSize
            # cannot change after creation.
            "diskSize": 80 if str(p.get("DiskSize") or "") == "" else int(p["DiskSize"]),
            "minSize": mn,
            "maxSize": mx,
            # The starting size; ACK leaves it to the autoscaler afterwards.
            "desiredSize": mn,
            "subnets": subnets,
            "labels": labels,
            "taints": taints,
            "version": "",   # set_versions
            "nodeRole": f"arn:aws:iam::{account_id}:role/EKSManager-{cluster_info['name']}-node",
            "tags": {**tags, "Name": f"{cluster_info['name']}-{name}"},
        })
    return out


def aws_tags(env, cost_name, cost_value):
    """managed_tags_map: what the agent tags a node group with."""
    tags = {"EKSManager": "Managed", "Deployed By": "GitOpsManager", "Managed By": "EKSManagerAgent"}
    if env:
        tags["Environment"] = env
    if cost_name and cost_name != "EKSManager":
        tags[cost_name] = cost_value
    return tags


# ── Azure ─────────────────────────────────────────────────────────────────────

def aks_labels_and_taints(sku, extra_labels, extra_taints, system, where=""):
    """_build_aks_labels_and_taints. A system pool's only taint is CriticalAddonsOnly:
    AKS refuses custom NoSchedule taints there."""
    labels = {"sku": sku}
    for k, v in parse_kv(extra_labels, where, "ExtraLabels"):
        if k != "sku" and v != "":
            labels[k] = v
    if system:
        return labels, ["CriticalAddonsOnly=true:NoSchedule"]
    items = [("sku", sku)] + parse_kv(extra_taints)
    return labels, [f"{k}={v}:NoSchedule" for k, v in items]


def aks_name(p):
    """sku + "z" + zones (+ "s"), as create_nodepool_task named it. Adopted names are final."""
    if p.get("NodegroupName"):
        return p["NodegroupName"]
    zones = str(p.get("NodeZones") or "").replace(" ", "").replace(",", "")
    name = p["Name"].replace(" ", "") + (("z" + zones) if zones else "")
    return name + ("s" if p.get("Spot") else "")


def resolve_azure(pools, tags):
    out, seen = [], set()
    for i, p in enumerate(pools):
        where = f"pools[{i}] ({p.get('Name')})"
        mn, mx = check_common(p, where)
        name = aks_name(p)
        if not re.fullmatch(r"[a-z][a-z0-9]{0,11}", name):
            fail(f"{where}: {name!r} is not a valid AKS pool name (lower case letters and digits, "
                 "starting with a letter, at most 12)")
        if name in seen:
            fail(f"{where}: two pools resolve to the pool name {name}")
        seen.add(name)
        sku = p["Name"].replace(" ", "")
        labels, taints = aks_labels_and_taints(sku, p.get("ExtraLabels"), p.get("ExtraTaints"), p.get("System"), where)
        zones = [z.strip() for z in re.split(r"[,\s]+", str(p.get("NodeZones") or "")) if z.strip()]
        disk_type = p.get("DiskType") or "Managed"
        entry = {
            "name": name,
            "k8sName": k8s_name(name),
            "sku": sku,
            "mode": "System" if p.get("System") else "User",
            "vmSize": p["VMSize"],
            "osDiskType": disk_type,
            "maxPods": int(p.get("MaxIPs") or 40),
            "zones": zones,
            "labels": labels,
            "taints": taints,
            "version": "",   # set_versions
            "autoScale": bool(p.get("AutoScale")),
            "minCount": mn,
            "maxCount": mx,
            "count": int(p.get("Count") or mn or 1),
            "spot": bool(p.get("Spot")),
            "spotMaxPrice": float(p.get("SpotPrice") or "-1"),
            "noGpu": bool(p.get("noGpu")),
            "subnetId": p.get("SubnetId") or "",
            "tags": tags,
        }
        # The agent applied DiskSize only for Ephemeral disks.
        if disk_type == "Ephemeral" and p.get("DiskSize"):
            entry["osDiskSizeGB"] = int(p["DiskSize"])
        out.append(entry)
    return out


def azure_tags(env):
    """azure_managed_tags."""
    tags = {"AKSManager": "Managed", "deployed_by": "GitOpsManager", "managed_by": "AKSManagerAgent"}
    if env:
        tags["environment"] = env
    return tags


# ── GCP ───────────────────────────────────────────────────────────────────────

def gke_labels_and_taints(sku, extra_labels, extra_taints, system, where=""):
    """gkemanager-bootstrap's 2-nodepools: sku=<pool> and no sku taint, so the
    core stack and Config Connector (whose pods take no tolerations) can run on
    any pool. A system pool is tainted CriticalAddonsOnly, as on EKS and AKS."""
    labels = {"sku": sku}
    for k, v in parse_kv(extra_labels, where, "ExtraLabels"):
        if k not in labels:
            labels[k] = v
    taints = []
    if system:
        taints.append({"key": "CriticalAddonsOnly", "value": "true", "effect": "NO_SCHEDULE"})
    for k, v in parse_kv(extra_taints, where, "ExtraTaints"):
        taints.append({"key": k, "value": v, "effect": "NO_SCHEDULE"})
    return labels, taints


def gke_name(p):
    """The pool's name, plus "s" for spot as on EKS and AKS. Adopted names are final."""
    if p.get("NodegroupName"):
        return p["NodegroupName"]
    return p["Name"].replace(" ", "") + ("s" if p.get("Spot") else "")


def gke_nodes_account(cluster, project):
    """gkemanager-bootstrap 1-cluster's node service account."""
    return f"{('gke-' + cluster + '-nodes')[:30]}@{project}.iam.gserviceaccount.com"


def resolve_gcp(pools, cluster, project, resource_labels):
    out, seen = [], set()
    for i, p in enumerate(pools):
        where = f"pools[{i}] ({p.get('Name')})"
        mn, mx = check_common(p, where)
        name = gke_name(p)
        if not re.fullmatch(r"[a-z]([-a-z0-9]{0,38}[a-z0-9])?", name):
            fail(f"{where}: {name!r} is not a valid GKE node pool name (lower case letters, digits and -, "
                 "starting with a letter, at most 40)")
        if name in seen:
            fail(f"{where}: two pools resolve to the pool name {name}")
        seen.add(name)
        sku = p.get("Sku") or p["Name"].replace(" ", "")
        labels, taints = gke_labels_and_taints(sku, p.get("ExtraLabels"), p.get("ExtraTaints"), p.get("System"), where)
        zones = [z.strip() for z in re.split(r"[,\s]+", str(p.get("NodeZones") or "")) if z.strip()]
        out.append({
            "name": name,
            "k8sName": k8s_name(name),
            "sku": sku,
            "system": bool(p.get("System")),
            "machineType": p["VMSize"],
            "diskSizeGb": int(p.get("DiskSize") or 100),
            "spot": bool(p.get("Spot")),
            # As on AKS: a fixed size unless AutoScale is on. All per zone, as
            # GKE counts them.
            #   fixed       the pool holds Count nodes (Min, or 1, when Count
            #               is not given).
            #   AutoScale   GKE's own autoscaler owns the count between Min
            #               and Max, and no count of ours is written.
            # No starting size (initialNodeCount) either way: it is a value of
            # the moment the pool was made, which Config Connector would go on
            # comparing after the autoscaler has moved the count.
            "autoScale": bool(p.get("AutoScale")),
            "count": int(p.get("Count") or mn or 1),
            "minNodeCount": mn,
            "maxNodeCount": mx,
            "zones": zones,
            "labels": labels,
            "taints": taints,
            # No version: GKE's auto-upgrade owns it (the template writes none).
            "serviceAccount": gke_nodes_account(cluster, project),
            # GKE itself puts goog-gke-node-pool-provisioning-model on every
            # pool (on-demand, or spot for a spot pool). Left out, Config
            # Connector sees one label more in Google Cloud than in the spec
            # and updates the pool on every reconcile, for ever. Written as
            # GKE sets it, the two match and nothing is updated.
            "resourceLabels": {**resource_labels,
                               "goog-gke-node-pool-provisioning-model": "spot" if p.get("Spot") else "on-demand"},
        })
    return out


def gcp_labels(env, cost_name, cost_value):
    """gkemanager-bootstrap 1-cluster's labels."""
    labels = {"gkemanager": "managed", "deployed-by": "gitopsmanager", "managed-by": "gitopsmanager"}
    if env:
        labels["environment"] = env.lower()
    if cost_name:
        labels[cost_name.lower()] = (cost_value or "").lower()
    return labels


# ── IO ────────────────────────────────────────────────────────────────────────

def run_json(cmd):
    r = subprocess.run(cmd, capture_output=True, text=True)
    if r.returncode != 0:
        fail(f"{' '.join(cmd[:4])} ... failed: {r.stderr.strip()}")
    return json.loads(r.stdout or "null")


def major_minor(v):
    """ "1.33.4" or "1.33" -> (1, 33); anything else -> None."""
    m = MAJOR_MINOR.match(str(v or ""))
    return (int(m.group(1)), int(m.group(2))) if m else None


def live_versions(cloud, cluster, sv):
    """Each existing pool's Kubernetes major.minor, by its cloud name. None
    for GKE, whose pools render without a version."""
    out = {}
    if cloud == "aws":
        region = sv.get("global.gom.aws.region") or os.environ.get("AWS_REGION", "")
        names = run_json(["aws", "eks", "list-nodegroups", "--cluster-name", cluster, "--region", region,
                          "--output", "json"]).get("nodegroups") or []
        for n in names:
            ng = run_json(["aws", "eks", "describe-nodegroup", "--cluster-name", cluster, "--nodegroup-name", n,
                           "--region", region, "--output", "json"])["nodegroup"]
            mm = major_minor(ng.get("version"))
            if mm:
                out[n] = f"{mm[0]}.{mm[1]}"
    elif cloud == "gcp":
        return out
    else:
        sub = sv.get("global.gom.azure.subscriptionId", "")
        rg = sv.get("global.gom.azure.resourceGroup", "")
        for p in run_json(["az", "aks", "nodepool", "list", "--cluster-name", cluster, "--resource-group", rg,
                           "--subscription", sub, "--output", "json"]) or []:
            mm = major_minor(p.get("currentOrchestratorVersion") or p.get("orchestratorVersion"))
            if mm:
                out[p["name"]] = f"{mm[0]}.{mm[1]}"
    return out


def set_versions(resolved, live, cluster_version):
    """Each pool's version: its live one when it exists, else the cluster's."""
    for r in resolved:
        r["version"] = live.get(r["name"]) or cluster_version


def set_values():
    """global.gom.* from the workflow's set_values (k=v lines)."""
    out = {}
    for line in os.environ.get("SET_VALUES", "").splitlines():
        k, sep, v = line.strip().partition("=")
        if sep:
            out[k] = v
    return out


def load(path, cluster):
    doc = {}
    if os.path.isfile(path):
        with open(path, encoding="utf-8") as f:
            doc = yaml.safe_load(f) or {}
    pools = doc.get("pools") or []
    if not isinstance(pools, list):
        fail(f"values.{cluster}.yaml: pools must be a list")
    return doc, pools


def resolve(pools, cloud, cluster, sv):
    if cloud == "aws":
        region = sv.get("global.gom.aws.region") or os.environ.get("AWS_REGION", "")
        c = run_json(["aws", "eks", "describe-cluster", "--name", cluster, "--region", region, "--output", "json"])["cluster"]
        account_id = c["arn"].split(":")[4]
        subnets = c["resourcesVpcConfig"]["subnetIds"]
        wanted = sorted({s.strip() for p in pools for s in str(p.get("Subnets") or "").split(",") if s.strip()} | set(subnets))
        sn = run_json(["aws", "ec2", "describe-subnets", "--region", region, "--subnet-ids", *wanted, "--output", "json"])
        az_of = {s["SubnetId"]: s["AvailabilityZone"] for s in sn["Subnets"]}
        tags = aws_tags(sv.get("global.gom.zonePrefix", ""), sv.get("global.gom.costTag.name", ""),
                        sv.get("global.gom.costTag.value", ""))
        resolved = {"cloud": "aws", "cluster": cluster, "region": region,
                    "pools": resolve_aws(pools, {"name": cluster, "subnets": subnets}, az_of, account_id, tags)}
        cluster_version = major_minor(c.get("version"))
    elif cloud == "azure":
        sub = sv.get("global.gom.azure.subscriptionId", "")
        rg = sv.get("global.gom.azure.resourceGroup", "")
        if not sub or not rg:
            fail("global.gom.azure.subscriptionId and global.gom.azure.resourceGroup are required")
        tags = azure_tags(sv.get("global.gom.zonePrefix", ""))
        resolved = {"cloud": "azure", "cluster": cluster,
                    "clusterArmId": f"/subscriptions/{sub}/resourceGroups/{rg}/providers/Microsoft.ContainerService/managedClusters/{cluster}",
                    "pools": resolve_azure(pools, tags)}
        aks = run_json(["az", "aks", "show", "--name", cluster, "--resource-group", rg, "--subscription", sub,
                        "--output", "json"])
        cluster_version = major_minor(aks.get("currentKubernetesVersion") or aks.get("kubernetesVersion"))
    elif cloud == "gcp":
        project = sv.get("global.gom.gcp.project", "")
        location = sv.get("global.gom.gcp.location", "")
        if not project or not location:
            fail("global.gom.gcp.project and global.gom.gcp.location are required")
        gke = run_json(["gcloud", "container", "clusters", "describe", cluster, "--project", project,
                        "--location", location, "--format", "json"])
        labels = gcp_labels(sv.get("global.gom.zonePrefix", ""), sv.get("global.gom.costTag.name", ""),
                            sv.get("global.gom.costTag.value", ""))
        resolved = {"cloud": "gcp", "cluster": cluster, "project": project, "location": location,
                    # The cluster's bare name, never its full path
                    # (projects/P/locations/L/clusters/C). Config Connector
                    # looks a pool up by an id it builds as
                    # project/location/cluster/pool; with a path in the cluster
                    # slot that id is split wrongly, the pool is "not found",
                    # and the next reconcile tries to create it again:
                    # UpdateFailed, "already exists", and no later change
                    # reaches Google. The project and the location come from
                    # the pool's own annotation and spec.location.
                    "clusterRef": cluster,
                    "pools": resolve_gcp(pools, cluster, project, labels)}
        # For the record only: no pool is rendered at it. GKE gives a new pool
        # the control plane's version and upgrades it from there.
        full = gke.get("currentMasterVersion") or ""
        if pools and not major_minor(full):
            fail(f"could not read {cluster}'s Kubernetes version")
        resolved["clusterVersion"] = full
        return resolved
    else:
        fail(f"node pools from the CD repo are for aws, azure and gcp, got {cloud!r}")
    if pools and not cluster_version:
        fail(f"could not read {cluster}'s Kubernetes version, which a new pool takes")
    resolved["clusterVersion"] = f"{cluster_version[0]}.{cluster_version[1]}" if cluster_version else ""
    return resolved


def output(**kv):
    if os.environ.get("GITHUB_OUTPUT"):
        with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as out:
            for k, v in kv.items():
                out.write(f"{k}={v}\n")


def main():
    vdir = os.environ["VALUES_DIR"]
    cloud, cluster = os.environ["CLOUD"], os.environ["CLUSTER"]
    sv = set_values()
    path = os.path.join(vdir, f"values.{cluster}.yaml")
    doc, pools = load(path, cluster)
    check_keys(pools, cloud)
    resolved = resolve(pools, cloud, cluster, sv)
    if cloud != "gcp":
        set_versions(resolved["pools"], live_versions(cloud, cluster, sv) if pools else {}, resolved["clusterVersion"])
    for p in pools:
        p.pop("Version", None)

    # No "keeps a system pool" check here: the file holds only the pools taken
    # over so far, which need not include one. The GitOps Manager GUI refuses to
    # remove the last system pool, and AKS refuses it too.
    doc["resolved"] = resolved
    with open(path, "w", encoding="utf-8") as f:
        f.write(f"# pools: the cluster's node pools. resolved: written by\n"
                f"# components/nodepools/pre-render.py at render time.\n")
        yaml.safe_dump(doc, f, sort_keys=False)
    names = ", ".join(f"{p['name']} {p.get('version', '')}".strip() for p in resolved["pools"]) or "none"
    print(f"node pools on {cluster}: {names}")
    output(note=f"node pools: {names}")


if __name__ == "__main__":
    main()
