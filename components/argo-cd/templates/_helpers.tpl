{{/* Copyright (c) 2026 GitOps Manager, S.L. SPDX-License-Identifier: Apache-2.0 */}}
{{/*
A key in the cloud secret store: under /EKSManager/ in Secrets Manager, bare
in Key Vault, with anything but letters, digits and dashes turned into a dash
on both (the agent turned only dots; for names of letters, digits and dashes
the two agree).
Usage: include "gom-argocd.storeKey" (dict "root" $ "name" "global-cd-repo-secret")
*/}}
{{- define "gom-argocd.storeKey" -}}
{{- $name := regexReplaceAll "[^A-Za-z0-9-]" .name "-" -}}
{{- if and (eq .root.Values.global.gom.cloud "aws") (not .root.Values.global.gom.local) -}}
/EKSManager/{{ $name }}
{{- else if or .root.Values.global.gom.local (has .root.Values.global.gom.cloud (list "azure" "gcp")) -}}
{{ $name }}
{{- else -}}
{{- fail "global.gom.cloud must be aws, azure or gcp" -}}
{{- end -}}
{{- end -}}

{{/*
The zone certificate's key, unless zoneCert.remoteKey names one. The same
names Traefik's chart uses.
*/}}
{{- define "gom-argocd.zoneCertRemoteKey" -}}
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

{{/* The CD repo's URL. */}}
{{- define "gom-argocd.cdRepoUrl" -}}
{{- required "global.gom.cdRepoUrl is required: the CD repo, as Applications name it" .Values.global.gom.cdRepoUrl -}}
{{- end -}}

{{/* The web UI's cluster host: the host the kustomize install used. */}}
{{- define "gom-argocd.host" -}}
{{- if .Values.webUi.host -}}
{{- .Values.webUi.host -}}
{{- else -}}
{{ required "global.gom.cluster is required" .Values.global.gom.cluster }}-{{ .Release.Namespace }}-argocd-web-ui.{{ required "global.gom.dnsZone is required" .Values.global.gom.dnsZone }}
{{- end -}}
{{- end -}}

{{/* The web UI's zone-wide host, as the kustomize install also created it. */}}
{{- define "gom-argocd.zoneHost" -}}
{{- if .Values.webUi.zoneHost.host -}}
{{- .Values.webUi.zoneHost.host -}}
{{- else -}}
{{ .Release.Namespace }}-argocd-web-ui.{{ required "global.gom.dnsZone is required" .Values.global.gom.dnsZone }}
{{- end -}}
{{- end -}}
