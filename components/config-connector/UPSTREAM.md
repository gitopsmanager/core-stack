<!-- Copyright (c) 2026 GitOps Manager, S.L. SPDX-License-Identifier: Apache-2.0 -->
# Config Connector: the vendored release

Google ships the Config Connector operator as plain manifests in a release
bundle, not a Helm chart. `templates/operator.yaml` is that bundle's
`operator-system/configconnector-operator.yaml`, unchanged apart from the
operator image, which comes from `values.yaml` pinned by digest.

| | |
|---|---|
| Version | 1.160.0 (23 Oct 2026) |
| Bundle | `https://storage.googleapis.com/configconnector-operator/1.160.0/release-bundle.tar.gz` |
| Bundle sha256 | `59f74608de96c7f72403f902e01785ad202fb67b213c06504a613ad4a60bdc70` |
| Operator image | `gcr.io/gke-release/cnrm/operator:1.160.0@sha256:f4b294b15f2a3c8ea2643ac4f731430d5b4878b809653d5a40ea72e8525c41f5` |
| Licence | Apache License 2.0, Copyright Google LLC |

GKE Autopilot clusters use the bundle's other file
(`autopilot-configconnector-operator.yaml`); GitOps Manager's GKE clusters are
Standard, so it is not vendored.

## A bump

1. Pick the newest release at least two weeks old:
   `https://storage.googleapis.com/storage/v1/b/configconnector-operator/o?delimiter=/`
   lists the versions, and each object's `timeCreated` is its release date.
2. Download its `release-bundle.tar.gz` into an empty folder, record its
   sha256, and extract it.
3. Replace `templates/operator.yaml` with `operator-system/configconnector-operator.yaml`,
   keeping the header comment (new version and sha256) and changing the one
   `image:` line back to `{{ .Values.operator.image | quote }}`.
4. Read the image's digest: a HEAD of
   `https://gcr.io/v2/gke-release/cnrm/operator/manifests/<version>` with the
   Docker and OCI manifest `Accept` types; `Docker-Content-Digest` is the digest.
   Set `operator.image` in `values.yaml`.
5. Update this table, `appVersion`, and bump `version` in `Chart.yaml`.
