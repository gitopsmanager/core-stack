#!/usr/bin/env python3
# Copyright (c) 2026 GitOps Manager, S.L.
# SPDX-License-Identifier: Apache-2.0
"""
For install-core-stack.yml's example app: the authority that signed the
zone's certificate, so the deploy can check Argo CD's certificate against it.

The deploy signs in to Argo CD over HTTPS, at the cluster's own address in
the zone. A certificate from a public authority (Let's Encrypt) is checked
against the runner's trusted list and needs nothing from here. A self-signed
certificate, or one from a private authority, is on nobody's trusted list:
the deploy then has to be given the authority's certificate, or it refuses
the connection (curl exit code 60). That certificate is already stored, as
`ca.crt` beside `tls.crt` and `tls.key` in the zone's certificate document:

    aws     /EKSManagerZones/<zone_prefix>-dns-zone-certs in Secrets Manager
    azure   <zone_prefix>-dns-zone-certs in the Key Vault
    gcp     gkemanagerzones-<zone_prefix>-dns-zone-certs in Secret Manager
    local   the Secret <zone_prefix>-dns-zone-certs in gom-local-secrets

This reads the document and writes `ca.crt`, and nothing else of it, to the
step's output `ca`. The deploy uses it only when it signed what Argo CD
serves, and the runner's trusted list otherwise
(gitopsmanager/ArgoCD-Manage-Applications), so handing it over is safe with a
public certificate too. Checking is never switched off.

Nothing here stops the run. When the document cannot be read, or holds no
usable `ca.crt`, the output is empty, a line says why, and the deploy goes on
with the runner's trusted list, as it did before this existed.

The private key is in the same document. It is never printed and never
written anywhere, and a `ca.crt` that holds a private key is refused.
Standard library only; uses the aws, az, gcloud and kubectl CLIs.
"""
import base64
import json
import os
import re
import sys

from headlamp_check import LOCAL_SECRETS_NAMESPACE, _run

# What the identity that asks must be allowed, in each cloud's own words.
NEEDS = {
    "aws": "secretsmanager:GetSecretValue on the secret",
    "azure": "get on the Key Vault's secrets (Key Vault Secrets User)",
    "gcp": "secretmanager.versions.access on the secret (Secret Manager Secret Accessor)",
    "local": "get on Secrets in that namespace",
}


def lookup(env):
    """(the command that prints the document, where it is in words), or
    (None, why it cannot be asked). On a local cluster the command prints
    ca.crt alone, base64, as the Secret holds it."""
    cloud = env.get("CLOUD", "")
    prefix = env.get("ZONE_PREFIX", "")
    if not prefix:
        return None, "zone_prefix is not set"
    if not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9._-]*", prefix):
        return None, f"zone_prefix is not a name: {prefix!r}"
    name = f"{prefix}-dns-zone-certs"
    if cloud == "aws":
        region = env.get("SECRETS_REGION") or env.get("AWS_REGION_INPUT") or ""
        if not region:
            return None, "neither secrets_region nor aws_region is set"
        return (["aws", "secretsmanager", "get-secret-value", "--secret-id", f"/EKSManagerZones/{name}",
                 "--region", region, "--query", "SecretString", "--output", "text"],
                f"/EKSManagerZones/{name} in Secrets Manager ({region})")
    if cloud == "azure":
        vault = env.get("KEY_VAULT_NAME", "")
        if not vault:
            return None, "key_vault_name is not set"
        return (["az", "keyvault", "secret", "show", "--vault-name", vault, "--name", name,
                 "--query", "value", "--output", "tsv"],
                f"{name} in Key Vault {vault}")
    if cloud == "gcp":
        project = env.get("GCP_SECRETS_PROJECT") or env.get("GCP_PROJECT") or ""
        if not project:
            return None, "neither gcp_secrets_project nor gcp_project is set"
        return (["gcloud", "secrets", "versions", "access", "latest", f"--secret=gkemanagerzones-{name}",
                 f"--project={project}"],
                f"gkemanagerzones-{name} in Secret Manager ({project})")
    if cloud == "local":
        kubeconfig = env.get("GOM_LOCAL_KUBECONFIG", "")
        if not kubeconfig:
            return None, "GOM_LOCAL_KUBECONFIG is not set on the runner"
        return (["kubectl", "--kubeconfig", kubeconfig, "-n", LOCAL_SECRETS_NAMESPACE, "get", "secret",
                 name, "--ignore-not-found", "-o", r"jsonpath={.data.ca\.crt}"],
                f"the Secret {name} in {LOCAL_SECRETS_NAMESPACE}")
    return None, f"cloud must be aws, azure, gcp or local, got {cloud!r}"


