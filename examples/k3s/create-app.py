# Copyright (c) 2026 GitOps Manager, S.L.
# SPDX-License-Identifier: Apache-2.0
"""Create the GitHub App a local k3s test cluster needs, and store it.

The core-stack workflows write to your CD repo as a GitHub App, never with a
token. To try the stack on a local k3s cluster you need an App of your own.
This script makes one and puts it where the stack expects to find it:

  It first tells you what the two browser steps below will ask, including the
  repo to pick, and waits for you to press Enter. Then:

  1. It opens your browser on a GitHub page that asks you to confirm a new
     private App (contents: write, pull requests: write, metadata: read,
     no webhook). The App settings come from app-manifest.json beside this
     script.
  2. It opens a second GitHub page where you install the App on your CD
     repo, and waits until GitHub shows the App can see it. The App is not
     installed on your copy of the core-stack repo: the workflows there read
     their own repo with the token GitHub gives every run, and use the App
     only to write the CD repo.
  3. It stores the App in two places:
       - the Kubernetes Secret "global-cd-repo-secret" in the k3s cluster
         (App id, installation id, private key, CD repo URL),
       - the Actions secret CD_APP_PRIVATE_KEY_LOCAL on your core-stack repo
         (the private key).
     It then prints the two lines to put in the cluster's stack file: the
     App's client ID, and the name of that secret.

It never touches CD_APP_PRIVATE_KEY or CD_APP_CLIENT_ID, the names a real
cluster's App uses, so a repo that also installs real clusters keeps working.

The private key is never printed and never written to a file that outlives
the run. It is held in memory, sent to kubectl and gh on standard input, and
kept in one temporary file (readable only by you) while openssl signs with
it; that file is deleted before the script ends.

What you need installed
  - Python 3.11 or newer (standard library only, nothing to pip install)
  - kubectl, pointing at the k3s cluster (or pass --kubeconfig)
  - gh, the GitHub CLI, already signed in (gh auth login)
  - openssl (it ships with Git for Windows; the script also looks beside git)

Limits
  - It only works against a local k3s TEST cluster. It checks the cluster
    version and stops if the cluster is not k3s.
  - The App is private, and GitHub only lets a private App be installed on
    the account that owns it. So the CD repo must belong to that account:
    your own, or the organization given with --org.
  - Corporate networks that inspect HTTPS traffic are not supported.
  - It never replaces an existing Secret or Actions secret unless you pass
    --replace.

Examples
  python create-app.py --core-stack-repo client/client-core-stack --cd-repo client/client-cd
  python create-app.py --core-stack-repo client/client-core-stack --cd-repo client/client-cd --org client
"""

from __future__ import annotations

import argparse
import base64
import html
import http.server
import json
import os
import re
import secrets
import shutil
import ssl
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request
import webbrowser
from pathlib import Path

API = "https://api.github.com"
USER_AGENT = "core-stack-k3s-create-app"
SECRET_NAME = "global-cd-repo-secret"
# Not CD_APP_PRIVATE_KEY, which a real cluster's App uses: the stack file's
# cd_app_key_secret names this one for the local cluster.
ACTIONS_SECRET_NAME = "CD_APP_PRIVATE_KEY_LOCAL"
MANIFEST_FILE = "app-manifest.json"
APP_NAME_MAX = 34  # GitHub's limit for an App name
HTTP_TIMEOUT = 30  # seconds, every network call
POLL_SECONDS = 5

EXAMPLES = """examples:
  python create-app.py --core-stack-repo client/client-core-stack --cd-repo client/client-cd
  python create-app.py --core-stack-repo client/client-core-stack --cd-repo client/client-cd --org client
  python create-app.py --core-stack-repo client/client-core-stack --cd-repo client/client-cd --replace

Only for a local k3s test cluster. Needs kubectl, gh (signed in) and openssl.
Corporate networks that inspect HTTPS traffic are not supported.
"""


