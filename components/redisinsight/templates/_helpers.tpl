{{/* Copyright (c) 2026 GitOps Manager, S.L. SPDX-License-Identifier: Apache-2.0 */}}
{{/*
The zone certificate's key in the cloud secret store, unless zoneCert.remoteKey
names one. Same names the agent and the Let's Encrypt pipelines use.
*/}}
{{- define "gom-redisinsight.zoneCertRemoteKey" -}}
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
The UI hosts, unless ui.host / ui.zoneHost.host name them: the hosts the
kustomize install used ("redisinsights", with the s).
*/}}
{{- define "gom-redisinsight.uiHost" -}}
{{- if .Values.ui.host -}}
{{- .Values.ui.host -}}
{{- else -}}
{{ required "global.gom.cluster is required" .Values.global.gom.cluster }}-{{ .Release.Namespace }}-redisinsights.{{ required "global.gom.dnsZone is required" .Values.global.gom.dnsZone }}
{{- end -}}
{{- end -}}

{{- define "gom-redisinsight.uiZoneHost" -}}
{{- if .Values.ui.zoneHost.host -}}
{{- .Values.ui.zoneHost.host -}}
{{- else -}}
{{ .Release.Namespace }}-redisinsights.{{ required "global.gom.dnsZone is required" .Values.global.gom.dnsZone }}
{{- end -}}
{{- end -}}

{{/*
Labels. The selector is the kustomize install's, app: redisinsight, and is
immutable; the rest are added beside it.
*/}}
{{- define "gom-redisinsight.selectorLabels" -}}
app: redisinsight
{{- end -}}

{{- define "gom-redisinsight.labels" -}}
{{ include "gom-redisinsight.selectorLabels" . }}
app.kubernetes.io/name: redisinsight
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/version: {{ .Values.image.tag | default .Chart.AppVersion | quote }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
helm.sh/chart: {{ printf "%s-%s" .Chart.Name .Chart.Version }}
{{- end -}}
