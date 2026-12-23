#!/usr/bin/env python3
# Copyright (c) 2026 GitOps Manager, S.L.
# SPDX-License-Identifier: Apache-2.0
"""
The addresses a cluster serves, as a Markdown table for a run's summary.

    python3 tools/addresses.py --cluster <name> >> "$GITHUB_STEP_SUMMARY"

Read from the cluster, with the kubectl context already set: Traefik's
IngressRoutes and plain Ingresses. So the table holds what is installed, no
more: a component that was skipped is not in it, and an app of your own is.

Each component has two routes, <cluster>-<namespace>-<app>.<zone> and the
shorter <namespace>-<app>.<zone>. Only the first is listed.

No password is printed. A run's summary is read by everyone who can read the
repository, so for a password the table gives the command that fetches it.

A cluster that cannot be read is not an error here: the summary says so and
the exit code is 0, since this runs last and must not fail an install that
worked.

With --jobs, a second table follows: every job of this run, its result and a
link to its log. The addresses come first, so the one thing a person wants
from an install is at the top of the run's page, and each component is one
click away. Read from GitHub with the run's own token (GH_TOKEN; it needs
actions: read). When it cannot be read the summary says so, and nothing fails.
"""
import argparse
import json
import os
import re
import subprocess
import sys
import urllib.request

# route name -> (what to call it, path to open, how to sign in). By the name of
# the route alone: the namespace is a setting and differs between clusters.
KNOWN = {
    "python-hello": ("Example app", "", "none"),
    "argocd-web-ui": ("Argo CD", "", "ARGOCD"),
    "headlamp": ("Headlamp", "", "single sign-on"),
    "argo-web-ui": ("Argo Workflows", "", ""),
    "redisinsights": ("RedisInsight", "", "none"),
    "traefik-web-ui": ("Traefik dashboard", "/dashboard/", "none"),
    "kibana-web-ui": ("Kibana", "", "ELASTIC"),
    "elasticsearch": ("Elasticsearch API", "", "ELASTIC"),
    "apm-server": ("APM server (for agents)", "", ""),
    "http-server": ("Log intake over HTTP (Filebeat)", "", ""),
}
ORDER = list(KNOWN)
HOST = re.compile(r"Host\(([^)]*)\)")
NAME = re.compile(r"`([^`]+)`")


def hosts_of_match(match):
    """Every host name in a Traefik rule: Host(`a`) and Host(`a`, `b`)."""
    out = []
    for inner in HOST.findall(match or ""):
        out.extend(NAME.findall(inner))
    return out


def collect(routes, ingresses):
    """[{host, namespace, name, scheme}], one per host, IngressRoutes first."""
    seen = {}
    for item in routes:
        spec = item.get("spec") or {}
        entry = spec.get("entryPoints") or []
        # No entry points means all of them; only a route held to plain "web"
        # is not served on HTTPS.
        scheme = "http" if entry and "websecure" not in entry else "https"
        for route in spec.get("routes") or []:
            for host in hosts_of_match(route.get("match")):
                seen.setdefault(host, {"host": host, "namespace": item["metadata"]["namespace"],
                                       "name": item["metadata"]["name"], "scheme": scheme})
    for item in ingresses:
        spec = item.get("spec") or {}
        tls = {h for t in spec.get("tls") or [] for h in t.get("hosts") or []}
        for rule in spec.get("rules") or []:
            host = rule.get("host")
            if host:
                seen.setdefault(host, {"host": host, "namespace": item["metadata"]["namespace"],
                                       "name": item["metadata"]["name"],
                                       "scheme": "https" if host in tls else "http"})
    return list(seen.values())


def drop_short_names(found, cluster):
    """Leave out <namespace>-<app>.<zone> when <cluster>-<namespace>-<app>.<zone> is there too."""
    hosts = {f["host"] for f in found}
    return [f for f in found if f"{cluster}-{f['host']}" not in hosts]


def base_name(name):
    return name[:-len("-zone")] if name.endswith("-zone") else name


def rows(found, cluster, secrets):
    """(rows, notes): the table's rows and the password commands under it."""
    argocd_secret = next(((ns, n) for ns, n in secrets if n == f"{cluster}-argocd-admin-secret"), None)
    notes = {}
    out = []
    for f in found:
        known = KNOWN.get(base_name(f["name"]))
        what, path, sign_in = known if known else (f"{f['namespace']}/{f['name']}", "", "")
        if sign_in == "ARGOCD":
            if argocd_secret:
                sign_in = "user `admin`, password: command 1 below"
                notes[1] = ("Argo CD's password",
                            f"kubectl -n {argocd_secret[0]} get secret {argocd_secret[1]} "
                            "-o 'jsonpath={.data.data\\.password}' | base64 -d | base64 -d")
            else:
                sign_in = f"user `admin`, password in the secret store as `{cluster}-argocd-admin-secret`"
        elif sign_in == "ELASTIC":
            secret = next(((ns, n) for ns, n in secrets
                           if ns == f["namespace"] and n.endswith("-es-elastic-user")), None)
            if secret:
                sign_in = "user `elastic`, password: command 2 below"
                notes[2] = ("The `elastic` user's password",
                            f"kubectl -n {secret[0]} get secret {secret[1]} "
                            "-o 'jsonpath={.data.elastic}' | base64 -d")
            else:
                sign_in = "user `elastic`"
        key = base_name(f["name"])
        rank = ORDER.index(key) if key in KNOWN else len(ORDER)
        out.append((rank, what, f"{f['scheme']}://{f['host']}{path}", sign_in))
    out.sort(key=lambda r: (r[0], r[1], r[2]))
    return [r[1:] for r in out], [(k, *notes[k]) for k in sorted(notes)]


