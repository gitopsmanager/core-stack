#!/usr/bin/env python3
# Copyright (c) 2026 GitOps Manager, S.L.
# SPDX-License-Identifier: Apache-2.0
"""
The last word on a node pool run, from the cloud API: after Argo CD has synced
the nodepools Application and called it Healthy, poll the cloud until every
pool in the file is up and matches its file, and every pool the run removed
is gone. Then, on EKS, what ensure_nodegroup did after a create: the
cluster-autoscaler discovery tags and the cost tag on the node group's Auto
Scaling Group (EKS copies no node group tags onto it).

Why not stop at Healthy: a resource's Ready can still describe its previous
spec for a moment after a sync (ACK records no generation on it), and a
pruned resource is gone from Argo CD before the cloud has finished deleting
the pool.

  verify.py --cloud aws --cluster C --region R [--removed a,b] [--cost-tag-name N --cost-tag-value V]
  verify.py --cloud azure --cluster C --resource-group G --subscription S [--removed a,b]
  verify.py --cloud gcp --cluster C --project P --location L [--removed a,b]
  [--timeout-minutes 60]

Reads the pools from the resources in the nodepools namespace (kubectl, kube
context already set). Fails on a pool the cloud reports failed, or on the
timeout; writes a table to GITHUB_STEP_SUMMARY.
"""
import argparse
import json
import os
import subprocess
import sys
import time



def below(live, rendered):
    """True when the live major.minor is older than the rendered one (or unreadable)."""
    def mm(v):
        parts = str(v or "").split(".")
        return tuple(int(x) for x in parts[:2]) if len(parts) >= 2 and all(x.isdigit() for x in parts[:2]) else None
    a, b = mm(live), mm(rendered)
    return a is None or b is None or a < b

def run(cmd, ok_codes=(0,)):
    r = subprocess.run(cmd, capture_output=True, text=True)
    return r.returncode, r.stdout, r.stderr


def run_json(cmd):
    rc, out, err = run(cmd)
    if rc != 0:
        raise RuntimeError(f"{' '.join(cmd[:4])}: {err.strip()}")
    return json.loads(out or "null")


def not_found(err):
    return any(m in err for m in ("ResourceNotFoundException", "NotFound", "not found", "Could not find"))


KINDS = {"aws": "nodegroups.eks.services.k8s.aws",
         "azure": "managedclustersagentpools.containerservice.azure.com",
         "gcp": "containernodepools.container.cnrm.cloud.google.com"}


def resources(cloud):
    kind = KINDS[cloud]
    return run_json(["kubectl", "get", kind, "-n", "nodepools", "-o", "json"]).get("items", [])


# ── What each cloud says about one pool ──────────────────────────────────────
# (state, detail): state is "ok", "waiting", "failed" or "gone".

def aws_pool(a, name, spec):
    rc, out, err = run(["aws", "eks", "describe-nodegroup", "--cluster-name", a.cluster, "--nodegroup-name", name,
                        "--region", a.region, "--output", "json"])
    if rc != 0:
        return ("gone", "") if not_found(err) else ("waiting", err.strip()[:200])
    ng = json.loads(out)["nodegroup"]
    status = ng.get("status", "")
    if status in ("CREATE_FAILED", "DEGRADED", "DELETE_FAILED"):
        issues = "; ".join(f"{i.get('code')}: {i.get('message')}" for i in (ng.get("health") or {}).get("issues") or [])
        return "failed", f"{status} {issues}".strip()
    if spec is None:
        return "waiting", status
    if status != "ACTIVE":
        return "waiting", status
    sc = ng.get("scalingConfig") or {}
    want = spec.get("scalingConfig") or {}
    diffs = []
    for k in ("minSize", "maxSize"):
        if sc.get(k) != want.get(k):
            diffs.append(f"{k} {sc.get(k)} (file {want.get(k)})")
    # Not below the render: newer is a pool upgraded meanwhile, which no file
    # can take back (pre-render.py never renders below the live version).
    if below(ng.get("version"), spec.get("version")):
        diffs.append(f"version {ng.get('version')} (file {spec.get('version')})")
    if diffs:
        return "waiting", "ACTIVE, not yet as the file says: " + ", ".join(diffs)
    return "ok", f"ACTIVE, {sc.get('minSize')}-{sc.get('maxSize')}, desired {sc.get('desiredSize')}, {ng.get('version')}"


