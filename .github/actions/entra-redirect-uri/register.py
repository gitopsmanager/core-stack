#!/usr/bin/env python3
# Copyright (c) 2026 GitOps Manager, S.L.
# SPDX-License-Identifier: Apache-2.0
"""
Add https://<host>/oidc-callback to the Headlamp app registration's redirect
URIs, as the agent's HeadlampApply did. Called by action.yml; inputs arrive as
environment variables. STEP=read, then STEP=register.

The patcher credential, as the identity bootstrap writes it (JSON with
tenantId, clientId and clientSecret):
  aws:   /EKSManagerBootstrap/headlamp-patch-url (shared services Secrets Manager)
  azure: global-headlamp-patch-url (Key Vault KEY_VAULT_NAME)
  gcp:   global-headlamp-patch-url (Secret Manager in GCP_SECRETS_PROJECT)
  local: a local k3s test cluster (GOM_LOCAL_CLUSTER=true on the runner;
         examples/k3s). The Secret global-headlamp-patch-url in the namespace
         gom-local-secrets, with the keys tenantId, clientId and clientSecret,
         as create-headlamp-app --kube-namespace writes it. When the Secret
         is not there, nothing is registered and the run goes on: the
         callback is then added to the app registration by hand.

The host and the client ID are read from the cluster after the install: the
host from Headlamp's live Ingress (the agent read the same host from its
rendered Ingress file; either way it is the host that exists, not one composed
from the cluster and zone), the client ID from the headlamp-oidc secret, as
the agent did.

Standard library only; uses the aws, az, gcloud and kubectl CLIs already set up.
"""
import base64
import json
import os
import subprocess
import sys
import urllib.error
import urllib.parse
import urllib.request


def fail(msg):
    print(f"::error::{msg}")
    sys.exit(1)


LOCAL = os.environ.get("GOM_LOCAL_CLUSTER") == "true"
LOCAL_SECRETS_NAMESPACE = "gom-local-secrets"


def read_local_secret(name):
    """The store document of a local test cluster, as JSON text; None when it
    is not there. Read with the cluster's own kubeconfig, because this runs
    before the kube-context step."""
    kubeconfig = os.environ.get("GOM_LOCAL_KUBECONFIG", "")
    if not kubeconfig:
        fail("GOM_LOCAL_CLUSTER is set, so GOM_LOCAL_KUBECONFIG must name the cluster's kubeconfig file on the runner")
    r = subprocess.run(["kubectl", "--kubeconfig", kubeconfig, "-n", LOCAL_SECRETS_NAMESPACE, "get", "secret",
                        f"global-{name}", "--ignore-not-found", "-o", "json"], capture_output=True, text=True)
    if r.returncode != 0:
        fail(f"Could not read the Secret global-{name} in {LOCAL_SECRETS_NAMESPACE}: {r.stderr.strip()}")
    if not r.stdout.strip():
        return None
    data = json.loads(r.stdout).get("data") or {}
    return json.dumps({k: base64.b64decode(v).decode() for k, v in data.items()})


def read_secret(name):
    cloud = os.environ["CLOUD"]
    if cloud == "aws":
        region = os.environ.get("SECRETS_REGION", "")
        if not region:
            fail("secrets_region is required on AWS")
        cmd = ["aws", "secretsmanager", "get-secret-value", "--secret-id", f"/EKSManagerBootstrap/{name}",
               "--region", region, "--query", "SecretString", "--output", "text"]
        where = f"/EKSManagerBootstrap/{name} in Secrets Manager ({region})"
    elif cloud == "azure":
        vault = os.environ.get("KEY_VAULT_NAME", "")
        if not vault:
            fail("key_vault_name is required on Azure")
        cmd = ["az", "keyvault", "secret", "show", "--vault-name", vault, "--name", f"global-{name}",
               "--query", "value", "--output", "tsv"]
        where = f"global-{name} in Key Vault {vault}"
    elif cloud == "gcp":
        project = os.environ.get("GCP_SECRETS_PROJECT", "")
        if not project:
            fail("gcp_secrets_project is required on Google Cloud")
        cmd = ["gcloud", "secrets", "versions", "access", "latest", f"--secret=global-{name}", f"--project={project}"]
        where = f"global-{name} in Secret Manager ({project})"
    else:
        fail(f"cloud must be aws, azure or gcp, got {cloud!r}")
    r = subprocess.run(cmd, capture_output=True, text=True)
    if r.returncode != 0:
        fail(f"Could not read {where}: {r.stderr.strip()} "
             "Run the identity bootstrap's create-headlamp-app for this cloud.")
    return r.stdout.strip()