def markdown(cluster, table, notes):
    lines = [f"## Addresses on {cluster}", ""]
    if not table:
        lines.append("No addresses: the cluster has no routes yet.")
        return "\n".join(lines) + "\n"
    lines += ["| What | Address | Sign in |", "|---|---|---|"]
    for what, url, sign_in in table:
        lines.append(f"| {what} | {url} | {sign_in or '-'} |")
    for number, title, command in notes:
        lines += ["", f"**Command {number}.** {title}:", "", "```", command, "```"]
    return "\n".join(lines) + "\n"


def kubectl(*args):
    return subprocess.run(["kubectl", *args], capture_output=True, text=True, timeout=120)


def read_cluster():
    """(routes, ingresses, secrets, problems). A kind the cluster lacks is empty, not a problem."""
    problems = []
    routes = []
    r = kubectl("get", "ingressroutes.traefik.io", "--all-namespaces", "--output", "json")
    if r.returncode == 0:
        routes = json.loads(r.stdout).get("items", [])
    elif "the server doesn't have a resource type" not in r.stderr:
        problems.append("Traefik routes: " + (r.stderr.strip().splitlines()[-1] if r.stderr.strip() else "could not be read"))
    ingresses = []
    r = kubectl("get", "ingresses.networking.k8s.io", "--all-namespaces", "--output", "json")
    if r.returncode == 0:
        ingresses = json.loads(r.stdout).get("items", [])
    else:
        problems.append("Ingresses: " + (r.stderr.strip().splitlines()[-1] if r.stderr.strip() else "could not be read"))
    # Names only, and as the server's own table: no secret's value is fetched.
    secrets = []
    r = kubectl("get", "secrets", "--all-namespaces", "--no-headers")
    if r.returncode == 0:
        for line in r.stdout.splitlines():
            parts = line.split()
            if len(parts) >= 2:
                secrets.append((parts[0], parts[1]))
    return routes, ingresses, secrets, problems


RESULT = {"success": "ok", "failure": "**failed**", "cancelled": "cancelled",
          "timed_out": "**timed out**", "skipped": "skipped"}


def job_label(name):
    """'install / traefik / traefik' -> 'traefik': the caller's job names are
    dropped where they only repeat, so a row reads as the component."""
    parts = [p.strip() for p in name.split(" / ") if p.strip()]
    if len(parts) > 1 and parts[0] == "install":
        parts = parts[1:]
    out = []
    for part in parts:
        if not out or out[-1] != part:
            out.append(part)
    return " / ".join(out)


def jobs_markdown(jobs, own_job=""):
    """The run's jobs as a table. Jobs that were skipped (another cloud's, or
    switched off) are counted, not listed; this job itself is left out."""
    lines = ["", "## What ran", ""]
    listed, skipped = [], 0
    for job in jobs:
        name = job.get("name") or ""
        if own_job and name.split(" / ")[-1].strip() == own_job:
            continue
        result = job.get("conclusion") or job.get("status") or ""
        if result == "skipped":
            skipped += 1
            continue
        listed.append((job_label(name), RESULT.get(result, result.replace("_", " ")), job.get("html_url") or ""))
    if not listed:
        lines.append("No jobs to list.")
        return "\n".join(lines) + "\n"
    lines += ["| Job | Result | Log |", "|---|---|---|"]
    for label, result, url in listed:
        lines.append(f"| {label} | {result} | {'[open](' + url + ')' if url else '-'} |")
    if skipped:
        lines += ["", f"Skipped, and not listed: {skipped} (for another cloud, or switched off in the stack file)."]
    return "\n".join(lines) + "\n"


def read_jobs():
    """Every job of this run's attempt, from GitHub's API, in the order it gives."""
    api = os.environ.get("GITHUB_API_URL", "https://api.github.com")
    repo, run = os.environ["GITHUB_REPOSITORY"], os.environ["GITHUB_RUN_ID"]
    attempt = os.environ.get("GITHUB_RUN_ATTEMPT", "1")
    token = os.environ.get("GH_TOKEN") or os.environ.get("GITHUB_TOKEN") or ""
    if not token:
        raise RuntimeError("no token was given (GH_TOKEN)")
    jobs, page = [], 1
    while page <= 10:
        req = urllib.request.Request(
            f"{api}/repos/{repo}/actions/runs/{run}/attempts/{attempt}/jobs?per_page=100&page={page}",
            headers={"Authorization": f"Bearer {token}", "Accept": "application/vnd.github+json",
                     "X-GitHub-Api-Version": "2022-11-28"})
        with urllib.request.urlopen(req, timeout=30) as r:
            got = json.load(r).get("jobs") or []
        jobs += got
        if len(got) < 100:
            break
        page += 1
    return jobs


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--cluster", required=True)
    ap.add_argument("--jobs", action="store_true", help="add the run's jobs, with a link to each one's log")
    ap.add_argument("--own-job", default="Addresses", help="this job's own name, left out of the jobs table")
    args = ap.parse_args()
    try:
        routes, ingresses, secrets, problems = read_cluster()
    except Exception as e:  # kubectl missing, a timeout: still not a failed install
        print(f"## Addresses on {args.cluster}\n\nThe cluster could not be read: {e}")
        routes = None
    if routes is not None:
        found = drop_short_names(collect(routes, ingresses), args.cluster)
        table, notes = rows(found, args.cluster, secrets)
        sys.stdout.write(markdown(args.cluster, table, notes))
        for p in problems:
            print(f"\nNot read: {p}")
    if args.jobs:
        try:
            sys.stdout.write(jobs_markdown(read_jobs(), args.own_job))
        except Exception as e:  # no permission, no network: still not a failed install
            print(f"\n## What ran\n\nThe run's jobs could not be read from GitHub: {e}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
