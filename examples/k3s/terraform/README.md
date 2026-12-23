<!-- Copyright (c) 2026 GitOps Manager, S.L. SPDX-License-Identifier: Apache-2.0 -->
# examples/k3s/terraform

Prepares a local k3s test cluster for the core stack. It is the last stage of
the real cluster create (`eksmanager-bootstrap`
`terraform/create-cluster/4-platform`) with the AWS parts taken out.

## What it does

- Checks the cluster is k3s, and stops if it is anything else.
- Creates the StorageClasses `default-retain` and `default`, on k3s's
  local-path provisioner.
- Creates the namespaces (`argocd` and `monitoring` unless you change the
  list).
- Makes an Argo CD admin password and stores it in the Secret
  `<cluster_name>-argocd-admin-secret`, in the namespace `gom-local-secrets`.
- Writes Argo CD's two Secrets, `repo-secret` and `argocd-secret`, in `argocd`.
- Installs Argo CD from this repo's `components/argo-cd` chart.
- Adds the `infra` project to Argo CD.

The namespace `gom-local-secrets` stands in for the cloud secret store. Each
key the stack would read from Secrets Manager is a Secret there.

Everything is written once. Running `terraform apply` again does not change
the password, the Secrets or Argo CD.

## What must exist first

- k3s running, and its kubeconfig file on this PC.
- The namespace `gom-local-secrets`, with the Secret `global-cd-repo-secret`
  in it. `examples/k3s/create-app.py` makes both.
- `terraform` (1.11 or newer), `bash`, `helm` and `kubectl` on the PATH. The
  last step runs `apply-infra-project.sh`, which uses all three. On Windows,
  `bash` must be Git Bash, not WSL.

## Commands

Run them from this folder.

```bash
terraform init
terraform apply \
  -var kubeconfig="$HOME/.kube/k3s.yaml" \
  -var cluster_name=k3s-local \
  -var cd_repo_url=https://github.com/<your-org>/continuous-deployment.git
```

Other variables, with their defaults, are in `variables.tf`: `core_stack_dir`,
`namespaces`, `local_secrets_namespace`, `dns_zone` and `zone_prefix`.

To read the admin password afterwards (the user is `admin`):

```bash
terraform output -raw argocd_admin_password_command
```

That prints a `kubectl` command. Run it.

The state is the file `terraform.tfstate` in this folder. It contains the
admin password. The repo's `.gitignore` already leaves it out.

## What comes next

Run the `install-core-stack` workflow. It installs the rest through Argo CD,
starting with the External Secrets Operator, which then takes over the Secrets
written here. The Argo CD web address (`terraform output argocd_url`) works
once that workflow has installed Traefik.