class Fail(Exception):
    """An error to show the person, without a traceback."""


def say(text: str = "") -> None:
    print(text, flush=True)


# --------------------------------------------------------------------------
# Pure helpers (no network, no programs)
# --------------------------------------------------------------------------

def b64url(raw: bytes) -> str:
    return base64.urlsafe_b64encode(raw).rstrip(b"=").decode("ascii")


def b64text(value: str) -> str:
    return base64.b64encode(value.encode("utf-8")).decode("ascii")


def parse_repo(value: str) -> str:
    """argparse type for owner/name."""
    if not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9-]*/[A-Za-z0-9._-]+", value):
        raise argparse.ArgumentTypeError(
            f"'{value}' is not a repo in the form owner/name")
    return value


def parse_org(value: str) -> str:
    if not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9-]*", value):
        raise argparse.ArgumentTypeError(
            f"'{value}' is not an organization name")
    return value


def parse_namespace(value: str) -> str:
    if not re.fullmatch(r"[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?", value):
        raise argparse.ArgumentTypeError(
            f"'{value}' is not a valid Kubernetes namespace name")
    return value


def default_app_name(owner: str) -> str:
    """core-stack-k3s-<owner>, cut to the length GitHub allows."""
    return f"core-stack-k3s-{owner}"[:APP_NAME_MAX].rstrip("-")


def new_app_url(org: str | None, state: str) -> str:
    query = urllib.parse.urlencode({"state": state})
    if org:
        return (f"https://github.com/organizations/"
                f"{urllib.parse.quote(org, safe='')}/settings/apps/new?{query}")
    return f"https://github.com/settings/apps/new?{query}"


def app_settings_url(org: str | None, slug: str) -> str:
    if org:
        return f"https://github.com/organizations/{org}/settings/apps/{slug}"
    return f"https://github.com/settings/apps/{slug}"


def build_manifest(template: dict, name: str, redirect_url: str) -> dict:
    """The template with name and redirect_url filled in.

    There is deliberately no hook_attributes block: the App has no webhook.
    If GitHub ever refuses a manifest without one, add
    "hook_attributes": {"url": "https://example.com/unused", "active": false}
    to app-manifest.json.
    """
    manifest = dict(template)
    manifest["name"] = name
    manifest["redirect_url"] = redirect_url
    return manifest


def build_start_page(manifest: dict, post_url: str) -> str:
    """A page that at once POSTs the manifest to GitHub."""
    manifest_json = json.dumps(manifest, separators=(",", ":"))
    return f"""<!doctype html>
<html lang="en">
<head><meta charset="utf-8"><title>Create the GitHub App</title></head>
<body>
<p>Sending you to GitHub to create the App ...</p>
<form id="f" method="post" action="{html.escape(post_url, quote=True)}">
<input type="hidden" name="manifest" value="{html.escape(manifest_json, quote=True)}">
<noscript><button type="submit">Continue to GitHub</button></noscript>
</form>
<script>document.getElementById("f").submit();</script>
</body>
</html>
"""


def build_message_page(title: str, text: str) -> str:
    return f"""<!doctype html>
<html lang="en">
<head><meta charset="utf-8"><title>{html.escape(title)}</title></head>
<body><h3>{html.escape(title)}</h3><p>{html.escape(text)}</p></body>
</html>
"""


def build_jwt(client_id: str, sign, now: int | None = None) -> str:
    """A GitHub App JWT (RS256). sign(bytes) -> signature bytes."""
    now = int(time.time()) if now is None else now
    header = {"alg": "RS256", "typ": "JWT"}
    payload = {"iat": now - 60, "exp": now + 540, "iss": client_id}
    signing_input = (
        b64url(json.dumps(header, separators=(",", ":")).encode("utf-8"))
        + "."
        + b64url(json.dumps(payload, separators=(",", ":")).encode("utf-8"))
    )
    signature = sign(signing_input.encode("ascii"))
    return signing_input + "." + b64url(signature)


