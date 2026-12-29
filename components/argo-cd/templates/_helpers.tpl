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
{{- if eq .root.Values.global.gom.cloud "aws" -}}
/EKSManager/{{ $name }}
{{- else if eq .root.Values.global.gom.cloud "gcp" -}}
gkemanager-{{ $name }}
{{- else if has .root.Values.global.gom.cloud (list "azure" "local") -}}
{{ $name }}
{{- else -}}
{{- fail "global.gom.cloud must be aws, azure, gcp or local" -}}
{{- end -}}
{{- end -}}

{{/*
The zone certificate's key, unless zoneCert.remoteKey names one. The same
names Traefik's chart uses.
*/}}
{{- define "gom-argocd.zoneCertRemoteKey" -}}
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
