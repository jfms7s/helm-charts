{{/*
Chart name and version, for the helm.sh/chart label.
*/}}
{{- define "tompero-helm.chart" -}}
{{- printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{/*
Standard labels for a component. Pass (dict "context" $ "name" "server" "component" "server|storage").
*/}}
{{- define "tompero-helm.labels" -}}
{{ include "tompero-helm.podLabels" . }}
helm.sh/chart: {{ include "tompero-helm.chart" .context }}
{{- end -}}

{{/*
Pod-template labels: the standard labels minus helm.sh/chart, so a chart
release that does not change a workload's spec does not restart its pods.
Same arguments as tompero-helm.labels.
*/}}
{{- define "tompero-helm.podLabels" -}}
app.kubernetes.io/name: {{ .name }}
app.kubernetes.io/instance: {{ .context.Release.Name }}
app.kubernetes.io/component: {{ .component }}
app.kubernetes.io/part-of: tompero
app.kubernetes.io/managed-by: {{ .context.Release.Service }}
{{- end -}}

{{/*
Selector labels for a component. Kept separate from tompero-helm.labels because
selectors (Deployment matchLabels / Service selector) are immutable after
creation, so this must never gain chart-version-derived keys. Pass
(dict "context" $ "name" "server").
*/}}
{{- define "tompero-helm.selectorLabels" -}}
app.kubernetes.io/name: {{ .name }}
app.kubernetes.io/instance: {{ .context.Release.Name }}
{{- end -}}

{{/*
Name of the chart-owned Secret that holds the credential given as value.
*/}}
{{- define "tompero-helm.credentialsSecretName" -}}
{{- printf "%s-tompero-credentials" .Release.Name | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{/*
Secret data: DATABASE_URL, base64-encoded, when it is given as value (no
valueFrom). Renders nothing otherwise. Pass the root context.
*/}}
{{- define "tompero-helm.credentialsSecretData" -}}
{{- $db := .Values.server.databaseUrl | default dict -}}
{{- if and $db.value (not $db.valueFrom) }}
DATABASE_URL: {{ toString $db.value | b64enc | quote }}
{{- end -}}
{{- end -}}

{{/*
Pod-template annotation that rolls the server when DATABASE_URL, given as
value, changes (its env var points at the chart Secret, so the pod spec itself
would not change). Renders nothing when DATABASE_URL is not given as value.
The hash is unsalted: like any hash of a secret it can be brute-forced
offline, so give a value credential high entropy (or use valueFrom).
*/}}
{{- define "tompero-helm.credentialsChecksum" -}}
{{- with include "tompero-helm.credentialsSecretData" . -}}
annotations:
  checksum/credentials: {{ sha256sum . }}
{{- end -}}
{{- end -}}

{{/*
Render the DATABASE_URL env var's valueFrom body, e.g.
{{- include "tompero-helm.credentialEnv" $ | nindent N }}
A valueFrom (a standard corev1 EnvVarSource body, e.g. secretKeyRef) is passed
through; a value is read from the chart Secret, so it never appears in a
workload spec. Never emits both value and valueFrom on one EnvVar. Credentials
are never generated: Argo CD has no `lookup`, so a generated value would rotate
on every sync.
*/}}
{{- define "tompero-helm.credentialEnv" -}}
{{- $db := .Values.server.databaseUrl -}}
{{- if $db.valueFrom -}}
valueFrom: {{- toYaml $db.valueFrom | nindent 2 }}
{{- else -}}
valueFrom:
  secretKeyRef:
    name: {{ include "tompero-helm.credentialsSecretName" . }}
    key: DATABASE_URL
{{- end -}}
{{- end -}}