def build_secret_manifest(namespace: str, app_id, installation_id,
                          pem: str, cd_repo: str) -> dict:
    """The Kubernetes Secret the charts read.

    Each key is literally "data.<name>" and each value is the base64 TEXT of
    the real value, because the charts read it with `property: data.<name>`
    and `decodingStrategy: Base64`. stringData holds that base64 text as is;
    the API server base64-encodes it once more for storage.
    """
    return {
        "apiVersion": "v1",
        "kind": "Secret",
        "type": "Opaque",
        "metadata": {"name": SECRET_NAME, "namespace": namespace},
        "stringData": {
            "data.githubAppID": b64text(str(app_id)),
            "data.githubAppInstallationID": b64text(str(installation_id)),
            "data.githubAppPrivateKey": b64text(pem),
            "data.url": b64text(f"https://github.com/{cd_repo}.git"),
        },
    }


# --------------------------------------------------------------------------
# External programs
# --------------------------------------------------------------------------

def find_openssl() -> str | None:
    """openssl on PATH, or the one that ships beside git."""
    found = shutil.which("openssl")
    if found:
        return found
    git = shutil.which("git")
    if not git:
        return None
    exe = "openssl.exe" if os.name == "nt" else "openssl"
    starts = [Path(git).resolve().parent]
    try:
        out = subprocess.run([git, "--exec-path"], capture_output=True,
                             text=True, timeout=20)
        if out.returncode == 0 and out.stdout.strip():
            starts.append(Path(out.stdout.strip()))
    except (OSError, subprocess.SubprocessError):
        pass
    for start in starts:
        # git sits in <git root>/cmd, <git root>/bin or <git root>/mingw64/bin,
        # so the root is a few folders up.
        for root in [start, *list(start.parents)[:4]]:
            for sub in ("usr/bin", "mingw64/bin"):
                candidate = root / sub / exe
                if candidate.is_file():
                    return str(candidate)
    return None


def find_tools() -> dict:
    tools = {
        "kubectl": shutil.which("kubectl"),
        "gh": shutil.which("gh"),
        "openssl": find_openssl(),
    }
    hints = {
        "kubectl": "kubectl (the Kubernetes command line)",
        "gh": "gh (the GitHub CLI, https://cli.github.com)",
        "openssl": "openssl (ships with Git for Windows; looked on PATH and beside git)",
    }
    missing = [hints[name] for name, path in tools.items() if not path]
    if missing:
        raise Fail("these programs are needed and were not found:\n  - "
                   + "\n  - ".join(missing))
    return tools


def run(cmd: list, stdin: bytes | None = None, timeout: int = 60):
    """Run a program. Returns (exit code, stdout text, stderr text).

    Anything secret goes in `stdin`, never in `cmd`.
    """
    try:
        done = subprocess.run(
            cmd,
            input=stdin,
            stdin=None if stdin is not None else subprocess.DEVNULL,
            capture_output=True,
            timeout=timeout,
        )
    except subprocess.TimeoutExpired:
        raise Fail(f"'{Path(cmd[0]).name} {cmd[1]} ...' did not finish in "
                   f"{timeout} seconds") from None
    except OSError as err:
        raise Fail(f"could not run {cmd[0]}: {err}") from None
    return (done.returncode,
            done.stdout.decode("utf-8", "replace").strip(),
            done.stderr.decode("utf-8", "replace").strip())


def must(cmd: list, what: str, stdin: bytes | None = None,
         timeout: int = 60) -> str:
    code, out, err = run(cmd, stdin=stdin, timeout=timeout)
    if code != 0:
        raise Fail(f"{what} failed:\n  {err or out or f'exit code {code}'}")
    return out


# --------------------------------------------------------------------------
# GitHub over HTTPS
# --------------------------------------------------------------------------

