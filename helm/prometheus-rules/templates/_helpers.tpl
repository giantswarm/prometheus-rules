{{/* vim: set filetype=mustache: */}}
{{/*
Expand the name of the chart.
*/}}
{{- define "prometheus-rules.name" -}}
{{- .Chart.Name | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{/*
Create chart name and version as used by the chart label.
*/}}
{{- define "prometheus-rules.chart" -}}
{{- printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63 | trimAll "-._" -}}
{{- end -}}

{{/*
Common labels
*/}}
{{- define "prometheus-rules.labels.common" -}}
app.kubernetes.io/name: {{ include "prometheus-rules.name" . | quote }}
app.kubernetes.io/instance: {{ .Release.Name | quote }}
app.kubernetes.io/managed-by: {{ .Release.Service | quote }}
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
application.giantswarm.io/team: {{ index .Chart.Annotations "io.giantswarm.application.team" | default "atlas" | quote }}
helm.sh/chart: {{ include "prometheus-rules.chart" . | quote }}
giantswarm.io/service-type: {{ .Values.serviceType }}
{{- if or (.Template.Name | hasSuffix "logs.yaml") (.Template.Name | hasSuffix "logs.yml")}}
application.giantswarm.io/prometheus-rule-kind: loki
{{- end }}
observability.giantswarm.io/tenant: giantswarm
{{- end -}}

{{- define "prometheus-rules.workingHoursOnly" -}}
{{- if eq .Values.managementCluster.pipeline "stable-testing" -}}
"true"
{{- else -}}
"false"
{{- end -}}
{{- end -}}

{{- define "namespaceNotGiantswarm" -}}
"(([^g]|g[^i]|gi[^a]|gia[^n]|gian[^t]|giant[^s]|giants[^w]|giantsw[^a]|giantswa[^r]|giantswar[^m])*)"
{{- end -}}

{{/*
Whether the current rule file renders. A file in an alert group follows that group's
toggle (unset: the default switch); every other file follows ruleSelection.defaultEnabled.
Files are keyed by their path under templates/, since some file names repeat.
*/}}
{{- define "prometheus-rules.enabled" -}}
{{- $groups := dict "mimir" (list) "loki" (list) "grafana" (list) -}}
{{- $file := regexReplaceAll "^.*?/templates/" .Template.Name "" -}}
{{- $enabled := .Values.ruleSelection.defaultEnabled -}}
{{- range $group, $files := $groups -}}
{{- if has $file $files -}}
{{- $enabled = dig $group $enabled ($.Values.ruleSelection.groups | default dict) -}}
{{- end -}}
{{- end -}}
{{- if $enabled }}true{{ end -}}
{{- end -}}
