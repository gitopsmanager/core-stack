#!/usr/bin/env bash
# Copyright (c) 2026 GitOps Manager, S.L.
# SPDX-License-Identifier: Apache-2.0
# Apply core-stack argo-cd's "infra" AppProject, once Argo CD (and so its
# CRDs) is installed. It cannot be part of helm_release.argo_cd: Helm maps
# every object before installing any, and the AppProject kind does not exist
# until that same release has installed Argo CD's CRDs.
#
# Rendered from the same chart and values, so when Argo CD later syncs its own
# Application (argo-cd.yml) the project is already exactly what it renders:
# its server-side apply finds no field with a different value, so no conflict.
#
# Called by terraform_data.infra_project with: KUBECONFIG CHART
# and SET_ARGS (the helm --set arguments, space separated, no spaces inside).
#
# The local k3s version of eksmanager-bootstrap's script: the cluster is the
# one the kubeconfig file names, so there is no role to assume and no
# kubeconfig to make. Needs bash, helm and kubectl.
set -euo pipefail

: "${KUBECONFIG:?KUBECONFIG is required: the kubeconfig file of the k3s cluster}"
: "${CHART:?CHART is required: the path to core-stack components/argo-cd}"
export KUBECONFIG

# The same values files as helm_release.argo_cd, each only if it is there.
value_flags=()
for f in values.yaml values-aws.yaml values-local.yaml; do
  if [ -f "$CHART/$f" ]; then value_flags+=(-f "$CHART/$f"); fi
done

set_flags=()
for s in ${SET_ARGS:-}; do set_flags+=(--set "$s"); done

# The chart's dependency was fetched by helm_release.argo_cd (dependency_update).
helm template argo-cd "$CHART" -n argocd --show-only templates/appproject.yaml "${value_flags[@]}" "${set_flags[@]}" \
  | kubectl apply --server-side --field-manager=core-stack -f -