def github(method: str, path: str, what: str, token: str | None = None):
    """Call api.github.com. Returns the decoded JSON body (None if empty).

    `what` describes the call in error messages, so that a URL holding a
    one-time code is never printed.
    """
    request = urllib.request.Request(API + path, method=method)
    request.add_header("Accept", "application/vnd.github+json")
    request.add_header("User-Agent", USER_AGENT)
    request.add_header("X-GitHub-Api-Version", "2022-11-28")
    if token:
        request.add_header("Authorization", f"Bearer {token}")
    if method == "POST":
        request.data = b""
    try:
        with urllib.request.urlopen(request, timeout=HTTP_TIMEOUT) as reply:
            body = reply.read()
    except urllib.error.HTTPError as err:
        detail = ""
        try:
            detail = json.loads(err.read().decode("utf-8", "replace")).get("message", "")
        except (ValueError, AttributeError, OSError):
            pass
        raise GitHubError(err.code, f"{what}: GitHub answered {err.code}"
                          + (f" ({detail})" if detail else "")) from None
    except urllib.error.URLError as err:
        if isinstance(err.reason, ssl.SSLCertVerificationError):
            raise Fail(
                f"{what}: the HTTPS certificate of api.github.com could not be "
                "verified. Networks that inspect HTTPS traffic are not "
                "supported by this script.") from None
        raise NetworkError(f"{what}: could not reach GitHub ({err.reason})") from None
    except (TimeoutError, OSError) as err:
        raise NetworkError(f"{what}: could not reach GitHub ({err})") from None
    if not body:
        return None
    try:
        return json.loads(body.decode("utf-8"))
    except ValueError:
        raise Fail(f"{what}: GitHub sent an answer that is not JSON") from None


class GitHubError(Fail):
    def __init__(self, status: int, message: str):
        super().__init__(message)
        self.status = status


class NetworkError(Fail):
    pass


def installation_sees(token: str, wanted: set) -> set:
    """Which of the wanted repos (lower case full names) this token can see."""
    seen: set = set()
    page = 1
    while True:
        data = github("GET", f"/installation/repositories?per_page=100&page={page}",
                      "listing the repos the App is installed on", token=token)
        repos = (data or {}).get("repositories") or []
        for repo in repos:
            name = str(repo.get("full_name", "")).lower()
            if name in wanted:
                seen.add(name)
        if seen == wanted or len(repos) < 100:
            return seen
        page += 1


def find_installation(jwt: str, wanted: set):
    """Look for an installation that sees every wanted repo.

    Returns (installation id or None, the wanted repos seen by the best
    installation so far).
    """
    best: set = set()
    page = 1
    while True:
        installations = github("GET", f"/app/installations?per_page=100&page={page}",
                               "listing the App's installations", token=jwt) or []
        for installation in installations:
            inst_id = installation.get("id")
            if installation.get("suspended_at") or inst_id is None:
                continue
            grant = github("POST", f"/app/installations/{inst_id}/access_tokens",
                           "getting an installation token", token=jwt) or {}
            token = grant.get("token")
            if not token:
                continue
            try:
                seen = installation_sees(token, wanted)
            finally:
                # The token was only needed to look; hand it back.
                try:
                    github("DELETE", "/installation/token",
                           "revoking the installation token", token=token)
                except Fail:
                    pass
            if seen == wanted:
                return inst_id, seen
            if len(seen) > len(best):
                best = seen
        if len(installations) < 100:
            return None, best
        page += 1


