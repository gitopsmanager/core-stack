{{/* Copyright (c) 2026 GitOps Manager, S.L. SPDX-License-Identifier: Apache-2.0 */}}
{{/*
The zone certificate's key in the cloud secret store, unless zoneCert.remoteKey
names one. Same names the agent and the Let's Encrypt pipelines use.
*/}}
{{- define "gom-redisinsight.zoneCertRemoteKey" -}}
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
