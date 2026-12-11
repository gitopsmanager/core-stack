<!-- Copyright (c) 2026 GitOps Manager, S.L. SPDX-License-Identifier: Apache-2.0 -->
# AWS roles and SCP changes for the runners

**Status: plan, 29 Oct 2026. Nothing here has been built.**

The workflows replace the agent, so the identities the agent held are split
across runner roles, each with only what its runners do. The SCPs that
protect the EKSManager secrets and roles have to name those roles.

The SCP sources are in `eksmanager-bootstrap/aws/modules/scp/`
(`eksmanager-scp-shared.json`, `eksmanager-scp-spoke.json`). The workload
account roles come from
`eksmanager-bootstrap/aws/modules/stackset/eksmanager-enable-account-stackset.yaml`.

## Today

**Shared services account**

| Role | Used by | Assumes `EKSManagerAdminRole` | Exempt from the secrets SCP |
|---|---|---|---|
| `EKSManagerAgentRole` | The agent | Yes, into every workload account | Yes |
| `EKSManagerBootstrapSharedRole` | Setup CodeBuild | No | Yes |
| `EKSManagerLetsEncryptRole` | Let's Encrypt CodeBuild | No | Yes (writes `/EKSManagerZones/*`) |
| `EKSManagerPrefixListsSharedRole` | Prefix-list add-cluster CodeBuild | Yes, only with session name `eksmanager-prefix-lists-add-cluster` | No |
| GitHub Actions, EventBridge and sync roles for the pipelines; `EKSManager-push-ecr`; `EKSManagerIdentityCenterRole` | Pipelines | No | No |

**Each workload account:** `EKSManagerAdminRole` trusts only
`EKSManagerAgentRole` and the prefix-list role. The per-cluster Pod Identity
roles (`EKSManager-<cluster>-*`) sit under the `EKSManagerRoleBoundary`
permissions boundary.

## New roles

**Shared services account**

| Role | Runs | Assumes in the workload account | Secrets |
|---|---|---|---|
| `EKSManager-runner-create` | CodeBuild: Terraform create | `EKSManagerAdminRole` | Writes `/EKSManager/<cluster>-*` (admin password, LBC webhook cert); reads the CD repo key |
| `EKSManager-runner-day2` | CodeBuild: component installs, upgrades | `EKSManagerAdminRole` | Read |
| `EKSManager-runner-adhoc` | Fargate: GUI commands | `EKSManagerAdminRole` (a narrower operator role later) | Writes the secrets saved in the GUI |
| `EKSManager-runner-status` | CodeBuild: status | `EKSManagerReadOnlyRole` | None |
| `EKSManager-runner-updater` | CodeBuild: runner image updater | Nothing (ECR and ECS in its own account) | None |
| `EKSManager-eso-reader` | Assumed by each cluster's External Secrets role | Nothing | Read `/EKSManager/*` and `/EKSManagerZones/*` |

**Each workload account**

| Role | Change |
|---|---|
| `EKSManagerAdminRole` | Trust adds `runner-create`, `runner-day2` and `runner-adhoc`. It keeps `EKSManagerAgentRole` until the agent retires, and the prefix-list role with its fixed session name. |
| `EKSManagerReadOnlyRole` | **New,** from the same StackSet. Trusts only `runner-status`. Describe and list access, and read-only cluster access. |
| `EKSManager-<cluster>-eso` | **New,** per cluster, created by Terraform under the boundary. External Secrets' Pod Identity role; assumes `EKSManager-eso-reader`. |

**Each role's IAM policy limits *what* it can touch,** for example the create
runner only `/EKSManager/<cluster>-*`. **The SCP limits *who* can touch the
protected paths at all.** Both are needed.

## SCP changes

### Shared services SCP (`eksmanager-scp-shared.json`)

1. **Split `ProtectEKSManagerSecrets` into a read rule and a write rule.**
   Today one rule denies `GetSecretValue` as well as the writes, with one
   exception list. A role allowed to read would also be allowed to write.

   | New statement | Actions | Exempt |
   |---|---|---|
   | `ProtectEKSManagerSecretsRead` | `GetSecretValue` | OrganizationAccountAccessRole, AWSControlTowerExecution, EKSManagerBootstrapSharedRole, EKSManagerLetsEncryptRole, EKSManagerAgentRole\*, runner-create, runner-day2, runner-adhoc, eso-reader |
   | `ProtectEKSManagerSecretsWrite` | `PutSecretValue`, `UpdateSecret`, `CreateSecret`, `DeleteSecret`, `RestoreSecret`, `PutResourcePolicy` | OrganizationAccountAccessRole, AWSControlTowerExecution, EKSManagerBootstrapSharedRole, EKSManagerLetsEncryptRole, EKSManagerAgentRole\*, runner-create, runner-adhoc |

   Both keep today's resources: `/EKSManager/*` and `/EKSManagerZones/*`.