def wait_for_installation(openssl: str, client_id: str, pem: str,
                          repos: list, timeout_minutes: float) -> int:
    """Poll GitHub as the App until one installation sees every repo."""
    wanted = {repo.lower() for repo in repos}
    deadline = time.monotonic() + timeout_minutes * 60
    folder = tempfile.mkdtemp(prefix="create-app-")  # mode 0700
    keyfile = os.path.join(folder, "app.pem")
    try:
        # The key file exists only so openssl can sign with it.
        fd = os.open(keyfile, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
        with os.fdopen(fd, "wb") as handle:
            handle.write(pem.encode("utf-8"))

        def sign(data: bytes) -> bytes:
            try:
                done = subprocess.run(
                    [openssl, "dgst", "-sha256", "-sign", keyfile],
                    input=data, capture_output=True, timeout=30)
            except (OSError, subprocess.SubprocessError) as err:
                raise Fail(f"openssl could not sign: {err}") from None
            if done.returncode != 0 or not done.stdout:
                raise Fail("openssl could not sign with the App's key:\n  "
                           + done.stderr.decode("utf-8", "replace").strip())
            return done.stdout

        last_note = ""
        while True:
            note = f"waiting for the App to be installed on {' and '.join(repos)} ..."
            try:
                inst_id, seen = find_installation(build_jwt(client_id, sign), wanted)
                if inst_id is not None:
                    return int(inst_id)
                if seen:
                    missing = [r for r in repos if r.lower() not in seen]
                    note = (f"the App is installed, but not yet on "
                            f"{' or '.join(missing)}; waiting ...")
            except NetworkError as err:
                note = f"{err}; trying again ..."
            except GitHubError as err:
                if err.status == 401:
                    raise Fail(f"{err}\nGitHub refused the App's sign-in. Check "
                               "that this computer's clock is right.") from None
                if err.status not in (403, 404, 429) and err.status < 500:
                    raise
                note = f"{err}; trying again ..."
            if note != last_note:
                say(note)
                last_note = note
            if time.monotonic() >= deadline:
                raise Fail(
                    f"gave up after {timeout_minutes:g} minutes: the App is not "
                    f"installed on {' and '.join(repos)}.")
            time.sleep(POLL_SECONDS)
    finally:
        for remove, target in ((os.remove, keyfile), (os.rmdir, folder)):
            try:
                remove(target)
            except FileNotFoundError:
                pass
            except OSError as err:
                print(f"warning: could not delete {target}: {err}. "
                      "Delete it yourself.", file=sys.stderr)


# --------------------------------------------------------------------------
# The local listener for the App manifest flow
# --------------------------------------------------------------------------

class Listener(http.server.HTTPServer):
    start_page = ""
    state = ""
    code: str | None = None


class Handler(http.server.BaseHTTPRequestHandler):
    timeout = 10  # a stalled connection must not block the listener
    server: Listener

    def log_message(self, format, *args):  # noqa: A002 - keep the code out of logs
        pass

    def reply(self, status: int, page: str) -> None:
        body = page.encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self) -> None:  # noqa: N802 - name set by http.server
        url = urllib.parse.urlsplit(self.path)
        if url.path == "/":
            self.reply(200, self.server.start_page)
            return
        if url.path != "/callback":
            self.reply(404, build_message_page("Not found", "Nothing here."))
            return
        query = urllib.parse.parse_qs(url.query)
        state = (query.get("state") or [""])[0]
        code = (query.get("code") or [""])[0]
        if not secrets.compare_digest(state.encode(), self.server.state.encode()):
            self.reply(400, build_message_page(
                "Not accepted", "The state value does not match this run."))
            return
        if not re.fullmatch(r"[A-Za-z0-9_-]+", code):
            self.reply(400, build_message_page(
                "Not accepted", "GitHub sent no usable code."))
            return
        self.reply(200, build_message_page(
            "The App was created",
            "You can close this tab and go back to the terminal."))
        self.server.code = code


