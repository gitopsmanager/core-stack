<!-- Copyright (c) 2026 GitOps Manager, S.L. SPDX-License-Identifier: Apache-2.0 -->
# Stack files

One file per cluster, `stacks/<cluster>.json`: the settings
[`install-core-stack.yml`](../.github/workflows/install-core-stack.yml) installs
the core stack with. Run it from Actions -> install-core-stack -> Run workflow
with the cluster's name.

**Create only.** It installs on a NEW cluster. Running it again over an
installed cluster moves every component at once with none of the upgrade steps:
upgrade as [docs/upgrading.md](../docs/upgrading.md) says instead.

## What goes in

Each key is an input of [`core-stack.yml`](../.github/workflows/core-stack.yml)
(the full list, types and defaults: [`tools/core-stack-inputs.json`](../tools/core-stack-inputs.json)).
Leave out anything whose default suits. A key that isn't an input stops the run,
so a typo can't be silently ignored. Keys starting with `$`, and `comment`, are
skipped, for notes.

| Group | Keys |
|---|---|
| **Always** | `cloud` (`aws`, `azure` or `gcp`; `local` for a test cluster on your own PC, below), `environment`, `dns_zone`, `zone_prefix`, `cd_repo`. The file names no runner: the name is fixed by the cloud, `gom-<cloud>-long` (`gom-aws-long`, `gom-azure-long`, `gom-gcp-long`), and `gom-local` for a local test cluster. A file that names another in `runs_on` is refused. To keep the run's first job off GitHub's own runner too, start `install-core-stack` with `cloud` set to the cluster's cloud |
| **Signing in** | AWS: `aws_region`, and `aws_role_arn` to assume one. Azure: `azure_client_id`, `azure_tenant_id`, `azure_subscription_id`, `azure_resource_group`. Google Cloud: `gcp_project`, `gcp_location`, and with `gcp_auth: oidc` `gcp_workload_identity_provider`, `gcp_service_account` |
| **Secrets** | AWS: `secrets_region`, `secrets_role_arn` (leave `secrets_role_arn` out when the secrets are in the cluster's own account: External Secrets then reads them as its own role, with no role to assume). Azure: `key_vault_name`, `eso_client_id`. Google Cloud: `gcp_secrets_project`, optionally `gcp_eso_service_account`. In Google Secret Manager everything the stack reads is named `gkemanager-<name>`, and a zone's certificate `gkemanagerzones-<zone_prefix>-dns-zone-certs` (as `/EKSManager/` and `/EKSManagerZones/` on AWS): gkemanager-bootstrap lets a cluster's External Secrets read those names and no other secret in the project, and of the zone certificates only its own zone's. A secret of your own that an ExternalSecret should read goes there as `gkemanager-<name>` too |
| **AWS load balancer** | `vpc_id`, `webhook_ca_bundle`, `nlb_subnets`, `nlb_security_group` (filled from the create's record when there is one) |
| **Azure / Google Cloud load balancer** | `load_balancer_ip` (required on Azure, optional on Google Cloud) |
| **DNS** | AWS: nothing to set. Azure: `dns_zone_subscription_id`, `dns_zone_resource_group`, `dns_zone_type`, `external_dns_client_id`. Google Cloud: `dns_zone_project`, optionally `gcp_external_dns_service_account`. `dns_zone_type` is `private` there, the default, and the install refuses `public`: the load balancer is internal, and a public zone of the same name is for Let's Encrypt only |
| **Headlamp sign-in** | `oidc_client_id`, `oidc_issuer_url`, `oidc_scopes`, `oidc_use_access_token`, `oidc_secret_store`. Headlamp signs people in through Entra ID, and reads the sign-in from the document the identity bootstrap's `create-headlamp-app` writes to the cloud's secret store. With `install_headlamp` on (the default) the install looks for that document first and stops, before installing anything, when it is not there: run the identity bootstrap, or set `install_headlamp` to `false`. It stops too when it cannot look, so the identity the install signs in to the secret store as must be able to read that entry: AWS `secretsmanager:DescribeSecret` on `/EKSManagerBootstrap/headlamp-oidc`, Azure get on the Key Vault's secrets, Google Cloud `secretmanager.secrets.get` on `gkemanager-global-headlamp-oidc`. The bootstraps' own runners can. With `oidc_secret_store` set, the document is not looked for |
| **CD repo access** | The GitHub App in `cd_app_client_id`, secret `CD_APP_PRIVATE_KEY` (contents and pull requests read and write). Leave both out when the cluster's runner holds the App in its cloud's secret store: a runner that says which cloud it is in (`GOM_CLOUD`; the one gkemanager-bootstrap makes does) reads `global-cd-repo-secret` there as its own identity, and no key is kept on GitHub. The create's record (`BOOTSTRAP_REPO`) is then not read, so the stack file gives the cluster's values. A GitHub App is required, and there is no token option |
| **Commits** | Every write goes through a pull request that is squash-merged (gitopsmanager/Auto-Commit-Squash-Merge), so concurrent changes are merged, never overwritten. The CD App needs **Pull requests: write** as well as Contents (k8s-deploy's commits need it too) |
| **Runners** | `github_org`, `deploy_runner_name`, `runner_group`, `container_registry`. With `install_arc` on (the default) the install puts the GitHub Actions runner controller on the cluster and one **deploy runner set** for `github_org`, named `<cloud>-linux-self-hosted-deploy-runner` unless `deploy_runner_name` says otherwise: a workflow in that organisation runs on the cluster with `runs-on: gcp-linux-self-hosted-deploy-runner` (or the `aws-` / `azure-` name). Its pods run on the `general` node pool. The deploy runners read an environment map (ConfigMap `env-map`, as `$ENV_MAP`), and a runner pod does not start without it: the install writes this one cluster's, from the stack file (`environment`, `dns_zone`, and `container_registry`, which is `example_app_registry` unless set). The **build runner set**, which builds container images on the cluster with Docker BuildKit, is a paid feature of GitOps Manager and is not installed from this repo. A runner set registers on the organisation as a **GitHub App**, read from the cloud's secret store as `global-arc-global-arc-runner-<org>` (AWS: `/EKSManager/global-arc-global-arc-runner-<org>`; Google Cloud: `gkemanager-global-arc-global-arc-runner-<org>`), with `<org>` as `github_org` writes it, in lower case. On Google Cloud gkemanager-bootstrap's `create-apps.sh` stores its runner App there (`--arc-secret-only` for Apps made before it did). Anywhere else, or to use an App of your own: create a GitHub App in the organisation with the organisation permission **Self-hosted runners: read and write**, install it on the organisation, and store one JSON document under that name, `{"data": {"github_app_id": "...", "github_app_installation_id": "...", "github_app_private_key": "...", "github_org_url": "..."}}`, each value the base64 of the real text (the App's ID, the installation's ID, the private key's PEM, and `https://github.com/<org>`). GitOps Manager's SaaS product creates and stores the App for you. The install looks for the document first and stops, before installing anything, when it is not there or it cannot look (the same rights as for Headlamp's sign-in, on this entry); set `install_arc` to `false` to leave out the controller and the runners |
| **What to install** | `install_headlamp`, `install_argo_workflows`, `install_redisinsight`, `install_arc`, `install_eck`, `install_metrics_server`, `install_aks_node_termination_handler`, `install_node_pool_operator` (`true` / `false`) |
| **Example app** | `install_example_app` (`true` / `false`, default `false`): deploys [python-hello](https://github.com/gitopsmanager/python-hello) last, to show a build and a deploy working. `example_app_push`: `file` (the default) builds the image on GitHub's runner into a file, and the cluster's runner pushes it to `example_app_registry` and deploys it; that runner signs in to an Artifact Registry, ECR or ACR registry as its own identity, which needs push rights there. `example_app_registry` is the registry the cluster pulls from, e.g. `europe-west1-docker.pkg.dev/<shared project>/gitopsmanager`. Argo CD's admin password is read from the cloud's secret store by the runner; the secret named in `argocd_password_secret` (default `ARGOCD_PASSWORD`) is used instead when it is set |
| **Node pool operator** | Azure: nothing to set for its identity: aksmanager-bootstrap's `bootstrap-cluster-identities.yml` makes it and writes its client ID to the vault, where the operator's settings read it. `aso_client_id` is only a record of it. Both clouds: `install_node_pool_operator`, once the operator's identity exists. See [`components/nodepools/README.md`](../components/nodepools/README.md) |

## Where values come from, later wins

1. `core-stack.yml`'s defaults
2. **The create's record** of the cluster, `clusters/<cluster>.outputs.json`
   in the bootstrap repo, when the repository variable `BOOTSTRAP_REPO`
   (owner/name) names it: the region, VPC, subnets and the load balancer
   controller's webhook CA, so they needn't be copied by hand
3. **This file**
4. **The run's `config`**: a JSON object typed into the Run workflow form,
   e.g. `{"install_eck": false}` for one run

Check a file before running it: `python3 tools/resolve_stack.py --cluster <cluster>`
prints what the run would use, or the first thing wrong.

Examples: [`example-aws.json`](example-aws.json), [`example-azure.json`](example-azure.json), [`example-gcp.json`](example-gcp.json), [`example-k3s.json`](example-k3s.json).

## A local test cluster: `"cloud": "local"`

A k3s cluster on your own PC ([`examples/k3s`](../examples/k3s/README.md)) has
no cloud, and its stack file says so. With `"cloud": "local"`:

- none of the sign-in, secrets, load balancer or DNS keys above apply, and
  none is needed. Nothing is asked of AWS, Azure or Google Cloud
- there is no `cd_app_client_id` and no `CD_APP_PRIVATE_KEY`: the GitHub App
  is read from the cluster's own secret store, on the cluster's own runner
- the runner is `gom-local`, the one the setup registers
- what belongs to one cloud is not installed: the load balancer controller,
  the cluster autoscaler, the node pool operators

The runner the setup makes is marked as a local cluster's
(`GOM_LOCAL_CLUSTER=true`), and every job checks that the mark and the stack
file agree: a stack file that names a cloud is refused on the local runner,
and a `local` one is refused anywhere else.
