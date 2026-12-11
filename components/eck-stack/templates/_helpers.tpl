{{/* Copyright (c) 2026 GitOps Manager, S.L. SPDX-License-Identifier: Apache-2.0 */}}
{{/*
Required node affinity on sku, as every kmtemplate ECK resource had it.
*/}}
{{- define "gom-eck.skuAffinity" -}}
nodeAffinity:
  requiredDuringSchedulingIgnoredDuringExecution:
    nodeSelectorTerms:
    - matchExpressions:
      - key: sku
        operator: In
        values:
        - {{ .Values.sku }}
{{- end -}}

{{/*
The sku taint, plus Azure spot nodes, which the agent's templates tolerated
on every cloud.
*/}}
{{- define "gom-eck.skuTolerations" -}}
- key: sku
  operator: Equal
  value: {{ .Values.sku }}
  effect: NoSchedule
- key: "kubernetes.azure.com/scalesetpriority"
  operator: "Equal"
  value: "spot"
  effect: "NoSchedule"
{{- end -}}

{{/*
Elasticsearch's init containers, unchanged from kmtemplate: the kernel
setting Elasticsearch refuses to start without.
*/}}
{{- define "gom-eck.esInitContainers" -}}
- name: increase-vm-max-map
  image: busybox
  command: ["sysctl", "-w", "vm.max_map_count=262144"]
  securityContext:
    privileged: true
- name: increase-fd-ulimit
  image: busybox
  command: ["sh", "-c", "ulimit -n 65536"]
  securityContext:
    privileged: true
{{- end -}}

{{/*
A route's host, the agent's pattern. Called with (list $ "<app>" <perZone>):
per cluster <cluster>-<namespace>-<app>.<zone>, per zone <namespace>-<app>.<zone>.
*/}}
{{- define "gom-eck.host" -}}
{{- $root := index . 0 -}}
{{- $app := index . 1 -}}
{{- $zone := required "global.gom.dnsZone is required" $root.Values.global.gom.dnsZone -}}
{{- if index . 2 -}}
{{ $root.Release.Namespace }}-{{ $app }}.{{ $zone }}
{{- else -}}
{{ required "global.gom.cluster is required" $root.Values.global.gom.cluster }}-{{ $root.Release.Namespace }}-{{ $app }}.{{ $zone }}
{{- end -}}
{{- end -}}
