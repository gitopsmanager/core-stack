#!/usr/bin/env python3
# Copyright (c) 2026 GitOps Manager, S.L.
# SPDX-License-Identifier: Apache-2.0
"""
Before install-core-stack.yml installs anything on a cluster whose stack file
has install_headlamp on (the default): is Headlamp's sign-in there?

Headlamp signs people in through Entra ID. Its component reads the sign-in's
settings from one document in the cloud's secret store, which the identity
bootstrap's create-headlamp-app writes:

    aws     /EKSManagerBootstrap/headlamp-oidc in Secrets Manager (SECRETS_REGION)
    azure   global-headlamp-oidc in the Key Vault (KEY_VAULT_NAME)
    gcp     gkemanager-global-headlamp-oidc in Secret Manager (GCP_SECRETS_PROJECT)
    local   the Secret global-headlamp-oidc in the cluster's own namespace
            gom-local-secrets (GOM_LOCAL_KUBECONFIG)

Without it Headlamp never becomes healthy, and the install fails on it after
everything else has installed. So:

    the document is there    exit 0
    it is not there          exit 1, saying the two ways on: run the identity
                             bootstrap, or set install_headlamp to false
    it cannot be told        exit 1: no right to look, a setting this needs
                             is empty, or the CLI failed. The identity the
                             install's jobs sign in to the secret store as
                             must be able to read this document's entry, as
                             it reads the patcher credential beside it; the
                             bootstraps' own runners can (AWS: the agent role
                             has DescribeSecret on
                             /EKSManagerBootstrap/headlamp-*)

Not checked when the stack file names a secret store of its own
(OIDC_SECRET_STORE): where that store keeps the document is not known here.

It asks only whether the document exists, and prints nothing of it.
Standard library only; uses the aws, az, gcloud and kubectl CLIs.
"""
import os
import subprocess
import sys

LOCAL_SECRETS_NAMESPACE = "gom-local-secrets"
# What each cloud's CLI says when the secret does not exist.
NOT_FOUND = {"aws": "ResourceNotFoundException", "azure": "SecretNotFound", "gcp": "NOT_FOUND"}


# What the identity that asks must be allowed, in each cloud's own words.
NEEDS = {
    "aws": "secretsmanager:DescribeSecret on the secret",
    "azure": "get on the Key Vault's secrets (Key Vault Secrets User)",
    "gcp": "secretmanager.secrets.get on the secret (Secret Manager Viewer)",
    "local": "get on Secrets in that namespace",
}


def lookup(env):
    """(the command that asks whether the document exists, where it is in
    words), or (None, why it cannot be asked)."""
    cloud = env.get("CLOUD", "")
    if cloud == "aws":
        region = env.get("SECRETS_REGION") or env.get("AWS_REGION_INPUT") or ""
        if not region:
            return None, "neither secrets_region nor aws_region is set"
        return (["aws", "secretsmanager", "describe-secret", "--secret-id", "/EKSManagerBootstrap/headlamp-oidc",
                 "--region", region, "--query", "Name", "--output", "text"],
                f"/EKSManagerBootstrap/headlamp-oidc in Secrets Manager ({region})")
    if cloud == "azure":
        vault = env.get("KEY_VAULT_NAME", "")
        if not vault:
            return None, "key_vault_name is not set"
        return (["az", "keyvault", "secret", "show", "--vault-name", vault, "--name", "global-headlamp-oidc",
                 "--query", "name", "--output", "tsv"],
                f"global-headlamp-oidc in Key Vault {vault}")
    if cloud == "gcp":
        project = env.get("GCP_SECRETS_PROJECT") or env.get("GCP_PROJECT") or ""
        if not project:
            return None, "neither gcp_secrets_project nor gcp_project is set"
        return (["gcloud", "secrets", "describe", "gkemanager-global-headlamp-oidc", f"--project={project}",
                 "--format=value(name)"],
                f"gkemanager-global-headlamp-oidc in Secret Manager ({project})")
    if cloud == "local":
        kubeconfig = env.get("GOM_LOCAL_KUBECONFIG", "")
        if not kubeconfig:
            return None, "GOM_LOCAL_KUBECONFIG is not set on the runner"
        return (["kubectl", "--kubeconfig", kubeconfig, "-n", LOCAL_SECRETS_NAMESPACE, "get", "secret",
                 "global-headlamp-oidc", "--ignore-not-found", "-o", "name"],
                f"the Secret global-headlamp-oidc in {LOCAL_SECRETS_NAMESPACE}")
    return None, f"cloud must be aws, azure, gcp or local, got {cloud!r}"


def verdict(cloud, returncode, stdout, stderr):
    """found, missing, or unknown (the question could not be answered)."""
    if cloud == "local":
        # --ignore-not-found: no error and no output when it is not there.
        if returncode != 0:
            return "unknown"
        return "found" if stdout.strip() else "missing"
    if returncode == 0:
        return "found"
    return "missing" if NOT_FOUND[cloud] in (stderr or "") else "unknown"


def check(env, run):
    """(exit code, the lines to print). `run` runs a command and returns
    (returncode, stdout, stderr)."""
    if env.get("OIDC_SECRET_STORE"):
        return 0, [f"::notice::Headlamp's sign-in is read through the secret store {env['OIDC_SECRET_STORE']} "
                   "(oidc_secret_store), so it is not looked for here."]
    cmd, where = lookup(env)
    turn_off = (f"Or set \"install_headlamp\": false in stacks/{env.get('CLUSTER') or '<cluster>'}.json. "
                "Nothing was installed.")
    if cmd is None:
        return 1, [f"::error::install_headlamp is on, and Headlamp's sign-in could not be looked for: {where}. "
                   f"{turn_off}"]
    try:
        returncode, stdout, stderr = run(cmd)
    except OSError as e:
        returncode, stdout, stderr = 1, "", str(e)
    got = verdict(env["CLOUD"], returncode, stdout, stderr)
    if got == "found":
        return 0, [f"Headlamp's sign-in is there: {where}."]
    if got == "missing":
        return 1, [f"::error::install_headlamp is on, and Headlamp's sign-in is not there: {where} does not exist. "
                   "Headlamp signs people in through Entra ID and cannot start without it. Either run the "
                   "identity bootstrap's create-headlamp-app for this cloud, which writes it, or set "
                   f"\"install_headlamp\": false in stacks/{env.get('CLUSTER') or '<cluster>'}.json. "
                   "Nothing was installed."]
    last = (stderr or "").strip().splitlines()[-1:] or ["no error text"]
    return 1, [f"::error::install_headlamp is on, and it could not be told whether Headlamp's sign-in is there "
               f"({where}): {last[0]} The identity this job signs in to the secret store as must be able to "
               f"read that entry ({NEEDS[env['CLOUD']]}). {turn_off}"]


def _run(cmd):
    r = subprocess.run(cmd, capture_output=True, text=True)
    return r.returncode, r.stdout, r.stderr


def main():
    code, lines = check(os.environ, _run)
    print("\n".join(lines))
    sys.exit(code)


if __name__ == "__main__":
    main()