def create_app(template: dict, app_name: str, org: str | None,
               timeout_minutes: float) -> dict:
    """Run the manifest flow in the browser; return GitHub's App record."""
    state = secrets.token_urlsafe(32)
    server = Listener(("127.0.0.1", 0), Handler)
    try:
        port = server.server_address[1]
        local = f"http://127.0.0.1:{port}"
        manifest = build_manifest(template, app_name, f"{local}/callback")
        server.start_page = build_start_page(manifest, new_app_url(org, state))
        server.state = state
        server.timeout = 0.5

        say(f"Opening your browser to create the App '{app_name}'.")
        say(f"If it does not open, go to: {local}/")
        try:
            webbrowser.open(f"{local}/")
        except Exception:  # noqa: BLE001 - the URL is printed above
            pass

        deadline = time.monotonic() + timeout_minutes * 60
        while server.code is None:
            if time.monotonic() >= deadline:
                raise Fail(f"gave up after {timeout_minutes:g} minutes waiting "
                           "for you to create the App in the browser.")
            server.handle_request()
        code = server.code
    finally:
        server.server_close()  # the listener stops here, callback or not

    app = github("POST",
                 f"/app-manifests/{urllib.parse.quote(code, safe='')}/conversions",
                 "exchanging GitHub's code for the new App")
    for field in ("id", "slug", "client_id", "pem", "html_url"):
        if not (app or {}).get(field):
            raise Fail(f"GitHub's answer for the new App has no '{field}'.")
    return app


# --------------------------------------------------------------------------
# Steps
# --------------------------------------------------------------------------

def load_template() -> dict:
    path = Path(__file__).resolve().parent / MANIFEST_FILE
    try:
        template = json.loads(path.read_text(encoding="utf-8"))
    except FileNotFoundError:
        raise Fail(f"{MANIFEST_FILE} must sit beside this script ({path}).") from None
    except (OSError, ValueError) as err:
        raise Fail(f"could not read {path}: {err}") from None
    if not isinstance(template, dict):
        raise Fail(f"{path} must hold one JSON object.")
    return template


def preflight(kubectl: list, gh: str) -> str:
    """Check the cluster is k3s and gh is signed in. Returns the gh login."""
    code, out, err = run(kubectl + ["get", "--raw", "/version"], timeout=30)
    if code != 0:
        raise Fail("kubectl cannot reach the cluster:\n  "
                   + (err or out or f"exit code {code}"))
    if "+k3s" not in out:
        raise Fail("this script is only for a local k3s test cluster; the "
                   "cluster kubectl points at is not k3s.")

    code, out, err = run([gh, "auth", "status", "--hostname", "github.com"],
                         timeout=30)
    if code != 0:
        raise Fail("gh is not signed in to github.com. Run 'gh auth login' "
                   "first.\n  " + (err or out))
    return must([gh, "api", "user", "--jq", ".login"],
                "asking GitHub who is signed in to gh")


def canonical_repo(gh: str, repo: str) -> str:
    code, out, err = run([gh, "api", f"repos/{repo}", "--jq", ".full_name"])
    if code != 0 or "/" not in out:
        raise Fail(f"gh cannot see the repo {repo}:\n  "
                   + (err or out or f"exit code {code}"))
    return out


def check_owner(login: str, org: str | None, repos: list) -> str:
    """A private App can only be installed on the account that owns it."""
    account = org or login
    for repo in repos:
        owner = repo.split("/")[0]
        if owner.lower() == account.lower():
            continue
        if org:
            raise Fail(f"{repo} does not belong to the organization {org}. A "
                       "private App can only be installed on the account "
                       "that owns it.")
        raise Fail(
            f"{repo} belongs to '{owner}', but the App would be created under "
            f"your own account '{login}'. A private App can only be installed "
            f"on the account that owns it. If '{owner}' is an organization, "
            f"add --org {owner}.")
    return account


