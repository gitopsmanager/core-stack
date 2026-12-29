{{/* Copyright (c) 2026 GitOps Manager, S.L. SPDX-License-Identifier: Apache-2.0 */}}
{{/*
The zone certificate's key in the cloud secret store, unless zoneCert.remoteKey
names one. Same names the agent and the Let's Encrypt pipelines use.
*/}}
{{- define "gom-headlamp.zoneCertRemoteKey" -}}
{{- if .Values.zoneCert.remoteKey -}}
{{- .Values.zoneCert.remoteKey -}}
{{- else if eq .Values.global.gom.cloud "aws" -}}
/EKSManagerZones/{{ required "global.gom.zonePrefix is required" .Values.global.gom.zonePrefix }}-dns-zone-certs
{{- else if eq .Values.global.gom.cloud "gcp" -}}
gkemanagerzones-{{ required "global.gom.zonePrefix is required" .Values.global.gom.zonePrefix }}-dns-zone-certs
{{- else if has .Values.global.gom.cloud (list "azure" "local") -}}
{{ required "global.gom.zonePrefix is required" .Values.global.gom.zonePrefix }}-dns-zone-certs
{{- else -}}
{{- fail "global.gom.cloud must be aws, azure, gcp or local" -}}
{{- end -}}
{{- end -}}

{{/*
The OIDC document's key, unless oidc.remoteKey names one. The names
create-headlamp-app writes and the agent's HeadlampCheckOIDCSecret reads:
Key Vault keeps the historical "global-" prefix; Secrets Manager keeps it
beside the other bootstrap secrets.
*/}}
{{- define "gom-headlamp.oidcRemoteKey" -}}
{{- if .Values.oidc.remoteKey -}}
{{- .Values.oidc.remoteKey -}}
{{- else if eq .Values.global.gom.cloud "aws" -}}
/EKSManagerBootstrap/headlamp-oidc
{{- else if eq .Values.global.gom.cloud "gcp" -}}
gkemanager-global-headlamp-oidc
{{- else if has .Values.global.gom.cloud (list "azure" "local") -}}
global-headlamp-oidc
{{- else -}}
{{- fail "global.gom.cloud must be aws, azure, gcp or local" -}}
{{- end -}}
{{- end -}}

{{/*
The UI host, unless ui.host names one: the host the kustomize install used.
*/}}
{{- define "gom-headlamp.uiHost" -}}
{{- if .Values.ui.host -}}
{{- .Values.ui.host -}}
{{- else -}}
{{ required "global.gom.cluster is required" .Values.global.gom.cluster }}-{{ .Release.Namespace }}-headlamp.{{ required "global.gom.dnsZone is required" .Values.global.gom.dnsZone }}
{{- end -}}
{{- end -}}