def http_json(method, url, headers=None, data=None, form=None):
    body = None
    headers = dict(headers or {})
    if form is not None:
        body = urllib.parse.urlencode(form).encode()
        headers["Content-Type"] = "application/x-www-form-urlencoded"
    elif data is not None:
        body = json.dumps(data).encode()
        headers["Content-Type"] = "application/json"
    req = urllib.request.Request(url, data=body, headers=headers, method=method)
    try:
        with urllib.request.urlopen(req, timeout=30) as resp:
            raw = resp.read()
            return resp.status, (json.loads(raw) if raw else {})
    except urllib.error.HTTPError as e:
        raw = e.read()
        try:
            return e.code, json.loads(raw)
        except ValueError:
            return e.code, {"raw": raw.decode(errors="replace")}


PATCH_FILE = os.path.join(os.environ.get("RUNNER_TEMP", "/tmp"), "headlamp-patch-url.json")


def kubectl(*args):
    r = subprocess.run(["kubectl", *args], capture_output=True, text=True)
    if r.returncode != 0:
        fail(f"kubectl {' '.join(args)}: {r.stderr.strip()}")
    return r.stdout.strip()


def step_read():
    if LOCAL:
        doc = read_local_secret("headlamp-patch-url")
        if doc is None:
            print(f"::notice::Local test cluster: no Secret global-headlamp-patch-url in {LOCAL_SECRETS_NAMESPACE}, "
                  "so the redirect URI is not registered here. Add https://<host>/oidc-callback to the app "
                  "registration yourself.")
            return
    else:
        doc = read_secret("headlamp-patch-url")
    try:
        patch = json.loads(doc)
    except ValueError as e:
        fail(f"headlamp-patch-url is not JSON: {e}")
    for k in ("tenantId", "clientId", "clientSecret"):
        if not patch.get(k):
            fail(f"headlamp-patch-url has no {k}")
    print(f"::add-mask::{patch['clientSecret']}")
    fd = os.open(PATCH_FILE, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w") as f:
        json.dump(patch, f)
    print("Patcher credential read.")


def step_register():
    if LOCAL and not os.path.exists(PATCH_FILE):
        print("Local test cluster: no patcher credential was read, so nothing is registered.")
        return
    try:
        with open(PATCH_FILE) as f:
            patch = json.load(f)
    except (OSError, ValueError) as e:
        fail(f"No patcher credential from the read step: {e}")
    finally:
        try:
            os.remove(PATCH_FILE)
        except OSError:
            pass

    ns = os.environ.get("HEADLAMP_NAMESPACE") or "headlamp"
    host = kubectl("-n", ns, "get", "ingress", "headlamp", "-o", "jsonpath={.spec.rules[0].host}")
    if not host:
        fail(f"Ingress {ns}/headlamp has no host")
    redirect_uri = f"https://{host}/oidc-callback"
    print(f"Redirect URI: {redirect_uri}")

    b64 = kubectl("-n", ns, "get", "secret", "headlamp-oidc", "-o", "jsonpath={.data.clientID}")
    client_id = base64.b64decode(b64).decode().strip() if b64 else ""
    if not client_id:
        fail(f"Secret {ns}/headlamp-oidc has no clientID")
    print(f"App ID: {client_id}")

    st, tok = http_json("POST", f"https://login.microsoftonline.com/{patch['tenantId']}/oauth2/v2.0/token",
                        form={"grant_type": "client_credentials", "client_id": patch["clientId"],
                              "client_secret": patch["clientSecret"],
                              "scope": "https://graph.microsoft.com/.default"})
    if st != 200:
        # An expired client secret lands here, and Entra never warns first.
        fail(f"No Graph token with the patcher credential ({st}): "
             f"{tok.get('error_description', tok)}. Its client secret may have expired.")
    hdr = {"Authorization": f"Bearer {tok['access_token']}"}

    q = urllib.parse.urlencode({"$filter": f"appId eq '{client_id}'", "$select": "id,web"})
    st, found = http_json("GET", f"https://graph.microsoft.com/v1.0/applications?{q}", headers=hdr)
    apps = found.get("value", []) if st == 200 else []
    if not apps:
        fail(f"Application {client_id} not found, or the patcher app does not own it ({st}).")

    uris = (apps[0].get("web") or {}).get("redirectUris", [])
    if redirect_uri in uris:
        print(f"Redirect URI already registered: {redirect_uri}")
        return
    st, body = http_json("PATCH", f"https://graph.microsoft.com/v1.0/applications/{apps[0]['id']}",
                         headers=hdr, data={"web": {"redirectUris": uris + [redirect_uri]}})
    if st not in (200, 204):
        fail(f"Graph PATCH {st}: {body}")
    print(f"Redirect URI added: {redirect_uri} ({len(uris) + 1} registered)")


if __name__ == "__main__":
    step = os.environ.get("STEP", "")
    if step == "read":
        step_read()
    elif step == "register":
        step_register()
    else:
        fail(f"step must be read or register, got {step!r}")
