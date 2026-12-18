{{/* vim: set filetype=mustache: */}}
{{/*
Kubernetes standard labels
*/}}

{{/*
Expand the name of the chart.
*/}}
{{- define "common.names.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{/*
Create chart name and version as used by the chart label.
*/}}
{{- define "common.names.chart" -}}
{{- printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{/*
Create a default fully qualified app name.
We truncate at 63 chars because some Kubernetes name fields are limited to this (by the DNS naming spec).
If release name contains chart name it will be used as a full name.
*/}}
{{- define "common.names.fullname" -}}
{{- if .Values.fullnameOverride -}}
{{- .Values.fullnameOverride | trunc 63 | trimSuffix "-" -}}
{{- else -}}
{{- $name := default .Chart.Name .Values.nameOverride -}}
{{- if contains $name .Release.Name -}}
{{- .Release.Name | trunc 63 | trimSuffix "-" -}}
{{- else -}}
{{- printf "%s-%s" .Release.Name $name | trunc 63 | trimSuffix "-" -}}
{{- end -}}
{{- end -}}
{{- end -}}


{{/*
Service name: <namespace>-<fullname>, truncated to 63 characters (a Service name
is a DNS-1035 label). The Ingress backend uses this too, so the two can't drift.
*/}}
{{- define "common.names.serviceName" -}}
{{- printf "%s-%s" .Release.Namespace (include "common.names.fullname" .) | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{/*
Container image: repository (required) and, when set, ":<tag>".
*/}}
{{- define "common.image" -}}
{{- $repo := required "common: deploy.image.repository must be set" .Values.deploy.image.repository -}}
{{- if .Values.deploy.image.tag -}}
{{- printf "%s:%s" $repo (toString .Values.deploy.image.tag) -}}
{{- else -}}
{{- $repo -}}
{{- end -}}
{{- end -}}

{{/*
Container port name: must be an IANA service name (lowercase letters, digits
and "-", at most 15 characters, starting and ending alphanumeric).
*/}}
{{- define "common.portName" -}}
{{- if not (regexMatch "^[a-z0-9]([a-z0-9-]{0,13}[a-z0-9])?$" . ) -}}
{{- fail (printf "common: deploy.containerPorts key %q is not a valid port name (lowercase letters, digits and '-', at most 15 characters)" .) -}}
{{- end -}}
{{- . -}}
{{- end -}}

{{/*
Standard labels
*/}}
{{- define "common.labels.standard" -}}
app.kubernetes.io/name: {{ include "common.names.name" . }}
helm.sh/chart: {{ include "common.names.chart" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
app.kubernetes.io/version: {{ include "common.labels.version" . | quote }}
{{- end -}}

{{/*
app.kubernetes.io/version: the image tag, else the chart's appVersion, else
"latest" (an untagged image is pulled as :latest). Made a valid label value:
any character other than a letter, digit, ".", "_" or "-" becomes "_" (a
digest's "@sha256:", a "+"), cut to 63 characters, and trimmed so it starts
and ends alphanumeric. Object metadata only, so a new tag restarts nothing
beyond what the image change itself does.
*/}}
{{- define "common.labels.version" -}}
{{- $version := toString (.Values.deploy.image.tag | default .Chart.AppVersion | default "latest") -}}
{{- $version = regexReplaceAll "[^A-Za-z0-9._-]" $version "_" | trunc 63 | trimAll "._-" -}}
{{- default "latest" $version -}}
{{- end -}}

{{/*
Pod-template labels: the standard labels minus helm.sh/chart and
app.kubernetes.io/version, which change with every chart release. Keeping them
off the pod template means a common release that does not change an app's spec
does not restart its pod.
*/}}
{{- define "common.labels.pod" -}}
app.kubernetes.io/name: {{ include "common.names.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end -}}

{{/*
Labels to use on deploy.spec.selector.matchLabels and svc.spec.selector
*/}}
{{- define "common.labels.matchLabels" -}}
app.kubernetes.io/name: {{ include "common.names.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end -}}

{{/*
Pod-template annotations: commonAnnotations, then deploy.podAnnotations (wins a
shared key), then one checksum/config-<key> per chart-owned ConfigMap (the
sha256 of its data), so a data change rolls the pod. Rendered as YAML; empty
when there is nothing to annotate, so the pod template gets no annotations key.
*/}}
{{- define "common.podAnnotations" -}}
{{- $out := dict -}}
{{- range $k, $v := .Values.commonAnnotations }}{{ $_ := set $out $k $v }}{{ end -}}
{{- range $k, $v := .Values.deploy.podAnnotations }}{{ $_ := set $out $k $v }}{{ end -}}
{{- range $name, $cm := .Values.configMaps }}{{ $_ := set $out (printf "checksum/config-%s" $name) (toYaml ($cm.data | default dict) | sha256sum) }}{{ end -}}
{{- if $out }}{{ toYaml $out }}{{ end -}}
{{- end -}}
