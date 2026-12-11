{{/* Copyright (c) 2026 GitOps Manager, S.L. SPDX-License-Identifier: Apache-2.0 */}}
{{/*
The zone certificate's key in the cloud secret store, unless zoneCert.remoteKey
names one. Same names the agent and the Let's Encrypt pipelines use.
*/}}
{{- define "gom-traefik.zoneCertRemoteKey" -}}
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
The dashboard host, unless dashboard.host names one: the host the kustomize
install used.
*/}}
{{- define "gom-traefik.dashboardHost" -}}
{{- if .Values.dashboard.host -}}
{{- .Values.dashboard.host -}}
{{- else -}}
{{ required "global.gom.cluster is required" .Values.global.gom.cluster }}-{{ .Release.Namespace }}-traefik-web-ui.{{ required "global.gom.dnsZone is required" .Values.global.gom.dnsZone }}
{{- end -}}
{{- end -}}
