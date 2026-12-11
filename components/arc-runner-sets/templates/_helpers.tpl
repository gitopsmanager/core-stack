{{/* Copyright (c) 2026 GitOps Manager, S.L. SPDX-License-Identifier: Apache-2.0 */}}
{{/*
The organisation's GitHub App secret, as the agent named it in the runner
namespace: global-arc-runner-<org>.
*/}}
{{- define "gom-arc.githubAppSecretName" -}}
global-arc-runner-{{ required "global.gom.githubOrg is required" .Values.global.gom.githubOrg }}
{{- end -}}

{{/*
The GitHub App secret's key in the cloud secret store, unless
githubAppSecret.remoteKey names one. The GUI stores it under the "global-arc"
prefix as global-arc-<secret name>; the agent reads it from there
(client-daemon task.py, GitHubARC).
*/}}
{{- define "gom-arc.githubAppRemoteKey" -}}
{{- if .Values.githubAppSecret.remoteKey -}}
{{- .Values.githubAppSecret.remoteKey -}}
{{- else if and (eq .Values.global.gom.cloud "aws") (not .Values.global.gom.local) -}}
/EKSManager/global-arc-{{ include "gom-arc.githubAppSecretName" . }}
{{- else if or .Values.global.gom.local (has .Values.global.gom.cloud (list "azure" "gcp")) -}}
global-arc-{{ include "gom-arc.githubAppSecretName" . }}
{{- else -}}
{{- fail "global.gom.cloud must be aws, azure or gcp" -}}
{{- end -}}
{{- end -}}

{{/*
The zone certificate's key in the cloud secret store, unless zoneCa.remoteKey
names one. The same key Traefik reads.
*/}}
{{- define "gom-arc.zoneCaRemoteKey" -}}
{{- if .Values.zoneCa.remoteKey -}}
{{- .Values.zoneCa.remoteKey -}}
{{- else if and (eq .Values.global.gom.cloud "aws") (not .Values.global.gom.local) -}}
/EKSManagerZones/{{ required "global.gom.zonePrefix is required" .Values.global.gom.zonePrefix }}-dns-zone-certs
{{- else if or .Values.global.gom.local (has .Values.global.gom.cloud (list "azure" "gcp")) -}}
{{ required "global.gom.zonePrefix is required" .Values.global.gom.zonePrefix }}-dns-zone-certs
{{- else -}}
{{- fail "global.gom.cloud must be aws, azure or gcp" -}}
{{- end -}}
{{- end -}}