def aws_tag_asg(a, name):
    """ensure_nodegroup's tagging: autoscaler discovery (not propagated) and the cost tag (propagated)."""
    asg = run_json(["aws", "eks", "describe-nodegroup", "--cluster-name", a.cluster, "--nodegroup-name", name,
                    "--region", a.region, "--query", "nodegroup.resources.autoScalingGroups[0].name"])
    if not asg:
        raise RuntimeError(f"{name}: no Auto Scaling Group yet")
    tags = [
        {"ResourceId": asg, "ResourceType": "auto-scaling-group", "Key": "k8s.io/cluster-autoscaler/enabled",
         "Value": "true", "PropagateAtLaunch": False},
        {"ResourceId": asg, "ResourceType": "auto-scaling-group", "Key": f"k8s.io/cluster-autoscaler/{a.cluster}",
         "Value": "owned", "PropagateAtLaunch": False},
    ]
    if a.cost_tag_name and a.cost_tag_name != "EKSManager":
        tags.append({"ResourceId": asg, "ResourceType": "auto-scaling-group", "Key": a.cost_tag_name,
                     "Value": a.cost_tag_value, "PropagateAtLaunch": True})
    rc, _, err = run(["aws", "autoscaling", "create-or-update-tags", "--region", a.region, "--tags", json.dumps(tags)])
    if rc != 0:
        raise RuntimeError(f"{name}: tagging {asg}: {err.strip()}")


def azure_pool(a, name, spec):
    rc, out, err = run(["az", "aks", "nodepool", "show", "--resource-group", a.resource_group, "--cluster-name",
                        a.cluster, "--subscription", a.subscription, "--name", name, "-o", "json"])
    if rc != 0:
        return ("gone", "") if not_found(err) else ("waiting", err.strip()[:200])
    ap = json.loads(out)
    state = ap.get("provisioningState", "")
    if state == "Failed":
        return "failed", "Failed"
    if spec is None or state != "Succeeded":
        return "waiting", state
    diffs = []
    live_v = ".".join(str(ap.get("currentOrchestratorVersion") or ap.get("orchestratorVersion") or "").split(".")[:2])
    if below(live_v, spec.get("orchestratorVersion")):
        diffs.append(f"version {live_v} (file {spec.get('orchestratorVersion')})")
    if bool(ap.get("enableAutoScaling")) != bool(spec.get("enableAutoScaling")):
        diffs.append("autoscaling differs")
    if spec.get("enableAutoScaling"):
        for k in ("minCount", "maxCount"):
            if ap.get(k) != spec.get(k):
                diffs.append(f"{k} {ap.get(k)} (file {spec.get(k)})")
    elif ap.get("count") != spec.get("count"):
        diffs.append(f"count {ap.get('count')} (file {spec.get('count')})")
    if diffs:
        return "waiting", "Succeeded, not yet as the file says: " + ", ".join(diffs)
    return "ok", f"Succeeded, {live_v}"


def gcp_ready_nodes(name):
    """How many of the pool's nodes are in the cluster and Ready, or None when
    the cluster could not be asked. GKE's own description of a pool has no
    current count (initialNodeCount is only the size it was made with), and
    its instance groups' sizes need a Compute Engine permission the runner
    does not have. The nodes themselves are what the stack needs, and the
    cluster is already being asked: GKE labels each with its pool."""
    rc, out, _ = run(["kubectl", "get", "nodes", "-l", f"cloud.google.com/gke-nodepool={name}", "-o", "json"])
    if rc != 0:
        return None
    ready = 0
    for node in json.loads(out or "{}").get("items", []):
        if any(c.get("type") == "Ready" and c.get("status") == "True"
               for c in (node.get("status") or {}).get("conditions") or []):
            ready += 1
    return ready


def gcp_node_diffs(name, spec, zones):
    """A fixed pool's nodes against the file's nodeCount, which is per zone:
    exactly that many Ready in each zone. Not as the file says is waited for,
    and the run fails when the wait runs out: nothing of the stack runs
    without nodes.

    An autoscaled pool's nodes are not counted. The count is the autoscaler's:
    no starting size is written, so a new pool may be empty until a pod needs
    a node, and GKE's autoscaler does not bring a pool up to its minimum by
    itself (the minimum only stops it scaling down). Its limits are checked,
    by the caller."""
    fixed = spec.get("nodeCount")
    if fixed is None:
        return []
    zones = max(int(zones or 0), 1)
    ready = gcp_ready_nodes(name)
    if ready is None:
        return ["its nodes could not be counted (kubectl get nodes failed)"]
    if ready != int(fixed) * zones:
        return [f"{ready} nodes Ready (file {int(fixed) * zones}: {fixed} in each of {zones} zone{'s' if zones != 1 else ''})"]
    return []


