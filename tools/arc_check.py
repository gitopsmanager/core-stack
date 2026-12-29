#!/usr/bin/env python3
# Copyright (c) 2026 GitOps Manager, S.L.
# SPDX-License-Identifier: Apache-2.0
"""
Before install-core-stack.yml installs anything on a cluster whose stack file
has install_arc on (the default): is the GitHub App the runners register with
there?

install_arc installs the GitHub Actions runner controller and, for the stack
file's github_org, one deploy runner set. A runner set registers on the
organisation as a GitHub App, which its component reads from one document in
the cloud's secret store:

    aws     /EKSManager/global-arc-global-arc-runner-<org> in Secrets Manager
            (SECRETS_REGION)
    azure   global-arc-global-arc-runner-<org> in the Key Vault (KEY_VAULT_NAME)
    gcp     gkemanager-global-arc-global-arc-runner-<org> in Secret Manager
            (GCP_SECRETS_PROJECT); gkemanager-bootstrap's create-apps.sh
            stores its runner App there
    local   the Secret global-arc-global-arc-runner-<org> in the cluster's own
            namespace gom-local-secrets (GOM_LOCAL_KUBECONFIG)

Without it the runner set never becomes healthy, and the install fails on it
after the controller and everything before it have installed, and before the
example app. So:

    the document is there    exit 0
    it is not there          exit 1, saying the ways on: store an App there
                             (on Google Cloud the bootstrap does it), or set
                             install_arc to false
    it cannot be told        exit 1: no right to look, a setting this needs
                             is empty, or the CLI failed

A cluster whose client values name another key (githubAppSecret.remoteKey in
components/arc-runner-sets) is not known here: the default key is looked for.

The build runner set, which builds container images on the cluster, is the
subscription's and is not part of this.

It asks only whether the document exists, and prints nothing of it.
Standard library only; uses the aws, az, gcloud and kubectl CLIs.
"""
import os
import re
import sys

from headlamp_check import LOCAL_SECRETS_NAMESPACE, NEEDS, _run, verdict

PREFIX = "global-arc-global-arc-runner-"


def lookup(env):
    """(the command that asks whether the document exists, where it is in
    words), or (None, why it cannot be asked)."""
    cloud = env.get("CLOUD", "")
    # As arc-runner-sets.yml reads it (tools/arc_instances.py): lower case,
    # since the name also makes a namespace and a Secret.
    org = env.get("GITHUB_ORG", "").strip().lower()
    if not org:
        return None, "github_org is not set"
    if not re.fullmatch(r"[a-z0-9]([a-z0-9-]{0,37}[a-z0-9])?", org):
        return None, f"github_org is not an organisation's name: {org!r}"
    name = PREFIX + org
    if cloud == "aws":
        region = env.get("SECRETS_REGION") or env.get("AWS_REGION_INPUT") or ""
        if not region:
            return None, "neither secrets_region nor aws_region is set"
        return (["aws", "secretsmanager", "describe-secret", "--secret-id", f"/EKSManager/{name}",
                 "--region", region, "--query", "Name", "--output", "text"],
                f"/EKSManager/{name} in Secrets Manager ({region})")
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
        return (["gcloud", "secrets", "describe", f"gkemanager-{name}", f"--project={project}",
                 "--format=value(name)"],
                f"gkemanager-{name} in Secret Manager ({project})")
    if cloud == "local":
        kubeconfig = env.get("GOM_LOCAL_KUBECONFIG", "")
        if not kubeconfig:
            return None, "GOM_LOCAL_KUBECONFIG is not set on the runner"
        return (["kubectl", "--kubeconfig", kubeconfig, "-n", LOCAL_SECRETS_NAMESPACE, "get", "secret",
                 name, "--ignore-not-found", "-o", "name"],
                f"the Secret {name} in {LOCAL_SECRETS_NAMESPACE}")
    return None, f"cloud must be aws, azure, gcp or local, got {cloud!r}"


def bootstrap_way(env):
    """The bootstrap step that stores the App, where there is one."""
    if env.get("CLOUD") == "local":
        return ("On a local test cluster, examples/k3s/setup.sh stores the App it makes there when the App "
                "belongs to an organisation and may register runners; for an App made before it asked for "
                "that, run: bash examples/k3s/setup.sh --replace-app. ")
    if env.get("CLOUD") != "gcp":
        return ""
    project = env.get("GCP_SECRETS_PROJECT") or env.get("GCP_PROJECT") or "<shared services project>"
    return ("On Google Cloud, gkemanager-bootstrap's create-apps.sh stores its runner App there; for Apps "
            f"made before it did, run: bash scripts/create-apps.sh --org {env.get('GITHUB_ORG')} "
            f"--project {project} --arc-secret-only. ")


def check(env, run):
    """(exit code, the lines to print). `run` runs a command and returns
    (returncode, stdout, stderr)."""
    cmd, where = lookup(env)
    turn_off = (f"Or set \"install_arc\": false in stacks/{env.get('CLUSTER') or '<cluster>'}.json, which leaves "
                "out the runner controller and the runners. Nothing was installed.")
    if cmd is None:
        return 1, [f"::error::install_arc is on, and the runners' GitHub App could not be looked for: {where}. "
                   f"{turn_off}"]
    try:
        returncode, stdout, stderr = run(cmd)
    except OSError as e:
        returncode, stdout, stderr = 1, "", str(e)
    got = verdict(env["CLOUD"], returncode, stdout, stderr)
    if got == "found":
        return 0, [f"The runners' GitHub App is there: {where}."]
    if got == "missing":
        return 1, [f"::error::install_arc is on, and the runners' GitHub App is not there: {where} does not "
                   f"exist. The deploy runner set registers on the organisation {env.get('GITHUB_ORG')} as that "
                   f"App and cannot start without it. {bootstrap_way(env)}"
                   "Anywhere, create a GitHub App of your own and store it under that name (stacks/README.md, "
                   "\"Runners\"); GitOps Manager's SaaS product creates and stores it for you. "
                   f"{turn_off}"]
    last = (stderr or "").strip().splitlines()[-1:] or ["no error text"]
    return 1, [f"::error::install_arc is on, and it could not be told whether the runners' GitHub App is there "
               f"({where}): {last[0]} The identity this job signs in to the secret store as must be able to "
               f"read that entry ({NEEDS[env['CLOUD']]}). {turn_off}"]


def main():
    code, lines = check(os.environ, _run)
    print("\n".join(lines))
    sys.exit(code)


if __name__ == "__main__":
    main()