def check_nothing_exists(kubectl: list, gh: str, namespace: str,
                         repo: str, replace: bool) -> None:
    found = []

    out = must(kubectl + ["get", "secret", SECRET_NAME, "--namespace", namespace,
                          "--ignore-not-found", "--output", "name"],
               "looking for an existing Kubernetes Secret")
    if out:
        found.append(f"the Kubernetes Secret {SECRET_NAME} in namespace {namespace}")

    out = must([gh, "secret", "list", "--repo", repo, "--json", "name"],
               f"listing the Actions secrets of {repo}")
    if any(s.get("name", "").upper() == ACTIONS_SECRET_NAME for s in json.loads(out or "[]")):
        found.append(f"the Actions secret {ACTIONS_SECRET_NAME} on {repo}")

    if not found:
        return
    listing = "\n  - ".join(found)
    if replace:
        say(f"These already exist and will be replaced (--replace):\n  - {listing}")
        say()
        return
    raise Fail(f"these already exist:\n  - {listing}\n"
               "Nothing was changed. Run again with --replace to replace them.")


def store_in_cluster(kubectl: list, namespace: str, manifest: dict) -> None:
    out = must(kubectl + ["get", "namespace", namespace, "--ignore-not-found",
                          "--output", "name"],
               f"looking for the namespace {namespace}")
    if not out:
        must(kubectl + ["create", "namespace", namespace],
             f"creating the namespace {namespace}")
    # The manifest goes in on stdin so the key never shows on a command line.
    must(kubectl + ["apply", "-f", "-"],
         f"storing the Secret {SECRET_NAME}",
         stdin=json.dumps(manifest).encode("utf-8"))


def store_in_repo(gh: str, repo: str, pem: str) -> None:
    # No --body: gh reads the secret's value from stdin.
    must([gh, "secret", "set", ACTIONS_SECRET_NAME, "--repo", repo],
         f"setting the secret {ACTIONS_SECRET_NAME} on {repo}",
         stdin=pem.encode("utf-8"))


def parse_args(argv=None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        prog="create-app.py",
        description=(
            "Create a private GitHub App for a local k3s test cluster, wait "
            "for you to install it on your CD repo, and store it in the "
            "cluster and as an Actions secret on your core-stack repo."),
        epilog=EXAMPLES,
        formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--core-stack-repo", required=True, type=parse_repo,
                        metavar="OWNER/NAME",
                        help="your copy of the core-stack repo, where the "
                             "workflows run")
    parser.add_argument("--cd-repo", required=True, type=parse_repo,
                        metavar="OWNER/NAME", help="your CD repo")
    parser.add_argument("--org", type=parse_org, metavar="NAME",
                        help="create the App under this organization "
                             "(default: your own account)")
    parser.add_argument("--app-name", metavar="NAME",
                        help="name of the App (default: core-stack-k3s-<owner>)")
    parser.add_argument("--namespace", default="gom-local-secrets",
                        type=parse_namespace,
                        help="namespace for the Secret (default: %(default)s)")
    parser.add_argument("--kubeconfig", metavar="PATH",
                        help="kubeconfig file to pass to kubectl")
    parser.add_argument("--timeout-minutes", type=float, default=15,
                        metavar="N",
                        help="how long to wait for you in the browser, at "
                             "each of the two steps (default: 15)")
    parser.add_argument("--no-prompt", action="store_true",
                        help="do not wait for Enter before opening the "
                             "browser")
    parser.add_argument("--replace", action="store_true",
                        help="allow replacing a Secret or Actions secret "
                             "that already exists")
    args = parser.parse_args(argv)
    if args.timeout_minutes <= 0:
        parser.error("--timeout-minutes must be more than 0")
    if args.app_name is not None and not 1 <= len(args.app_name) <= APP_NAME_MAX:
        parser.error(f"--app-name must be 1 to {APP_NAME_MAX} characters")
    return args


