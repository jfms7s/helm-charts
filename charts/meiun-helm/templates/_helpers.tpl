{{/*
Chart name and version, for the helm.sh/chart label.
*/}}
{{- define "meiun-helm.chart" -}}
{{- printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{/*
Base name for every resource: the release name when it already says meiun (release "meiun" -> meiun-api), else
<release>-meiun. 50 characters: the longest suffix, -postgres-data, still fits a 63-character name.
*/}}
{{- define "meiun-helm.fullname" -}}
{{- if contains "meiun" .Release.Name -}}
{{- .Release.Name | trunc 50 | trimSuffix "-" -}}
{{- else -}}
{{- printf "%s-meiun" .Release.Name | trunc 50 | trimSuffix "-" -}}
{{- end -}}
{{- end -}}

{{/*
Standard labels for a component. Pass (dict "context" $ "name" "api|worker|web|postgres" "component" "...").
*/}}
{{- define "meiun-helm.labels" -}}
{{ include "meiun-helm.podLabels" . }}
helm.sh/chart: {{ include "meiun-helm.chart" .context }}
{{- end -}}

{{/*
Pod-template labels: the standard labels minus helm.sh/chart, so a chart
release that does not change a workload's spec does not restart its pods.
Same arguments as meiun-helm.labels.
*/}}
{{- define "meiun-helm.podLabels" -}}
app.kubernetes.io/name: {{ .name }}
app.kubernetes.io/instance: {{ .context.Release.Name }}
app.kubernetes.io/component: {{ .component }}
app.kubernetes.io/part-of: meiun
app.kubernetes.io/managed-by: {{ .context.Release.Service }}
{{- end -}}

{{/*
Selector labels for a component: immutable after creation, so never chart-version-derived. Pass (dict "context" $ "name" "...").
*/}}
{{- define "meiun-helm.selectorLabels" -}}
app.kubernetes.io/name: {{ .name }}
app.kubernetes.io/instance: {{ .context.Release.Name }}
{{- end -}}

{{/*
Every credential a rendered workload reads, as Secret key -> its {value, valueFrom} map. Fills the dict passed as .out;
pass (dict "ctx" $ "out" (dict)). A credential is listed only under the conditions the templates read it, so a
disabled or unset optional one (whose default is CHANGE_ME or empty) never reaches the Secret. The Secret key is the
env var name; the in-chart Postgres password is one key, POSTGRES_PASSWORD, read as PGPASSWORD by the API and the worker.
*/}}
{{- define "meiun-helm.credentials" -}}
{{- $v := .ctx.Values -}}
{{- $_ := set .out "BETTER_AUTH_SECRET" ($v.betterAuthSecret | default dict) -}}
{{- if $v.postgres.enabled -}}
{{- $_ := set .out "POSTGRES_PASSWORD" ($v.postgres.password | default dict) -}}
{{- end -}}
{{- if include "meiun-helm.isSet" ($v.minds.localApiKey | default dict) -}}
{{- $_ := set .out "MEIUN_LOCAL_API_KEY" $v.minds.localApiKey -}}
{{- end -}}
{{- if include "meiun-helm.isSet" ($v.minds.anthropicApiKey | default dict) -}}
{{- $_ := set .out "ANTHROPIC_API_KEY" $v.minds.anthropicApiKey -}}
{{- end -}}
{{- if $v.oidc.issuer -}}
{{- $_ := set .out "OIDC_CLIENT_ID" ($v.oidc.clientId | default dict) -}}
{{- $_ := set .out "OIDC_CLIENT_SECRET" ($v.oidc.clientSecret | default dict) -}}
{{- end -}}
{{- if $v.vapid.subject -}}
{{- $_ := set .out "VAPID_PUBLIC_KEY" ($v.vapid.publicKey | default dict) -}}
{{- $_ := set .out "VAPID_PRIVATE_KEY" ($v.vapid.privateKey | default dict) -}}
{{- end -}}
{{- end -}}

{{/*
Name of the chart-owned Secret that holds every credential given as value.
*/}}
{{- define "meiun-helm.credentialsSecretName" -}}
{{- printf "%s-meiun-credentials" .Release.Name | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{/*
One credential value as the string the app receives. YAML numbers arrive as float64, so an integral one is printed as an
integer instead of in exponent form.
*/}}
{{- define "meiun-helm.credentialString" -}}
{{- $v := . | default "CHANGE_ME" -}}
{{- if and (kindIs "float64" $v) (eq $v (float64 (int64 $v))) -}}
{{- printf "%d" (int64 $v) -}}
{{- else -}}
{{- toString $v -}}
{{- end -}}
{{- end -}}

{{/*
Secret data: one base64 key per credential given as value (no valueFrom) and read by a rendered workload, sorted. Pass
(dict "ctx" $) for every credential, or add "keys" (a list of Secret keys) for just those. Renders nothing when none of
them uses value.
*/}}
{{- define "meiun-helm.credentialsSecretData" -}}
{{- $creds := dict -}}
{{- include "meiun-helm.credentials" (dict "ctx" .ctx "out" $creds) -}}
{{- $only := .keys | default (keys $creds) -}}
{{- range $key := keys $creds | sortAlpha -}}
{{- $cred := get $creds $key -}}
{{- if and (has $key $only) (not $cred.valueFrom) }}
{{ $key }}: {{ include "meiun-helm.credentialString" $cred.value | b64enc | quote }}
{{- end -}}
{{- end -}}
{{- end -}}

{{/*
Pod-template annotations that roll a workload when one of the credentials it reads changes while given as value (its env
var points at the chart Secret, so the pod spec itself would not change). Pass (dict "ctx" $ "keys" (list ...)) with the
Secret keys the workload reads. Renders nothing when none of them uses value. The hash is unsalted: like any hash of a
secret it can be brute-forced offline, so give value credentials high entropy (or use valueFrom).
*/}}
{{- define "meiun-helm.credentialsChecksum" -}}
{{- with include "meiun-helm.credentialsSecretData" . -}}
annotations:
  checksum/credentials: {{ sha256sum . }}
{{- end -}}
{{- end -}}

{{/*
An env var's valueFrom body for one credential, by its Secret key, e.g.
{{- include "meiun-helm.credentialEnv" (dict "ctx" $ "key" "POSTGRES_PASSWORD") | nindent N }}
A credential's own valueFrom is passed through; a credential given as value is read from the chart Secret, so it never
appears in a workload spec. Never emits both value and valueFrom on one EnvVar. The key must be one the chart reads
under the current values.
*/}}
{{- define "meiun-helm.credentialEnv" -}}
{{- $creds := dict -}}
{{- include "meiun-helm.credentials" (dict "ctx" .ctx "out" $creds) -}}
{{- if not (hasKey $creds .key) -}}
{{- fail (printf "meiun-helm: unknown credential key %s" .key) -}}
{{- end -}}
{{- $cred := get $creds .key -}}
{{- if $cred.valueFrom -}}
valueFrom: {{- toYaml $cred.valueFrom | nindent 2 }}
{{- else -}}
valueFrom:
  secretKeyRef:
    name: {{ include "meiun-helm.credentialsSecretName" .ctx }}
    key: {{ .key }}
{{- end -}}
{{- end -}}

{{/*
A plain value as an env string. Helm reads an unquoted number from a values file as float64, which would print a large
integer as 2e+06: whole numbers print as integers, anything else as-is.
*/}}
{{- define "meiun-helm.envString" -}}
{{- if and (or (kindIs "float64" .) (kindIs "int64" .) (kindIs "int" .)) (eq (float64 .) (floor .)) -}}
{{- int64 . | toString -}}
{{- else -}}
{{- toString . -}}
{{- end -}}
{{- end -}}

{{/*
Whether a {value, valueFrom} map is set (a valueFrom, or a value other than "" and CHANGE_ME).
*/}}
{{- define "meiun-helm.isSet" -}}
{{- if or .valueFrom (and .value (ne (toString .value) "CHANGE_ME")) -}}true{{- end -}}
{{- end -}}

{{/*
Every chart-wide render-time guard. The api, worker and postgres templates include it, so no part renders with a
placeholder credential, no host, or a database that would not survive a restart.
*/}}
{{- define "meiun-helm.validate" -}}
{{- $ := . -}}
{{- if not $.Values.host -}}
  {{- fail "meiun-helm: host must be set (the app's one public hostname)" -}}
{{- end -}}
{{- if not (regexMatch "^[a-z0-9]([-a-z0-9]*[a-z0-9])?(\\.[a-z0-9]([-a-z0-9]*[a-z0-9])?)*$" $.Values.host) -}}
  {{- fail (printf "meiun-helm: host must be a bare lower-case hostname, no scheme, port or path (got %q)" $.Values.host) -}}
{{- end -}}
{{- if not (include "meiun-helm.isSet" $.Values.betterAuthSecret) -}}
  {{- fail "meiun-helm: betterAuthSecret must be set (value or valueFrom)" -}}
{{- end -}}
{{- if and (not $.Values.betterAuthSecret.valueFrom) (lt (len ($.Values.betterAuthSecret.value | default "")) 32) -}}
  {{- fail "meiun-helm: betterAuthSecret must be at least 32 characters" -}}
{{- end -}}
{{- if $.Values.postgres.enabled -}}
  {{- if not (include "meiun-helm.isSet" $.Values.postgres.password) -}}
    {{- fail "meiun-helm: postgres.password must be set (value or valueFrom)" -}}
  {{- end -}}
  {{- if or (not $.Values.postgres.persistence.volume) (hasKey $.Values.postgres.persistence.volume "emptyDir") -}}
    {{- fail "meiun-helm: postgres.persistence.volume must be persistent storage, not emptyDir" -}}
  {{- end -}}
{{- else if not $.Values.database.url -}}
  {{- fail "meiun-helm: database.url must be set when postgres.enabled is false" -}}
{{- end -}}
{{- range $key := list "tokensPerDay" "globalTokensPerDay" -}}
  {{- with index $.Values.minds $key -}}
    {{- if not (regexMatch "^[0-9]+$" (include "meiun-helm.envString" .)) -}}
      {{- fail (printf "meiun-helm: minds.%s must be a whole number of tokens (got %v)" $key .) -}}
    {{- end -}}
  {{- end -}}
{{- end -}}
{{- with include "meiun-helm.maxVillagesPerOwner" $ -}}
  {{- if not (regexMatch "^[0-9]+$" .) -}}
    {{- fail (printf "meiun-helm: api.maxVillagesPerOwner must be a whole number, 0 for no cap (got %v)" .) -}}
  {{- end -}}
{{- end -}}
{{- $oidc := list $.Values.oidc.issuer (include "meiun-helm.isSet" $.Values.oidc.clientId) (include "meiun-helm.isSet" $.Values.oidc.clientSecret) | compact | len -}}
{{- if and (ne $oidc 0) (ne $oidc 3) -}}
  {{- fail "meiun-helm: oidc.issuer, oidc.clientId and oidc.clientSecret must be set together, or none" -}}
{{- end -}}
{{- $vapid := list $.Values.vapid.subject (include "meiun-helm.isSet" $.Values.vapid.publicKey) (include "meiun-helm.isSet" $.Values.vapid.privateKey) | compact | len -}}
{{- if and (ne $vapid 0) (ne $vapid 3) -}}
  {{- fail "meiun-helm: vapid.subject, vapid.publicKey and vapid.privateKey must be set together, or none" -}}
{{- end -}}
{{- end -}}

{{/*
The env both the API and the worker need: the database and the minds' routes. One helper so the two never disagree.
*/}}
{{- define "meiun-helm.sharedEnv" -}}
{{- $ := . -}}
- name: NODE_ENV
  value: "production"
{{- if $.Values.postgres.enabled }}
- name: DATABASE_URL
  value: {{ printf "postgres://%s@%s-postgres:5432/%s" $.Values.postgres.user (include "meiun-helm.fullname" $) $.Values.postgres.db | quote }}
- name: PGPASSWORD
  {{- include "meiun-helm.credentialEnv" (dict "ctx" $ "key" "POSTGRES_PASSWORD") | nindent 2 }}
{{- else }}
- name: DATABASE_URL
  value: {{ $.Values.database.url | quote }}
{{- end }}
- name: METRICS_PORT
  value: {{ $.Values.metrics.port | quote }}
{{- range $name, $key := dict "MEIUN_LOCAL_BASE_URL" "localBaseUrl" "MEIUN_LOCAL_MODEL" "localModel" "MEIUN_HOSTED_MODEL" "hostedModel" "MEIUN_TOKENS_PER_DAY" "tokensPerDay" "MEIUN_GLOBAL_TOKENS_PER_DAY" "globalTokensPerDay" }}
{{- with (index $.Values.minds $key) }}
- name: {{ $name }}
  value: {{ include "meiun-helm.envString" . | quote }}
{{- end }}
{{- end }}
{{- if include "meiun-helm.isSet" $.Values.minds.localApiKey }}
- name: MEIUN_LOCAL_API_KEY
  {{- include "meiun-helm.credentialEnv" (dict "ctx" $ "key" "MEIUN_LOCAL_API_KEY") | nindent 2 }}
{{- end }}
{{- if include "meiun-helm.isSet" $.Values.minds.anthropicApiKey }}
- name: ANTHROPIC_API_KEY
  {{- include "meiun-helm.credentialEnv" (dict "ctx" $ "key" "ANTHROPIC_API_KEY") | nindent 2 }}
{{- end }}
{{- end -}}

{{/*
api.maxVillagesPerOwner as an env string, or empty when it is unset (null or ""). 0 is kept: it turns the cap off.
*/}}
{{- define "meiun-helm.maxVillagesPerOwner" -}}
{{- $v := .Values.api.maxVillagesPerOwner -}}
{{- if not (or (kindIs "invalid" $v) (and (kindIs "string" $v) (eq $v ""))) -}}
{{- include "meiun-helm.envString" $v -}}
{{- end -}}
{{- end -}}

{{/*
A workload's extraEnv entries, each {name, value} or {name, valueFrom}: valueFrom (a corev1 EnvVarSource body) wins
and is passed through unchanged, so an extra variable can come from a Secret. Pass the list.
*/}}
{{- define "meiun-helm.extraEnv" -}}
{{- range . }}
- name: {{ .name }}
{{- if .valueFrom }}
  valueFrom: {{- toYaml .valueFrom | nindent 4 }}
{{- else }}
  value: {{ .value | quote }}
{{- end }}
{{- end }}
{{- end -}}

{{/*
The hardened container securityContext the API, the worker and the web app share.
*/}}
{{- define "meiun-helm.containerSecurityContext" -}}
allowPrivilegeEscalation: false
readOnlyRootFilesystem: true
capabilities:
  drop:
    - ALL
{{- end -}}