def gcp_pool(a, name, spec):
    rc, out, err = run(["gcloud", "container", "node-pools", "describe", name, "--cluster", a.cluster,
                        "--project", a.project, "--location", a.location, "--format", "json"])
    if rc != 0:
        return ("gone", "") if not_found(err) else ("waiting", err.strip()[:200])
    np = json.loads(out)
    state = np.get("status", "")
    if state == "ERROR":
        return "failed", np.get("statusMessage") or "ERROR"
    if spec is None or state != "RUNNING":
        return "waiting", state
    diffs = []
    # A GKE pool is rendered with no version (GKE's auto-upgrade owns it), so
    # there is none to wait for; one from an older render is still checked.
    if spec.get("version") and below(np.get("version"), spec.get("version")):
        diffs.append(f"version {np.get('version')} (file {spec.get('version')})")
    auto, want = np.get("autoscaling") or {}, spec.get("autoscaling") or {}
    if want:
        for k in ("minNodeCount", "maxNodeCount"):
            if int(auto.get(k) or 0) != int(want.get(k) or 0):
                diffs.append(f"{k} {auto.get(k)} (file {want.get(k)})")
    elif auto.get("enabled"):
        diffs.append("autoscaling is still on (the file gives a fixed nodeCount)")
    # One instance group per zone the pool is in.
    diffs += gcp_node_diffs(name, spec, len(np.get("instanceGroupUrls") or []))
    if diffs:
        return "waiting", "RUNNING, not yet as the file says: " + ", ".join(diffs)
    return "ok", f"RUNNING, {np.get('version')}"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--cloud", required=True, choices=["aws", "azure", "gcp"])
    ap.add_argument("--cluster", required=True)
    ap.add_argument("--region", default="")
    ap.add_argument("--resource-group", default="")
    ap.add_argument("--subscription", default="")
    ap.add_argument("--project", default="")
    ap.add_argument("--location", default="")
    ap.add_argument("--removed", default="", help="cloud names of pools this run removed, comma separated")
    ap.add_argument("--cost-tag-name", default="")
    ap.add_argument("--cost-tag-value", default="")
    ap.add_argument("--timeout-minutes", type=int, default=60)
    a = ap.parse_args()

    check = {"aws": aws_pool, "azure": azure_pool, "gcp": gcp_pool}[a.cloud]
    name_of = {"aws": lambda r: r["spec"]["name"],
               "azure": lambda r: r["spec"].get("azureName") or r["metadata"]["name"],
               "gcp": lambda r: r["spec"].get("resourceID") or r["metadata"]["name"]}[a.cloud]
    removed = [n.strip() for n in a.removed.split(",") if n.strip()]
    deadline = time.time() + a.timeout_minutes * 60
    tagged = set()
    last = {}

    while True:
        items = resources(a.cloud)
        live_names = {name_of(r) for r in items if not r["metadata"].get("deletionTimestamp")}
        report, waiting, failed = {}, False, []
        for r in items:
            n = name_of(r)
            if r["metadata"].get("deletionTimestamp"):
                st, d = check(a, n, None)
                if st == "gone":
                    st, d = "waiting", "deleted; resource finishing"
                elif st != "failed":
                    st, d = "waiting", f"deleting ({d})"
            else:
                st, d = check(a, n, r["spec"])
            report[n] = (st, d)
        for n in removed:
            if n in live_names:
                report[n] = ("failed", "still in the file -- removed_pools names a pool the file keeps")
                continue
            st, d = check(a, n, None)
            report[n] = ("ok", "gone") if st == "gone" else ("failed" if st == "failed" else "waiting", f"deleting ({d})")
        for n, (st, d) in report.items():
            if st == "failed":
                failed.append(f"{n}: {d}")
            elif st == "waiting":
                waiting = True
            elif st == "ok" and a.cloud == "aws" and n not in removed and n not in tagged:
                aws_tag_asg(a, n)
                tagged.add(n)
        if report != last:
            for n, (st, d) in sorted(report.items()):
                print(f"  {n:24} {st:8} {d}")
            print("--")
            last = report
        if failed:
            summary(report)
            print("::error::" + " | ".join(failed))
            sys.exit(1)
        if not waiting:
            summary(report)
            print("Every pool is as its file says.")
            return
        if time.time() > deadline:
            summary(report)
            print(f"::error::Not every pool settled within {a.timeout_minutes} minutes (see above)")
            sys.exit(1)
        time.sleep(30)


def summary(report):
    path = os.environ.get("GITHUB_STEP_SUMMARY")
    if not path:
        return
    with open(path, "a", encoding="utf-8") as f:
        f.write("| Pool | State | Detail |\n|---|---|---|\n")
        for n, (st, d) in sorted(report.items()):
            f.write(f"| {n} | {st} | {d} |\n")


if __name__ == "__main__":
    main()
