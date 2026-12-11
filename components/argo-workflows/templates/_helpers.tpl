{{/* Copyright (c) 2026 GitOps Manager, S.L. SPDX-License-Identifier: Apache-2.0 */}}
{{/*
The zone certificate's key in the cloud secret store, unless zoneCert.remoteKey
names one. Same names the agent and the Let's Encrypt pipelines use.
*/}}
{{- define "gom-argo-workflows.zoneCertRemoteKey" -}}
{{- if .Values.zoneCert.remoteKey -}}
{{- .Values.zoneCert.remoteKey -}}
{{- else if and (eq .Values.global.gom.cloud "aws") (not .Values.global.gom.local) -}}
/EKSManagerZones/{{ required "global.gom.zonePrefix is required" .Values.global.gom.zonePrefix }}-dns-zone-certs
{{- else if or .Values.global.gom.local (has .Values.global.gom.cloud (list "azure" "gcp")) -}}
{{ required "global.gom.zonePrefix is required" .Values.global.gom.zonePrefix }}-dns-zone-certs
{{- else -}}
{{- fail "global.gom.cloud must be aws, azure or gcp" -}}
{{- end -}}
{{- end -}}

{{/*
The UI hosts, unless ui.host / ui.zoneHost.host name them: the hosts the
kustomize install used.
*/}}
{{- define "gom-argo-workflows.uiHost" -}}
{{- if .Values.ui.host -}}
{{- .Values.ui.host -}}
{{- else -}}
{{ required "global.gom.cluster is required" .Values.global.gom.cluster }}-{{ .Release.Namespace }}-argo-web-ui.{{ required "global.gom.dnsZone is required" .Values.global.gom.dnsZone }}
{{- end -}}
{{- end -}}

{{- define "gom-argo-workflows.uiZoneHost" -}}
{{- if .Values.ui.zoneHost.host -}}
{{- .Values.ui.zoneHost.host -}}
{{- else -}}
{{ .Release.Namespace }}-argo-web-ui.{{ required "global.gom.dnsZone is required" .Values.global.gom.dnsZone }}
{{- end -}}
{{- end -}}

{{/*
The upstream chart's names, from its fullnameOverride: the Service the routes
point at, the controller's admin role.
*/}}
{{- define "gom-argo-workflows.fullname" -}}
{{- $override := index .Values "argo-workflows" "fullnameOverride" -}}
{{- if $override -}}
{{- $override | trunc 63 | trimSuffix "-" -}}
{{- else if contains "argo-workflows" .Release.Name -}}
{{- .Release.Name | trunc 63 | trimSuffix "-" -}}
{{- else -}}
{{- printf "%s-argo-workflows" .Release.Name | trunc 63 | trimSuffix "-" -}}
{{- end -}}
{{- end -}}

{{- define "gom-argo-workflows.serverService" -}}
{{- printf "%s-%s" (include "gom-argo-workflows.fullname" .) (index .Values "argo-workflows" "server" "name") | trunc 63 | trimSuffix "-" -}}
{{- end -}}