def main(argv=None) -> int:
    args = parse_args(argv)
    created: dict = {}
    try:
        # 1. Preflight.
        tools = find_tools()
        template = load_template()
        gh = tools["gh"]
        kubectl = [tools["kubectl"]]
        if args.kubeconfig:
            kubectl += ["--kubeconfig", args.kubeconfig]
        login = preflight(kubectl, gh)
        core_repo = canonical_repo(gh, args.core_stack_repo)
        cd_repo = canonical_repo(gh, args.cd_repo)
        account = check_owner(login, args.org, [cd_repo])
        app_name = args.app_name or default_app_name(account)

        # 2. Never overwrite silently.
        check_nothing_exists(kubectl, gh, args.namespace, core_repo, args.replace)

        # 3. Say what the two browser steps will ask, before the browser hides
        # the terminal. This is the only pause; the two steps then follow
        # one after the other.
        # The CD repo only: nothing uses the App on the core-stack repo.
        repos = [cd_repo]
        tick = "tick only this one:"
        say("This takes two steps in your browser, one straight after the other.")
        say()
        say(f"  1. Create the App. GitHub shows '{app_name}' with its settings")
        say('     filled in. Click "Create GitHub App".')
        say('  2. Install the App. Choose "Only select repositories" and '
            + tick)
        for repo in repos:
            say(f"       - {repo}")
        say('     Then click "Install".')
        say()
        if not args.no_prompt:
            try:
                input("Press Enter to open the browser. ")
            except EOFError:
                say()  # no keyboard attached: carry on as --no-prompt would

        # 4. Create the App in the browser.
        app = create_app(template, app_name, args.org, args.timeout_minutes)
        created["url"] = app_settings_url(args.org, app["slug"])
        say(f"Created the App {app['slug']}.")

        # 5. Have it installed on the CD repo.
        install_url = f"https://github.com/apps/{app['slug']}/installations/new"
        say()
        say('Now install it: choose "Only select repositories" and ' + tick)
        for repo in repos:
            say(f"  - {repo}")
        say(f"If the browser does not open, go to: {install_url}")
        try:
            webbrowser.open(install_url)
        except Exception:  # noqa: BLE001 - the URL is printed above
            pass
        installation_id = wait_for_installation(
            tools["openssl"], app["client_id"], app["pem"], repos,
            args.timeout_minutes)
        say(f"The App is installed (installation {installation_id}).")

        # 6. Store it in the cluster.
        store_in_cluster(kubectl, args.namespace, build_secret_manifest(
            args.namespace, app["id"], installation_id, app["pem"], cd_repo))

        # 7. Store it on the core-stack repo.
        store_in_repo(gh, core_repo, app["pem"])
    except KeyboardInterrupt:
        print("\nStopped.", file=sys.stderr)
        leftover(created)
        return 130
    except Fail as err:
        print(f"error: {err}", file=sys.stderr)
        leftover(created)
        return 1

    # 8. Summary. The key is not shown.
    say()
    say("Done.")
    say(f"  App:              {app.get('name') or app_name}  {app['html_url']}")
    say(f"  Client ID:        {app['client_id']}")
    say(f"  Installation ID:  {installation_id}")
    say("Stored in:")
    say(f"  - Kubernetes Secret {SECRET_NAME} in namespace {args.namespace} "
        "(App id, installation id, private key, CD repo URL)")
    say(f"  - Actions secret {ACTIONS_SECRET_NAME} on {core_repo} (private key)")
    say("Put these two lines in the cluster's stack file:")
    say(f'  "cd_app_client_id": "{app["client_id"]}",')
    say(f'  "cd_app_key_secret": "{ACTIONS_SECRET_NAME}"')
    return 0


def leftover(created: dict) -> None:
    """After a failure, say what is left behind on GitHub."""
    if created.get("url"):
        print(
            "The App was already created on GitHub, and its private key was "
            "only held by this run, so it cannot be finished later.\n"
            f"Delete the App at {created['url']}/advanced and run the script "
            "again (with --replace if part of it was stored).",
            file=sys.stderr)


if __name__ == "__main__":
    if sys.version_info < (3, 11):
        sys.exit("error: this script needs Python 3.11 or newer.")
    sys.exit(main())
