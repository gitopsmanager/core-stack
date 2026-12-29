#!/usr/bin/env python3
# Copyright (c) 2026 GitOps Manager, S.L.
# SPDX-License-Identifier: Apache-2.0
"""Check, on a local k3s test cluster, that what the cluster has stored still
works: the GitHub App that writes your CD repo, and Argo CD's admin sign-in.

Both are stored once, by the setup, and kept. Nothing tells the cluster when
they stop being true: the App is deleted or reinstalled on GitHub, its key is
revoked, the cluster is stopped and started with something out of step. A
workflow then fails in the middle of a job, with a message about a token or a
sync. This says so first, and says what to do.

Run by examples/k3s/setup.sh, on every run, and by install-core-stack as its
first job on a local cluster. By hand, run check-cluster.sh beside this: it
finds a Python that runs, the CD repo and the kubeconfig, and starts this:

    bash examples/k3s/check-cluster.sh

What it checks:

  The GitHub App  (a problem fails the check)
    - the Secret global-cd-repo-secret is in the secret store, and whole
    - GitHub accepts the App's key: the App still exists, the key is its own
    - the App is installed on your CD repo and on no other
    - the installation the Secret names is that one. An App that was
      uninstalled and installed again has a new installation: with
      --update-installation-id that one value is written into the Secret
      (the setup asks you first). The key is never changed.

  Argo CD  (a problem is a warning: the install itself talks to Argo CD
  through kubectl, so it can go on)
    - the admin password in the secret store signs in to Argo CD
    - Argo CD can read the CD repo

  With --sync-argocd-copy (the setup passes it; the install's check never
  does) Argo CD's own copy of the App, the Secret repo-secret in the
  namespace argocd, is first put in step with the secret store when the two
  differ. Once the core stack is installed, External Secrets writes that copy
  and is asked to do it now. Before that nothing else would: Terraform
  writes the copy once and never again, so an App replaced before the first
  install would leave Argo CD with the old one, unable to read the CD repo.

  With --only runners (the setup runs it; the install never does) nothing is
  checked. The App is stored a second time, as the Secret
  global-arc-global-arc-runner-<org> in the secret store, where the core
  stack's deploy runner set reads the App it registers with (install_arc in
  the stack file). Only when it can be used for that: the App belongs to an
  organization, and it has the organization permission self-hosted runners:
  write, which create-app.py asks for with --org. Otherwise it says why not,
  and nothing is stored. The copy follows the App: a new App or a new
  installation id is written into it on the next setup.

It reads the App's key from the cluster and signs with openssl; the key is in
a file of its own, in a folder only you can read, only while it signs. Argo
CD is reached through kubectl (a port-forward to the argocd-server pod), so
it needs no DNS name or certificate. Nothing secret is printed.

Exit 0: nothing wrong with the App. Exit 1: something is; each line starting
[PROBLEM] says what, and how to put it right. Exit 3: the one thing wrong is
that the App was installed again (--update-installation-id puts it right).
"""
from __future__ import annotations

import argparse
import base64
import importlib.util
import json
import os
import re
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request
from pathlib import Path

# The App's own script has the GitHub calls and the installation rules; they
# are used as they are, so the check and the setup can never disagree.
_spec = importlib.util.spec_from_file_location("create_app", Path(__file__).resolve().parent / "create-app.py")
app_tools = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(app_tools)

SECRET_NAME = app_tools.SECRET_NAME
IN_ACTIONS = os.environ.get("GITHUB_ACTIONS") == "true"

problems: list = []
warnings: list = []
reinstalled = False  # the one problem a setup may put right itself


def ok(text: str) -> None:
    print(f"[OK]      {text}", flush=True)


def problem(text: str) -> None:
    problems.append(text)
    print(f"[PROBLEM] {text}", flush=True)
    if IN_ACTIONS:
        print("::error::" + text.replace("\n", "%0A"), flush=True)


def warn(text: str) -> None:
    warnings.append(text)
    print(f"[WARN]    {text}", flush=True)
    if IN_ACTIONS:
        print("::warning::" + text.replace("\n", "%0A"), flush=True)


def stored(data: dict, key: str) -> str:
    """One value of a store Secret. Kubernetes shows it as base64, and the
    stored value is base64 itself, as the cloud secret stores hold it."""
    raw = data.get(key)
    if not raw:
        return ""
    try:
        return base64.b64decode(base64.b64decode(raw)).decode("utf-8")
    except (ValueError, UnicodeDecodeError):
        return ""


