#!/usr/bin/env python3
# Copyright (c) 2026 GitOps Manager, S.L.
# SPDX-License-Identifier: Apache-2.0
"""
Before install-core-stack.yml installs anything: is the zone's certificate in
the secret store?

Traefik and every web UI (Argo CD's is the first) serve the cluster's DNS zone
with one wildcard certificate, which each component reads from one document
in the cloud's secret store:

    aws     /EKSManagerZones/<zone_prefix>-dns-zone-certs in Secrets Manager
            (SECRETS_REGION)
    azure   <zone_prefix>-dns-zone-certs in the Key Vault (KEY_VAULT_NAME)
    gcp     gkemanagerzones-<zone_prefix>-dns-zone-certs in Secret Manager (GCP_SECRETS_PROJECT)
    local   the Secret <zone_prefix>-dns-zone-certs in the cluster's own
            namespace gom-local-secrets (GOM_LOCAL_KUBECONFIG)

The bootstraps' Let's Encrypt jobs write it, and those jobs are optional.
Without the document the install fails at argo-cd, ten minutes in, on a sync
that never finishes. So:

    the document is there    exit 0
    it is not there          exit 1, saying the two ways on: run the
                             bootstrap's Let's Encrypt job for the
                             environment, or store a certificate of your own
    it cannot be told        exit 0, with a warning. Unlike the checks for
                             Headlamp's sign-in and the runners' App, this one
                             runs on every install and cannot be switched off,
                             so an identity that may not look at the entry
                             must not stop an install that would have worked

A cluster whose client values name another key (zoneCert.remoteKey) is not
known here: the default key is looked for.

It asks only whether the document exists, and prints nothing of it.
Standard library only; uses the aws, az, gcloud and kubectl CLIs.
"""
import os
import re
import sys

from headlamp_check import LOCAL_SECRETS_NAMESPACE, NEEDS, _run, verdict


def lookup(env):
    """(the command that asks whether the document exists, where it is in
    words), or (None, why it cannot be asked)."""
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
        return (["aws", "secretsmanager", "describe-secret", "--secret-id", f"/EKSManagerZones/{name}",
                 "--region", region, "--query", "Name", "--output", "text"],
                f"/EKSManagerZones/{name} in Secrets Manager ({region})")
    if cloud == "azure":
        vault = env.get("KEY_VAULT_NAME", "")
        if not vault:
            return None, "key_vault_name is not set"
        return (["az", "keyvault", "secret", "show", "--vault-name", vault, "--name", name,
                 "--query", "name", "--output", "tsv"],
                f"{name} in Key Vault {vault}")
    if cloud == "gcp":
        project = env.get("GCP_SECRETS_PROJECT") or env.get("GCP_PROJECT") or ""
        if not project:
            return None, "neither gcp_secrets_project nor gcp_project is set"
        return (["gcloud", "secrets", "describe", f"gkemanagerzones-{name}", f"--project={project}",
                 "--format=value(name)"],
                f"gkemanagerzones-{name} in Secret Manager ({project})")
    if cloud == "local":
        kubeconfig = env.get("GOM_LOCAL_KUBECONFIG", "")
        if not kubeconfig:
            return None, "GOM_LOCAL_KUBECONFIG is not set on the runner"
        return (["kubectl", "--kubeconfig", kubeconfig, "-n", LOCAL_SECRETS_NAMESPACE, "get", "secret",
                 name, "--ignore-not-found", "-o", "name"],
                f"the Secret {name} in {LOCAL_SECRETS_NAMESPACE}")
    return None, f"cloud must be aws, azure, gcp or local, got {cloud!r}"


def ways_on(env):
    if env.get("CLOUD") == "local":
        return "Run examples/k3s/setup.sh: it makes the certificate and stores it."
    return ("Run the bootstrap's Let's Encrypt job for this environment, or store a certificate of your own "
            "under that name: one JSON object with the PEM texts tls.crt (the full chain), tls.key and ca.crt.")


def check(env, run):
    """(exit code, the lines to print). `run` runs a command and returns
    (returncode, stdout, stderr)."""
    cmd, where = lookup(env)
    if cmd is None:
        return 0, [f"::warning::The zone's certificate could not be looked for: {where}. The install goes on; "
                   "it stops at argo-cd if the certificate is not in the secret store."]
    try:
        returncode, stdout, stderr = run(cmd)
    except OSError as e:
        returncode, stdout, stderr = 1, "", str(e)
    got = verdict(env["CLOUD"], returncode, stdout, stderr)
    if got == "found":
        return 0, [f"The zone's certificate is there: {where}."]
    if got == "missing":
        return 1, [f"::error::The zone's certificate is not there: {where} does not exist. Traefik and every web "
                   f"UI serve the zone with it, and the install cannot finish without it. {ways_on(env)} "
                   "Nothing was installed."]
    last = (stderr or "").strip().splitlines()[-1:] or ["no error text"]
    return 0, [f"::warning::It could not be told whether the zone's certificate is there ({where}): {last[0]} "
               f"To have this checked, the identity this job signs in to the secret store as must be able to "
               f"read that entry ({NEEDS[env['CLOUD']]}). The install goes on; it stops at argo-cd if the "
               "certificate is not in the secret store."]


def main():
    code, lines = check(os.environ, _run)
    print("\n".join(lines))
    sys.exit(code)


if __name__ == "__main__":
    main()
