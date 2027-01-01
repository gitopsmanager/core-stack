# Copyright (c) 2026 GitOps Manager, S.L.
# SPDX-License-Identifier: Apache-2.0
"""Resolve the settings for one core-stack install, for install-core-stack.yml.

core-stack.yml takes more inputs than a "Run workflow" button can (GitHub
allows 25), so the button names a cluster and the settings come from files.
Later layers win:

  1. core-stack.yml's own defaults
  2. the cluster's record from the create, when there is one
     (clusters/<cluster>.outputs.json in the bootstrap repo): on EKS its
     region, VPC, subnets and the load balancer controller's webhook CA; on
     GKE its project and location
  3. stacks/<cluster>.json in this repo: everything else (stacks/README.md)
  4. --config: a JSON object given to the run, e.g. by a caller

Refuses a key core-stack.yml doesn't take (a typo would otherwise be ignored),
a missing required value, and a value of the wrong type. Writes the result as
one JSON object: to GITHUB_OUTPUT as `config` in a workflow, else to stdout.

  python3 tools/resolve_stack.py --cluster use-dev-eks1 [--bootstrap-outputs F]
      [--config '{"install_eck": false}'] [--expect-cloud CLOUD]
      [--repo owner/name --ref SHA]
"""
import argparse
import json
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

# What the create records, and the input each becomes.
FROM_CREATE = {
    # EKS (eksmanager-bootstrap)
    "region": "aws_region",
    "vpc_id": "vpc_id",
    "subnet_ids": "nlb_subnets",
    "aws_lbc_webhook_ca_pem": "webhook_ca_bundle",
    # GKE (gkemanager-bootstrap)
    "project": "gcp_project",
    "location": "gcp_location",
    # AKS (aksmanager-bootstrap)
    "subscription_id": "azure_subscription_id",
    "resource_group": "azure_resource_group",
    "load_balancer_ip": "load_balancer_ip",
    "aso_client_id": "aso_client_id",
    # Any cloud: a create that makes no platform roles of its own (EKS, AKS):
    # the operator makes them (components/platform-identities).
    "platform_identities": "platform_identities",
}
REQUIRED = ["runs_on", "cloud", "environment", "cluster", "dns_zone", "zone_prefix", "cd_repo"]
# local: a local test cluster (k3s on the person's own PC, examples/k3s). It
# has no cloud: its jobs run on its own runner (gom-local), and the CD App is
# read from the cluster's own secret store, so no cd_app_client_id is asked.
# A cloud cluster may leave cd_app_client_id out too: with no App passed, a
# runner that says which cloud it is in (GOM_CLOUD) reads the App from that
# cloud's secret store, and a runner that does not fails with a message that
# says so (install-component.yml).
CLOUDS = ("aws", "azure", "gcp", "local")


def fail(msg):
    print(f"::error::{msg}" if os.environ.get("GITHUB_ACTIONS") else f"error: {msg}", file=sys.stderr)
    sys.exit(1)