def read_secret(kubectl: list, namespace: str, name: str):
    """The Secret's data, or None when it is not there."""
    code, out, err = app_tools.run(kubectl + ["get", "secret", name, "--namespace", namespace,
                                              "--ignore-not-found", "--output", "json"], timeout=30)
    if code != 0:
        raise app_tools.Fail(f"kubectl could not read the Secret {name} in {namespace}:\n  {err or out}")
    if not out:
        return None
    return json.loads(out).get("data") or {}


# --------------------------------------------------------------------------
# The GitHub App
# --------------------------------------------------------------------------

def app_jwt(openssl: str, app_id: str, pem: str) -> str:
    folder = tempfile.mkdtemp(prefix="check-cluster-")  # mode 0700
    keyfile = os.path.join(folder, "app.pem")
    try:
        fd = os.open(keyfile, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
        with os.fdopen(fd, "wb") as handle:
            handle.write(pem.encode("utf-8"))

        def sign(data: bytes) -> bytes:
            done = subprocess.run([openssl, "dgst", "-sha256", "-sign", keyfile],
                                  input=data, capture_output=True, timeout=30)
            if done.returncode != 0 or not done.stdout:
                raise app_tools.Fail("openssl could not sign with the stored key: it is not a private key.")
            return done.stdout

        return app_tools.build_jwt(app_id, sign)
    finally:
        try:
            os.remove(keyfile)
        except OSError:
            pass
        try:
            os.rmdir(folder)
        except OSError:
            pass


def check_app(kubectl: list, namespace: str, cd_repo: str, openssl: str, update: bool) -> None:
    again = ("Make a new App: run examples/k3s/setup.sh --replace-app (it asks before it "
             "replaces the stored one).")
    data = read_secret(kubectl, namespace, SECRET_NAME)
    if data is None:
        problem(f"The Secret {SECRET_NAME} is not in the namespace {namespace}: the cluster has no GitHub App.\n"
                "  Run examples/k3s/setup.sh: it makes one.")
        return
    app_id = stored(data, "data.githubAppID")
    installation_id = stored(data, "data.githubAppInstallationID")
    pem = stored(data, "data.githubAppPrivateKey")
    url = stored(data, "data.url")
    if not (app_id.isdigit() and pem.strip()):
        problem(f"The Secret {SECRET_NAME} in {namespace} has no App id or no private key.\n  {again}")
        return

    try:
        jwt = app_jwt(openssl, app_id, pem)
        app = app_tools.github("GET", "/app", "asking GitHub about the App", token=jwt) or {}
    except app_tools.GitHubError as err:
        if err.status in (401, 404):
            problem(f"GitHub does not accept the stored key for App {app_id}: the App was deleted on GitHub, "
                    f"or this key was removed from it.\n  {again}")
            return
        raise
    slug = str(app.get("slug") or app_id)
    ok(f"GitHub accepts the stored key: the App is {slug}")

    found = app_tools.look_at_installations(jwt)
    if not found:
        problem(f"The App {slug} is not installed anywhere.\n"
                f"  Install it here: https://github.com/apps/{slug}/installations/new\n"
                f'  Choose "Only select repositories", tick {cd_repo} only, and Install. Then run this again.')
        return
    current, name, wrong = app_tools.judge_installations(found, cd_repo)
    if current is None:
        problem(wrong[0].upper() + wrong[1:])
        return
    ok(f"The App is installed on {name} and on nothing else")

    if str(current) != installation_id:
        if update:
            patch = {"stringData": {"data.githubAppInstallationID": app_tools.b64text(str(current))}}
            app_tools.must(kubectl + ["patch", "secret", SECRET_NAME, "--namespace", namespace,
                                      "--type", "merge", "--patch", json.dumps(patch)],
                           "writing the new installation id into the Secret")
            ok(f"The Secret now names installation {current} (it named {installation_id or 'none'}). The key is unchanged.")
        else:
            global reinstalled
            reinstalled = True
            problem(f"The App was installed again on GitHub: its installation is now {current}, and the Secret "
                    f"{SECRET_NAME} still names {installation_id or 'none'}, so no token can be made.\n"
                    "  Run examples/k3s/setup.sh: it asks, then writes the new installation id into the Secret. "
                    "The App's key is not changed.")
            return
    else:
        ok(f"The Secret names that installation ({current})")

    wanted = f"https://github.com/{cd_repo}.git".lower()
    if url.lower() != wanted:
        warn(f"The Secret {SECRET_NAME} names the CD repo {url or '(nothing)'}, and the stack file says {cd_repo}. "
             "Argo CD reads the CD repo from the Secret's address.")


# --------------------------------------------------------------------------
# The App a second time, for the deploy runner set
# --------------------------------------------------------------------------

RUNNERS_PREFIX = "global-arc-global-arc-runner-"


def sync_runners_copy(kubectl: list, namespace: str, openssl: str, cluster: str) -> str:
    """Store the App as the core stack's runner sets read it, when it can
    register runners. Returns "" (not stored: it says why), "kept" (already
    in step) or "written"."""
    data = read_secret(kubectl, namespace, SECRET_NAME)
    app_id = stored(data or {}, "data.githubAppID")
    installation_id = stored(data or {}, "data.githubAppInstallationID")
    pem = stored(data or {}, "data.githubAppPrivateKey")
    if not (app_id.isdigit() and installation_id.isdigit() and pem.strip()):
        return ""  # no App, or not whole: the App check says so
    app = app_tools.github("GET", "/app", "asking GitHub about the App",
                           token=app_jwt(openssl, app_id, pem)) or {}
    owner = app.get("owner") or {}
    login = str(owner.get("login") or "")
    turn_on = f'"install_arc": true and "github_org": "{login.lower()}" in stacks/{cluster}.json'
    if owner.get("type") != "Organization":
        ok("Runners: the App belongs to a personal account, which has no runners of its own to register. "
           'Leave "install_arc": false in the stack file.')
        return ""
    if (app.get("permissions") or {}).get(app_tools.RUNNERS_PERMISSION) != "write":
        ok(f"Runners: this App may not register runners on {login} (it was made before the setup asked for "
           "that). Leave \"install_arc\": false in the stack file, or make a new App that can: "
           "examples/k3s/setup.sh --replace-app.")
        return ""
    name = RUNNERS_PREFIX + login.lower()
    # As the store holds every document: each value the base64 of the text,
    # under the key data.<name> (create-app.py, build_secret_manifest).
    values = {"data.github_app_id": app_tools.b64text(app_id),
              "data.github_app_installation_id": app_tools.b64text(installation_id),
              "data.github_app_private_key": app_tools.b64text(pem),
              "data.github_org_url": app_tools.b64text(f"https://github.com/{login}")}
    have = read_secret(kubectl, namespace, name)
    if have is not None and all(have.get(key) == app_tools.b64text(value) for key, value in values.items()):
        ok(f"Runners: the App is stored for the deploy runner set too ({name}). It installs with {turn_on}.")
        return "kept"
    # Through stdin: the key is never an argument.
    manifest = {"apiVersion": "v1", "kind": "Secret", "type": "Opaque",
                "metadata": {"name": name, "namespace": namespace}, "stringData": values}
    code, out, err = app_tools.run(kubectl + ["apply", "--filename", "-"],
                                   stdin=json.dumps(manifest).encode("utf-8"), timeout=30)
    if code != 0:
        raise app_tools.Fail(f"kubectl could not store the App for the runner set (the Secret {name} in "
                             f"{namespace}):\n  {err or out}")
    ok(f"Runners: the App can register runners on {login}, and is now stored for the deploy runner set too "
       f"({name}). The runner controller and one deploy runner set install with {turn_on}.")
    return "written"


# --------------------------------------------------------------------------
# Argo CD
# --------------------------------------------------------------------------

def post_json(url: str, body: dict, token: str = "", method: str = "POST"):
    """(status, decoded JSON or None). 0 when nothing answered."""
    request = urllib.request.Request(url, method=method,
                                     data=json.dumps(body).encode("utf-8") if method == "POST" else None)
    request.add_header("Content-Type", "application/json")
    if token:
        request.add_header("Authorization", f"Bearer {token}")
    try:
        with urllib.request.urlopen(request, timeout=30) as reply:
            return reply.status, json.loads(reply.read().decode("utf-8") or "null")
    except urllib.error.HTTPError as err:
        return err.code, None
    except (urllib.error.URLError, OSError, ValueError):
        return 0, None


def port_forward(kubectl: list, namespace: str):
    """A port-forward to the argocd-server pod. Returns (process, local port),
    or (None, 0) when it did not start."""
    try:
        process = subprocess.Popen(
            kubectl + ["port-forward", "--namespace", namespace, "deployment/argocd-server", ":8080",
                       "--address", "127.0.0.1"],
            stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, stdin=subprocess.DEVNULL, text=True)
    except OSError:
        return None, 0
    deadline = time.monotonic() + 30
    while time.monotonic() < deadline:
        line = process.stdout.readline()
        if not line:
            break
        match = re.search(r"127\.0\.0\.1:(\d+)", line)
        if match:
            return process, int(match.group(1))
    process.kill()
    return None, 0


APP_FIELDS = ("githubAppID", "githubAppInstallationID", "githubAppPrivateKey")


def sync_argocd_copy(kubectl: list, store_namespace: str) -> str:
    """Put Argo CD's copy of the GitHub App (argocd/repo-secret) in step with
    the secret store. Returns what was done: "" (nothing to do), "asked"
    (External Secrets was asked to write it now) or "written"."""
    store = read_secret(kubectl, store_namespace, SECRET_NAME)
    copy = read_secret(kubectl, "argocd", "repo-secret")
    if not store or copy is None:
        return ""  # no App yet, or Argo CD not installed yet: Terraform writes the copy
    # A store value is base64 of what the copy's data holds.
    wanted = {}
    for field in APP_FIELDS:
        try:
            wanted[field] = base64.b64decode(store.get(f"data.{field}") or "").decode("ascii")
        except (ValueError, UnicodeDecodeError):
            wanted[field] = ""
    if not all(wanted.values()):
        return ""  # the store's Secret is not whole: the App check says so
    if all(copy.get(field) == wanted[field] for field in APP_FIELDS):
        return ""

    # Is the copy External Secrets' to write? Not before the core stack is
    # installed: then there is no such kind in the cluster, and kubectl fails.
    code, out, _ = app_tools.run(kubectl + ["get", "externalsecrets.external-secrets.io", "repo-secret",
                                            "--namespace", "argocd", "--ignore-not-found", "--output", "name"],
                                 timeout=30)
    if code == 0 and out:
        code, out, err = app_tools.run(kubectl + ["annotate", "externalsecrets.external-secrets.io", "repo-secret",
                                                  "--namespace", "argocd", f"force-sync={int(time.time())}",
                                                  "--overwrite"], timeout=30)
        if code != 0:
            raise app_tools.Fail(f"kubectl could not ask External Secrets to write Argo CD's copy of the App:\n  {err or out}")
        for _ in range(15):
            time.sleep(2)
            copy = read_secret(kubectl, "argocd", "repo-secret") or {}
            if all(copy.get(field) == wanted[field] for field in APP_FIELDS):
                break
        ok("Argo CD's copy of the GitHub App differed from the secret store: External Secrets was asked to write it now")
        return "asked"

    # The three fields only, and through stdin: the key is never an argument.
    manifest = {"apiVersion": "v1", "kind": "Secret",
                "metadata": {"name": "repo-secret", "namespace": "argocd"},
                "data": wanted}
    code, out, err = app_tools.run(kubectl + ["apply", "--server-side", "--force-conflicts",
                                              "--field-manager", "gom-k3s-setup", "--filename", "-"],
                                   stdin=json.dumps(manifest).encode("utf-8"), timeout=30)
    if code != 0:
        raise app_tools.Fail(f"kubectl could not write Argo CD's copy of the GitHub App (the Secret repo-secret in argocd):\n  {err or out}")
    ok("Argo CD's copy of the GitHub App differed from the secret store: written from the store")
    return "written"


def check_argocd(kubectl: list, store_namespace: str, cluster: str, cd_repo: str) -> None:
    code, out, _ = app_tools.run(kubectl + ["get", "deployment", "argocd-server", "--namespace", "argocd",
                                            "--ignore-not-found", "--output", "name"], timeout=30)
    if code != 0 or not out:
        ok("Argo CD is not installed yet: its sign-in is checked once it is")
        return
    secret = f"{cluster}-argocd-admin-secret"
    data = read_secret(kubectl, store_namespace, secret)
    password = stored(data or {}, "data.password")
    if not password:
        warn(f"The Secret {secret} is not in the namespace {store_namespace}, or holds no password: "
             "Argo CD's admin sign-in could not be checked. A deploy that signs in to Argo CD will fail.")
        return

    process, port = port_forward(kubectl, "argocd")
    if not process:
        warn("Argo CD could not be reached through kubectl (its pod is not running yet?): "
             "its sign-in was not checked.")
        return
    try:
        base = f"http://127.0.0.1:{port}"
        status, reply = 0, None
        for _ in range(5):
            status, reply = post_json(f"{base}/api/v1/session", {"username": "admin", "password": password})
            if status:
                break
            time.sleep(2)
        if status == 200 and reply and reply.get("token"):
            ok(f"Argo CD accepts the admin password in the Secret {secret}")
        elif status in (401, 403):
            warn(f"Argo CD does not accept the admin password in the Secret {secret}: the two are out of step. "
                 "A deploy that signs in to Argo CD will fail.\n"
                 "  Argo CD's own copy is written from that Secret by External Secrets: look at "
                 "kubectl --namespace argocd get externalsecret  and at why it is not Ready.")
            return
        else:
            warn(f"Argo CD's sign-in could not be checked (it answered {status or 'nothing'}).")
            return

        token = reply["token"]
        status, repos = post_json(f"{base}/api/v1/repositories?forceRefresh=true", {}, token=token, method="GET")
        wanted = f"https://github.com/{cd_repo}".lower()
        seen = False
        for repo in (repos or {}).get("items") or []:
            address = str(repo.get("repo") or "").lower()
            if address.endswith(".git"):
                address = address[:-4]
            if address != wanted:
                continue
            seen = True
            state = repo.get("connectionState") or {}
            if state.get("status") == "Successful":
                ok(f"Argo CD can read the CD repo {cd_repo}")
            else:
                warn(f"Argo CD cannot read the CD repo {cd_repo}: {state.get('message') or state.get('status') or 'no answer'}.\n"
                     "  It reads the repo as its own copy of the GitHub App above (the Secret repo-secret in the "
                     "namespace argocd). If the App was just put right, run examples/k3s/setup.sh again: it puts "
                     "that copy in step with the secret store.")
        if status == 200 and not seen:
            warn(f"Argo CD does not know the CD repo {cd_repo} yet. The argo-cd component adds it on its first install.")
    finally:
        process.kill()


# --------------------------------------------------------------------------

def main(argv=None) -> int:
    parser = argparse.ArgumentParser(
        prog="check-cluster.py",
        description="Check that the GitHub App and the Argo CD sign-in a local k3s test cluster has stored still work.")
    parser.add_argument("--cd-repo", required=True, type=app_tools.parse_repo, metavar="OWNER/NAME", help="your CD repo")
    parser.add_argument("--cluster", default="k3s-local", help="the cluster's name (default: %(default)s)")
    parser.add_argument("--namespace", default="gom-local-secrets", type=app_tools.parse_namespace,
                        help="the secret store's namespace (default: %(default)s)")
    parser.add_argument("--kubeconfig", metavar="PATH", help="kubeconfig file to pass to kubectl")
    parser.add_argument("--only", choices=("app", "argocd", "runners"),
                        help="one of the two checks only; runners: no check, store the App for the deploy "
                             "runner set when it can register runners")
    parser.add_argument("--update-installation-id", action="store_true",
                        help="when the App was installed again, write its new installation id into the Secret")
    parser.add_argument("--sync-argocd-copy", action="store_true",
                        help="first put Argo CD's own copy of the App in step with the secret store, when the two differ")
    args = parser.parse_args(argv)
    try:
        tools = app_tools.find_tools()
        kubectl = [tools["kubectl"]]
        if args.kubeconfig:
            kubectl += ["--kubeconfig", args.kubeconfig]
        if args.only == "runners":
            sync_runners_copy(kubectl, args.namespace, tools["openssl"], args.cluster)
            return 1 if problems else 0
        if args.only != "argocd":
            print("The GitHub App", flush=True)
            check_app(kubectl, args.namespace, args.cd_repo, tools["openssl"], args.update_installation_id)
        if args.only != "app":
            print("Argo CD", flush=True)
            if args.sync_argocd_copy and sync_argocd_copy(kubectl, args.namespace):
                time.sleep(3)  # Argo CD reads the Secret again by itself
            check_argocd(kubectl, args.namespace, args.cluster, args.cd_repo)
    except app_tools.NetworkError as err:
        # No answer from GitHub is not the App being wrong.
        warn(f"{err}. The GitHub App could not be checked.")
    except app_tools.Fail as err:
        problem(str(err))
    if problems:
        print(f"\n{len(problems)} problem(s). Nothing was changed.", flush=True)
        return 3 if reinstalled and len(problems) == 1 else 1
    print("\nNothing wrong was found." + (f" {len(warnings)} warning(s) above." if warnings else ""), flush=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