2. **`ProtectEKSManagerIdentities`:** add the six new shared-account roles
   to the protected resources, so nobody but the bootstrap can rewrite their
   trust or policies.

3. **The other statements are unchanged:** bootstrap secrets, the KMS key and
   the control data.

\* Until the agent retires.

### Spoke SCP (`eksmanager-scp-spoke.json`)

- `ProtectEKSManagerAdminRole` also covers `EKSManagerReadOnlyRole`, so its
  trust and policies change only through the StackSet, as the admin role's do.
- `ProtectEKSManagerRoleBoundaryAttachment` already covers `EKSManager-*`,
  which includes `EKSManager-<cluster>-eso`.

## Testing

On the demo estate only. The live client's account isn't touched.

1. **Without the SCP.** Detach it from the demo shared services account
   alone (or move that account to an OU without it), not from the org. Run
   the create, install, AddHock and status workflows. This proves the
   workflows and the IAM policies.
2. **With the updated SCP.** Attach the new version and re-run the same
   workflows. Any denial now is the SCP's. This is the real test: a role
   missing from an exception only shows up here.

**To check in step 1:** `EKSManager-<cluster>-eso` assuming
`EKSManager-eso-reader` is a cross-account hop from a Pod Identity session.
Confirm it works with the permissions boundary and the 1-hour role-chaining
cap.

## Today: the create runner runs as the agent role (temporary)

As of 29 Oct 2026, `eksmanager-bootstrap`'s `terraform/create-cluster-pipeline`
runs the CodeBuild create runner **as `EKSManagerAgentRole`**
(`run_as_agent_role = true`). `aws/`'s `agent_role_trust_codebuild = true`
lets CodeBuild assume it, and an extra inline policy,
`EKSManagerCreateClusterRunner`, gives it the runner's runtime permissions.
No other trust or SCP change was needed.

`EKSManager-runner-create` is already created, with its own policy, but
nothing uses it yet.

**This must change.** To move the runner to its own role:
1. Add `EKSManager-runner-create` to `EKSManagerAdminRole`'s trust (the
   StackSet) and to the secrets SCP's exceptions (below).
2. Set `run_as_agent_role = false` in the pipeline module. The
   `EKSManagerCreateClusterRunner` policy on the agent role goes with it.
3. Set `agent_role_trust_codebuild = false` in `aws/`.

## Today: External Secrets reads as the agent role (temporary)

As of 29 Oct 2026, core-stack's `external-secrets` component is wired for
this chain:

1. The operator's service account, `external-secrets/external-secrets`,
   gets credentials for `EKSManager-<cluster>-eso` in the cluster's account,
   through an EKS Pod Identity association that Terraform creates with the
   cluster. Nothing goes on the service account. (IRSA is available with
   `aws_identity: irsa` and `eso_role_arn`.)
2. The `ClusterSecretStore` `cloud-secret-store` assumes
   `secrets_role_arn` from those credentials, in the shared services region
   (`secrets_region`). **For now that is
   `arn:aws:iam::<shared services account>:role/EKSManagerAgentRole`**, the
   one role the secrets SCP already exempts, so no SCP change is needed for
   the first runs. Its trust has to allow `EKSManager-<cluster>-eso`.

**This must change.** The agent role can do far more than read secrets. To
move to the reader in [New roles](#new-roles):
1. Create `EKSManager-eso-reader` and add it to `ProtectEKSManagerSecretsRead`
   and `ProtectEKSManagerIdentities`.
2. Trust `EKSManager-<cluster>-eso` from it, and allow the cluster role
   `sts:AssumeRole` on it instead of on the agent role.
3. Pass its ARN as `secrets_role_arn`. Nothing in the chart changes.
4. Remove `EKSManager-<cluster>-eso` from the agent role's trust.

Assuming a role from a Pod Identity session is role chaining, capped at one
hour; the operator re-assumes as it needs to.

## Without the agent

Once a client's agent is retired:
1. Remove `EKSManagerAgentRole` from every exception list and from
   `ProtectEKSManagerIdentities`.
2. Remove it from `EKSManagerAdminRole`'s trust, through the StackSet.
3. Delete the role last, once the SCP no longer names it.

The SCP is deployed into each client's org by their bootstrap, so this happens
per client: a bootstrap switch (for example `agent_retired`) drops the agent
role from the generated SCP. How that is rolled out is still to be decided.
