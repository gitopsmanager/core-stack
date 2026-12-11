{{/* Copyright (c) 2026 GitOps Manager, S.L. SPDX-License-Identifier: Apache-2.0 */}}
{{- /*
Overrides the upstream chart's helper of the same name (a parent chart's
define wins over its subchart's). Upstream, it generates a CA and a serving
key on every render (genCA), or reads them from values; either way the key
would be in the render. Here it hands back only the CA, from
global.gom.aws.webhookCaBundle (base64 of the PEM), which the chart puts in
every webhook's caBundle. The serving certificate and key come from the
ExternalSecret (webhook-cert-externalsecret.yaml) instead; the chart's own
Secret, which this leaves without a certificate, is dropped from the render
(render-drop.yaml).
*/ -}}
{{- define "aws-load-balancer-controller.webhookCerts" -}}
{{- /* The subchart renders before validate.yaml, so the cloud is checked here too. */ -}}
{{- if ne .Values.global.gom.cloud "aws" -}}
{{- fail (printf "aws-load-balancer-controller is AWS only, got global.gom.cloud %q" .Values.global.gom.cloud) -}}
{{- end -}}
caCert: {{ required "global.gom.aws.webhookCaBundle is required on AWS: base64 of the webhook CA's PEM (clusters/<cluster>.outputs.json aws_lbc_webhook_ca_pem; the workflow's webhook_ca_bundle input)" .Values.global.gom.aws.webhookCaBundle | quote }}
clientCert: ""
clientKey: ""
{{- end -}}