def load(path, what):
    try:
        with open(path, encoding="utf-8") as f:
            v = json.load(f)
    except FileNotFoundError:
        fail(f"{what} not found: {path}")
    except json.JSONDecodeError as e:
        fail(f"{what} is not valid JSON ({path}): {e}")
    if not isinstance(v, dict):
        fail(f"{what} must be a JSON object: {path}")
    return v


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--cluster", required=True)
    p.add_argument("--stacks-dir", default=os.path.join(ROOT, "stacks"))
    p.add_argument("--inputs", default=os.path.join(ROOT, "tools", "core-stack-inputs.json"),
                   help="core-stack.yml's inputs")
    p.add_argument("--bootstrap-outputs", default="", help="clusters/<cluster>.outputs.json from the bootstrap repo")
    p.add_argument("--config", default="", help="a JSON object that overrides the files")
    p.add_argument("--expect-cloud", default="",
                   help="the cloud the run was started for (its first job is already on that cloud's runner); "
                        "empty or auto: whatever the stack file says")
    p.add_argument("--repo", default="", help="core_stack_repo (default: this repo, in a workflow)")
    p.add_argument("--ref", default="", help="core_stack_ref (default: this commit, in a workflow)")
    a = p.parse_args()

    spec = load(a.inputs, "core-stack.yml's inputs")
    # core-stack.yml's inputs, and the settings install-core-stack.yml reads
    # itself (which secret holds the CD App's key): one table to check against.
    inputs = {**spec["inputs"], **spec.get("settings", {})}

    # 1. defaults
    cfg = {}
    for k, v in inputs.items():
        d = v.get("default")
        # A number stays a number: a workflow input of type number refuses the
        # text "60" (the run then never starts its jobs, with no job to show why).
        if v["type"] == "number":
            cfg[k] = d
        else:
            cfg[k] = bool(d) if v["type"] == "boolean" else ("" if d is None else str(d))

    # 2. the create's record
    if a.bootstrap_outputs:
        rec = load(a.bootstrap_outputs, "The cluster's record")
        for src, dst in FROM_CREATE.items():
            v = rec.get(src)
            if v in (None, "", []):
                continue
            cfg[dst] = ",".join(v) if isinstance(v, list) else str(v)

    # 3. the stack file, 4. the override
    stack_path = os.path.join(a.stacks_dir, f"{a.cluster}.json")
    layers = [(load(stack_path, "Stack file"), stack_path)]
    if a.config.strip():
        try:
            over = json.loads(a.config)
        except json.JSONDecodeError as e:
            fail(f"--config is not valid JSON: {e}")
        if not isinstance(over, dict):
            fail("--config must be a JSON object")
        layers.append((over, "--config"))
    for layer, where in layers:
        for k, v in layer.items():
            if k.startswith("$") or k == "comment":
                continue
            if k not in inputs:
                fail(f"{where}: '{k}' is not a core-stack.yml input")
            if inputs[k]["type"] == "boolean":
                if not isinstance(v, bool):
                    fail(f"{where}: '{k}' must be true or false")
                cfg[k] = v
            elif inputs[k]["type"] == "number":
                if isinstance(v, bool) or not isinstance(v, (int, float)):
                    fail(f"{where}: '{k}' must be a number, without quotes")
                cfg[k] = v
            else:
                if isinstance(v, (dict, list, bool)) or v is None:
                    fail(f"{where}: '{k}' must be a string or a number")
                cfg[k] = str(v)

    # What the run itself decides.
    cfg["cluster"] = cfg.get("cluster") or a.cluster
    if cfg["cluster"] != a.cluster:
        fail(f"{stack_path}: 'cluster' is {cfg['cluster']!r}, not {a.cluster!r}")
    if a.expect_cloud not in ("", "auto") and cfg.get("cloud") != a.expect_cloud:
        fail(f"The run was started with cloud {a.expect_cloud!r}, but {stack_path} says "
             f"{cfg.get('cloud')!r}: start it again with the stack file's cloud (or auto)")
    # The runner's name is fixed by the cloud, and is not a setting: the
    # cloud's long-job runner (gom-aws-long, gom-azure-long, gom-gcp-long), or
    # gom-local, the one runner of a local test cluster. A file that still
    # names it is accepted; one that names another is refused.
    if cfg.get("cloud") in CLOUDS:
        fixed = "gom-local" if cfg["cloud"] == "local" else f"gom-{cfg['cloud']}-long"
        if cfg.get("runs_on") not in (None, "", fixed):
            fail(f"'runs_on' is {cfg['runs_on']!r}, but the runner's name is fixed ({fixed}) and is no longer "
                 f"a setting: remove the key from {stack_path} (and from the run's config)")
        cfg["runs_on"] = fixed
    repo = a.repo or os.environ.get("GITHUB_REPOSITORY", "")
    ref = a.ref or os.environ.get("GITHUB_SHA", "")
    if repo:
        cfg["core_stack_repo"] = repo
    if ref:
        cfg["core_stack_ref"] = ref

    if cfg.get("cloud") not in CLOUDS:
        fail(f"'cloud' must be one of {', '.join(CLOUDS)}; got {cfg.get('cloud')!r}")
    missing = [k for k in REQUIRED + ["core_stack_repo", "core_stack_ref"] if not cfg.get(k)]
    if missing:
        fail(f"missing: {', '.join(missing)} (set them in {stack_path})")
    if cfg["cloud"] == "gcp":
        gmiss = [k for k in ("gcp_project", "gcp_location") if not cfg.get(k)]
        if gmiss:
            fail(f"Google Cloud: missing {', '.join(gmiss)} (set them in {stack_path})")
        # The stack's load balancer on Google Cloud is internal, so public
        # could only put private addresses into a public zone; and when a
        # private zone of the same name is attached to the network, everything
        # inside it (the runner too) sees that zone, without the records.
        if str(cfg.get("dns_zone_type") or "private") != "private":
            fail(f"Google Cloud: dns_zone_type must be private; got {cfg.get('dns_zone_type')!r} ({stack_path}). "
                 "external-dns writes the internal load balancer's addresses to the private zone. The public "
                 "zone is for Let's Encrypt only: it proves the name there, and nothing else is written to it.")
    # The load balancer controller's webhook CA: only where the controller is installed.
    if cfg["cloud"] == "aws" and cfg.get("install_aws_load_balancer_controller", True) and not cfg.get("webhook_ca_bundle"):
        fail("AWS: webhook_ca_bundle is missing: the create records it (clusters/<cluster>.outputs.json), or set it in the stack file")
    # External Secrets reads the secrets either as the role the store assumes
    # (secrets_role_arn, in the shared services account) or, with none, as its
    # own role. Its own role can read them only when the stack made it
    # (platform_identities: components/platform-identities gives it the read
    # when there is no role to assume). The role Terraform makes at the create
    # may only assume secrets_role_arn: with none it reads nothing, and every
    # ExternalSecret on the cluster fails, one by one, long after this.
    if cfg["cloud"] == "aws" and not cfg.get("secrets_role_arn") and not cfg.get("platform_identities"):
        fail(f"AWS: secrets_role_arn is missing ({stack_path}): the role in the shared services account that "
             "External Secrets assumes to read the secrets. Leave it out only when the secrets are in the "
             "cluster's own account and platform_identities is true: External Secrets' role is then made by the "
             "stack, which lets it read them itself. This cluster's role was made at the create and may only "
             "assume secrets_role_arn.")
    # A repository secret's name, used as secrets[<name>] by install-core-stack.yml.
    if not re.fullmatch(r"[A-Za-z_][A-Za-z0-9_]*", cfg.get("cd_app_key_secret", "")):
        fail(f"cd_app_key_secret must be a repository secret's name; got {cfg.get('cd_app_key_secret')!r}")

    # The registry in the deploy runners' env map (arc-runner-sets, without
    # the subscription): the example app's, unless the file names another.
    if not cfg.get("container_registry"):
        cfg["container_registry"] = cfg.get("example_app_registry", "")

    # The example app (install-core-stack.yml's last job), when asked for:
    # what its workflow needs that is not a setting as written. The CD repo in
    # two parts, and the environment map the deploy reads: this one cluster.
    example = {}
    if cfg.get("install_example_app"):
        if cfg.get("example_app_push") not in ("file", "aws", "azure", "gcp"):
            fail(f"example_app_push must be file, aws, azure or gcp; got {cfg.get('example_app_push')!r}")
        if not cfg.get("example_app_registry"):
            fail("install_example_app: example_app_registry is missing: the registry the cluster pulls the "
                 f"image from (set it in {stack_path})")
        if not re.fullmatch(r"[A-Za-z_][A-Za-z0-9_]*", cfg.get("argocd_password_secret", "")):
            fail(f"argocd_password_secret must be a repository secret's name; got {cfg.get('argocd_password_secret')!r}")
        if not re.fullmatch(r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+", cfg["cd_repo"]):
            fail(f"install_example_app: cd_repo must be owner/name; got {cfg['cd_repo']!r}")
        owner, name = cfg["cd_repo"].split("/", 1)
        env_map = {cfg["environment"]: {"cluster_count": 1, "clusters": [{
            "cluster": cfg["cluster"], "cloud": cfg["cloud"], "dns_zone": cfg["dns_zone"],
            "container_registry": cfg["example_app_registry"], "uami_map": []}]}}
        example = {"cd_repo_org": owner, "cd_repo": name,
                   "env_map": json.dumps(env_map, separators=(",", ":"))}

    out = json.dumps(cfg, separators=(",", ":"))
    gh = os.environ.get("GITHUB_OUTPUT")
    if gh:
        with open(gh, "a", encoding="utf-8") as f:
            f.write(f"config={out}\n")
            f.write(f"example_app={json.dumps(example, separators=(',', ':'))}\n")
        print(f"Resolved {len(cfg)} settings for {a.cluster} ({cfg['cloud']}, {cfg['environment']}).")
    else:
        print(json.dumps(cfg, indent=2))


if __name__ == "__main__":
    main()