def ca_of(cloud, stdout):
    """(ca.crt as PEM text, None), or (None, why there is none)."""
    text = (stdout or "").strip()
    if not text:
        return None, "it is empty, or has no ca.crt"
    if cloud == "local":
        try:
            pem = base64.b64decode(text, validate=True).decode("utf-8")
        except (ValueError, UnicodeDecodeError):
            return None, "its ca.crt is not base64 text"
    else:
        try:
            doc = json.loads(text)
        except ValueError:
            return None, "it is not one JSON object"
        if not isinstance(doc, dict):
            return None, "it is not one JSON object"
        pem = doc.get("ca.crt")
        if not isinstance(pem, str) or not pem.strip():
            return None, "it has no ca.crt"
    pem = pem.replace("\r\n", "\n").strip()
    if "PRIVATE KEY" in pem:
        return None, "its ca.crt holds a private key; only the authority's certificate belongs there"
    if "-----BEGIN CERTIFICATE-----" not in pem or "-----END CERTIFICATE-----" not in pem:
        return None, "its ca.crt is not a PEM certificate"
    return pem, None


def find(env, run):
    """(ca.crt or "", the lines to print). `run` runs a command and returns
    (returncode, stdout, stderr). Nothing of the document is in the lines."""
    going_on = ("The example app's deploy goes on with the runner's own trusted authorities: that is right for "
                "a certificate from a public authority, and fails at Argo CD's sign-in for a self-signed one.")
    cmd, where = lookup(env)
    if cmd is None:
        return "", [f"::notice::The certificate's authority was not looked for: {where}. {going_on}"]
    try:
        returncode, stdout, stderr = run(cmd)
    except OSError as e:
        returncode, stdout, stderr = 1, "", str(e)
    if returncode != 0:
        last = (stderr or "").strip().splitlines()[-1:] or ["no error text"]
        return "", [f"::notice::The certificate's authority could not be read ({where}): {last[0]} To have it "
                    f"read, the identity this job signs in to the secret store as needs "
                    f"{NEEDS[env['CLOUD']]}. {going_on}"]
    pem, why = ca_of(env["CLOUD"], stdout)
    if pem is None:
        return "", [f"::notice::No authority's certificate was taken from {where}: {why}. {going_on}"]
    count = pem.count("-----BEGIN CERTIFICATE-----")
    return pem, [f"The certificate's authority was read from {where} (ca.crt, {count} certificate"
                 f"{'' if count == 1 else 's'}). The example app's deploy checks Argo CD's certificate against "
                 "it, and against the runner's own trusted authorities."]


def write_output(path, name, value):
    """A step output that may span lines, in GitHub's own form."""
    marker = "GOM_ZONE_CA_END"
    while marker in value:
        marker += "_"
    with open(path, "a", encoding="utf-8", newline="\n") as f:
        f.write(f"{name}<<{marker}\n{value}\n{marker}\n")


def main():
    pem, lines = find(os.environ, _run)
    print("\n".join(lines))
    out = os.environ.get("GITHUB_OUTPUT")
    if out:
        write_output(out, "ca", pem)
    sys.exit(0)


if __name__ == "__main__":
    main()
