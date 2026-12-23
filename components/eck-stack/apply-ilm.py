#!/usr/bin/env python3
# Copyright (c) 2026 GitOps Manager, S.L.
# SPDX-License-Identifier: Apache-2.0
"""
Apply the index lifecycle (ILM) policies and component templates to
Elasticsearch, as eck-stack.yml's last step, once the stack is synced and
healthy. This is the agent's own call (kubeapi.set_seven_day_ilm_policy):
without it Elasticsearch keeps every log and metric forever and the data
volumes fill.

What to send is the chart's: the ConfigMap eck-ilm-policies, rendered from
the ilm.* values (the client's and the cluster's values files included) and
synced with the stack. Its "requests" key lists what to PUT where, in the
agent's order; the other keys are the request bodies. No ConfigMap means
ilm.enabled is false: nothing is applied.

How it reaches Elasticsearch: through kubectl only, so it is the same on
every cloud and on a local cluster, with no DNS name, certificate or network
path of the runner's own. The elastic user's password is read from ECK's
Secret and each request is made by curl inside an Elasticsearch pod. The
password goes to the pod on stdin and to curl on stdin (-K -): it is never on
a command line and never printed.

Each request is a PUT, so running this on every install is safe. A change
takes effect on the next rollover of each data stream.

    python3 apply-ilm.py --namespace eck

Exit 0: applied, or nothing to apply. Exit 1: Elasticsearch did not come up,
or refused a request (its answer is printed).
"""
import argparse
import base64
import json
import os
import shlex
import subprocess
import sys
import time

CONFIGMAP = "eck-ilm-policies"
# Where ECK mounts the HTTP certificate's CA in an Elasticsearch pod.
CA_FILE = "/usr/share/elasticsearch/config/http-certs/ca.crt"
RETRY = ("000", "429", "502", "503", "504")


def kubectl(*args, stdin=None, check=True):
    r = subprocess.run(["kubectl", *args], input=stdin, capture_output=True, text=True)
    if check and r.returncode != 0:
        sys.exit(f"apply-ilm: kubectl {' '.join(args[:4])} failed: {r.stderr.strip()}")
    return r


def read_configmap(namespace):
    """The ConfigMap's data, or None when it is not there (ilm.enabled false)."""
    r = kubectl("get", "configmap", CONFIGMAP, "--namespace", namespace, "--output", "json", check=False)
    if r.returncode != 0:
        if "NotFound" in r.stderr or "not found" in r.stderr:
            return None
        sys.exit(f"apply-ilm: the ConfigMap {CONFIGMAP} could not be read: {r.stderr.strip()}")
    return json.loads(r.stdout).get("data") or {}


def read_password(namespace, es):
    r = kubectl("get", "secret", f"{es}-es-elastic-user", "--namespace", namespace,
                "--output", "jsonpath={.data.elastic}")
    password = base64.b64decode(r.stdout.strip()).decode()
    if not password:
        sys.exit(f"apply-ilm: the Secret {es}-es-elastic-user has no elastic password")
    # Never printed here, and masked in a GitHub run's log all the same.
    if os.environ.get("GITHUB_ACTIONS") == "true":
        print(f"::add-mask::{password}")
    return password


def find_pod(namespace, es):
    """A running Elasticsearch pod of the cluster, or ''."""
    r = kubectl("get", "pods", "--namespace", namespace,
                "--selector", f"elasticsearch.k8s.elastic.co/cluster-name={es}",
                "--field-selector", "status.phase=Running",
                "--output", "jsonpath={.items[*].metadata.name}", check=False)
    names = r.stdout.split()
    return names[0] if names else ""


def request(namespace, pod, password, url, method="GET", body=None):
    """One request, made by curl inside the pod. Returns (http code, answer);
    code '000' when curl or kubectl itself failed."""
    # curl's config file syntax: backslash and double quote are escaped.
    user = ("elastic:" + password).replace("\\", "\\\\").replace('"', '\\"')
    curl = ["curl", "-K", "-", "-sS", "--cacert", CA_FILE, "--connect-timeout", "10", "--max-time", "60",
            "-w", "\\n%{http_code}", "-X", method]
    if body is not None:
        curl += ["-H", "Content-Type: application/json", "--data-binary", body]
    curl.append(url)
    script = "printf '%s\\n' " + shlex.quote(f'user = "{user}"') + " | " + " ".join(shlex.quote(c) for c in curl) + "\n"
    r = kubectl("exec", "--stdin", "--namespace", namespace, pod, "--container", "elasticsearch",
                "--", "sh", "-s", stdin=script, check=False)
    out = r.stdout.rstrip("\n")
    answer, _, code = out.rpartition("\n")
    if r.returncode != 0 or not code.isdigit():
        return "000", (r.stderr.strip() or out)
    return code, answer


def wait_until_up(namespace, es, password, base, timeout):
    """Wait for a running pod and a green or yellow cluster. Returns the pod."""
    print(f"Waiting up to {timeout}s for Elasticsearch {es} to report green or yellow")
    deadline = time.time() + timeout
    code, answer = "000", "no running Elasticsearch pod yet"
    while True:
        pod = find_pod(namespace, es)
        if pod:
            code, answer = request(namespace, pod, password, f"{base}/_cluster/health?wait_for_status=yellow&timeout=10s")
            if code == "200" and ('"status":"green"' in answer or '"status":"yellow"' in answer):
                print(f"Elasticsearch is up: {answer}")
                return pod
        if time.time() >= deadline:
            print(f"::error::Elasticsearch {es} was not green or yellow within {timeout}s. Last answer: HTTP {code} {answer}")
            print("No ILM policy or template was applied; logs are kept until this succeeds.")
            sys.exit(1)
        time.sleep(10)


def main():
    ap = argparse.ArgumentParser(description="Apply the ILM policies and component templates to Elasticsearch.")
    ap.add_argument("--namespace", default="eck")
    a = ap.parse_args()

    data = read_configmap(a.namespace)
    if data is None:
        print(f"No ConfigMap {CONFIGMAP} in {a.namespace}: ilm.enabled is false, so nothing is applied.")
        return
    es = (data.get("elasticsearch") or "").strip()
    if not es:
        sys.exit(f"apply-ilm: the ConfigMap {CONFIGMAP} does not name the Elasticsearch cluster (key elasticsearch)")
    timeout = int((data.get("waitTimeoutSeconds") or "600").strip())
    base = f"https://{es}-es-http.{a.namespace}.svc:9200"

    password = read_password(a.namespace, es)
    pod = wait_until_up(a.namespace, es, password, base, timeout)

    failed = 0
    for line in (data.get("requests") or "").splitlines():
        if not line.strip():
            continue
        path, name = line.split()
        body = data.get(name)
        if body is None:
            sys.exit(f"apply-ilm: the ConfigMap {CONFIGMAP} lists {name} but has no such key")
        # A dropped connection or a busy cluster is retried; a PUT lands the
        # same way twice. Anything else is Elasticsearch refusing the body.
        for attempt in (1, 2, 3):
            code, answer = request(a.namespace, pod, password, base + path, "PUT", body)
            if code not in RETRY:
                break
            print(f"PUT {path}: HTTP {code}, retrying ({attempt})")
            time.sleep(attempt * 5)
        if code.startswith("2"):
            print(f"PUT {path}: HTTP {code} {answer}")
        else:
            print(f"::error::PUT {path} failed: HTTP {code} {answer}")
            failed += 1
    if failed:
        sys.exit(f"apply-ilm: {failed} ILM request(s) failed")
    print("ILM policies and component templates applied.")


if __name__ == "__main__":
    main()
