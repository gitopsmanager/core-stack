<!-- Copyright (c) 2026 GitOps Manager, S.L. SPDX-License-Identifier: Apache-2.0 -->
# Writing a component

Every core stack component follows the same pattern as
[`components/traefik`](../components/traefik) and
[`.github/workflows/traefik.yml`](../.github/workflows/traefik.yml). Copy
them; the rules below are what reviewers check.

## The chart: `components/<name>/`

- **A wrapper chart.** `Chart.yaml` lists the upstream chart as a dependency,
  **pinned exactly**. `Chart.lock` is committed, from `helm dependency
  update`. `charts/` is not committed (it's in `.gitignore`).
- **Versions follow the quarterly release.** Pin the upstream chart whose
  app version is the one the current kmcore release ships. Check
  `kmcore/applications_<quarter>.json` and `notes-kmcore-<quarter>.md`.
  Say which one in a comment.
- **Values, last wins:** upstream defaults → `values.yaml` (vendor) →
  `values-subscription.yaml` (vendor, subscription only) →
  `values-aws.yaml` / `values-azure.yaml` / `values-gcp.yaml` → the client's
  `values.<environment>.yaml`, `values.<cluster>.yaml` (and
  `values.<release>.yaml` for a component installed more than once per
  cluster) → `global.gom.*` set by the workflow.
- **The file name is the owner.** No suffix, or a `-` suffix, is ours: the
  sync overwrites it. A `.` suffix is the client's: never shipped, never
  overwritten. Never commit a `values.<x>.yaml` or `patches/patch.<x>.yaml`
  here; the subscription's release build refuses one.
- **Patches** (optional): `patches/patch.yaml` and `patch-<cloud>.yaml`
  (ours), then the client's `patch.<environment>.yaml`, `patch.<cluster>.yaml`.
  Strategic-merge patch objects, or a list of Kustomize patch entries
  (`{patch, target}`), applied by the overlay Argo CD reads. They cannot touch
  CRDs.
- **What reaches the CD repo:** `infra/<cluster>/<namespace>/<release>/` with
  the values and patches used, the render (`base/`, CRDs apart in
  `base/crds.yaml`), `overlays/<environment>/` (Argo CD's path) and
  `create.json`. The workflow applies the CRDs itself; Argo CD never does.
- **The upstream chart's values sit under its dependency name** (for example
  `traefik:`). The wrapper's own values sit at the top level.
- **`global.gom`** carries what the workflow knows: `cloud`, `cluster`,
  `dnsZone`, `zonePrefix`, plus cloud-specific values under `global.gom.aws.*`
  and `global.gom.azure.*`. Only declare the ones the component uses.
- **`templates/validate.yaml`** renders nothing. It `fail`s or `required`s
  every value the component can't work without, so a bad call stops at the
  render, before anything is committed.
- **Reproduce what kmtemplate installs today:** the same names, namespace,
  labels, selectors, flags, annotations, hosts and ingress classes, so a
  cluster the agent installed can be taken over. Selectors are immutable: if
  the upstream chart's selector can't match the existing one, say so in the
  values comments and the README, and don't guess.
- **Placement:** every workload carries a required node affinity
  `sku In [<sku>]` and a toleration `sku=<sku>:NoSchedule`. The sku is
  `general` unless kmcore says otherwise (`arc` for runner pods, `eck` for
  the Elastic stack). Use whatever affinity and toleration keys the upstream
  chart exposes.
- **No Secrets with values.** The render fails on any Secret that carries
  `data` or `stringData`. Secrets come from an `ExternalSecret` against the
  `ClusterSecretStore` named `cloud-secret-store`, reading the same store keys
  the agent uses today.
  - **An empty Secret** (metadata and type only) that an operator fills on
    the cluster is allowed, for example a webhook certificate. Whatever the
    operator then writes (the Secret's data, a webhook's caBundle) goes in the
    workflow's `ignore_differences`, or Argo CD reports drift and the next
    install or upgrade sync wipes what the operator wrote.
  - **An upstream object the wrapper replaces** (a Secret the chart always
    renders with a generated key, say) is listed in
    `components/<name>/render-drop.yaml` and left out of the render. An
    entry that matches nothing fails the render, so a chart bump that renames
    it is caught.
  - **A value that spans lines** (a PEM) goes through `set_base64_values`, a
    JSON object the render base64-encodes.
- **Sizes are rendered in the form Kubernetes saves.** Under every
  `resources.requests` and `resources.limits`, in any kind, the render
  rewrites a size to its short form: `1000m` becomes `"1"`, `1024Mi` becomes
  `1Gi`, `0.5` becomes `500m`, `1.5Gi` becomes `1536Mi`. The amount is the
  same; only the spelling changes. Sizes already short (`500m`, `1000Mi`,
  `10Gi`) are left alone, and so is everything outside requests and limits.
  - **Why:** Kubernetes keeps a size as a number and writes it back in one
    spelling. An operator that re-saves its own custom resource (ECK does)
    turns `1000m` into `1`. Argo CD compares custom resource fields as text,
    so the app stays OutOfSync for ever and the install times out waiting for
    Synced.
  - **Each rewrite is logged** as a `quantity:` line in the render step.
  - **A size the render cannot rewrite safely** is left as rendered, with a
    warning that names the object. Write the short form in the values to
    clear it.
  - **An operator that saves sizes in its own spelling** would be put out of
    sync by this. None in the stack does; if a new component shows
    OutOfSync on a size, look here first.
- **Ingress hosts** follow the agent's pattern,
  `<cluster>-<namespace>-<app>.<dnsZone>`, on Traefik's `websecure`, with the
  `dns-zone-certs` secret. Check each kmtemplate overlay for the exact host.
- **Cloud identity:**
  - **AWS:** Pod Identity by default (`global.gom.aws.identity`), with the
    association made at cluster create and nothing on the service account;
    or IRSA, with a role ARN passed in `global.gom.aws.*` and set on the
    service account (annotation `eks.amazonaws.com/role-arn`).
  - **Azure:** workload identity, through a client ID passed in
    `global.gom.azure.*`, with the
    `azure.workload.identity/client-id` annotation and the `use: "true"`
    pod label.
  - **No static credentials.**
- **Comments say why,** in the style of the Traefik chart. Keep them short.

## Requests and health checks

Every container the stack installs asks for CPU and memory
(`resources.requests`), in the component's `values.yaml`. A pod without
requests is the first one evicted when a node runs short, and neither the
scheduler nor the cluster autoscaler can plan for it. The figures sit a
little above what each container uses on an idle cluster; raise them in
your own values file where yours does more (Argo CD's application
controller grows with the number of Applications).

Health checks are turned on wherever the upstream chart offers them, with
the chart's own settings. Where a chart offers none, none is added: the
ARC controller and listener, the runner pods, cert-manager's cainjector,
the Beats and the event poller. One is left off on purpose, Argo CD's Dex:
it only starts once a Dex sign-in is configured, so until then a check
would restart it for ever.

No limits are set here, except where a chart already had them (the Elastic
stack, the operators). A memory limit that is too low kills a working pod,
and the right figure depends on the size of your cluster: set
`resources.limits.memory` in your own values file once you know it. CPU
limits are left out on purpose: they slow a pod down without protecting
anything.

## The workflow: `.github/workflows/<name>.yml`

- `on: workflow_call`, with the same common inputs and secret as
  `traefik.yml` (runner, core_stack_repo and core_stack_ref, cloud,
  environment, cluster, the cloud access inputs, cd_repo and cd_branch,
  cd_app_client_id, rollback_on_failure, requested_by, request_id), plus the
  component's own inputs.
- A single job that `uses: ./.github/workflows/install-component.yml`, with
  `component`, `namespace` and a `set_values` block of `global.gom.*` lines.
  Lines for the other cloud render empty, and empty lines are skipped.
- A header comment saying what has to be installed first.

## Testing before handing over

Render both clouds with an isolated Helm home, so the developer's own Helm
setup is untouched:

```bash
export HELM_REPOSITORY_CONFIG=$TMP/helm/repositories.yaml HELM_REPOSITORY_CACHE=$TMP/helm/cache \
       HELM_CACHE_HOME=$TMP/helm/c HELM_CONFIG_HOME=$TMP/helm/cfg HELM_DATA_HOME=$TMP/helm/data
cp -r components/<name> $TMP/render/ && cd $TMP/render/<name>
helm dependency update .
helm template <name> . -n <ns> --include-crds -f values.yaml -f values-aws.yaml --set global.gom.cloud=aws,...
```

Better, run `render.sh` itself on the copy (it applies the Secret check and
`render-drop.yaml`); see `.github/actions/render-component/test_filter.py`
for the environment it reads.

Then check:
- the kinds rendered;
- that there's no Secret with data;
- the images match the release's versions;
- the selectors match kmtemplate's;
- that `validate.yaml` fails when a required value is missing.
