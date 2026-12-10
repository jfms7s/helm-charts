{{/*
Chart name and version, for the helm.sh/chart label.
*/}}
{{- define "tradelab-helm.chart" -}}
{{- printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{/*
Standard labels for a component. Pass (dict "context" $ "name" "tradelab" "component" "app|storage|backup").
*/}}
{{- define "tradelab-helm.labels" -}}
{{ include "tradelab-helm.podLabels" . }}
helm.sh/chart: {{ include "tradelab-helm.chart" .context }}
{{- end -}}

{{/*
Pod-template labels: the standard labels minus helm.sh/chart, so a chart
release that does not change a workload's spec does not restart its pods.
Same arguments as tradelab-helm.labels.
*/}}
{{- define "tradelab-helm.podLabels" -}}
app.kubernetes.io/name: {{ .name }}
app.kubernetes.io/instance: {{ .context.Release.Name }}
app.kubernetes.io/component: {{ .component }}
app.kubernetes.io/part-of: tradelab
app.kubernetes.io/managed-by: {{ .context.Release.Service }}
{{- end -}}

{{/*
Selector labels for a component. Kept separate from tradelab-helm.labels because
selectors (Deployment matchLabels / Service selector) are immutable after
creation, so this must never gain chart-version-derived keys. The backup Job's
pod affinity selects the app pod by these. Pass (dict "context" $ "name" "tradelab").
*/}}
{{- define "tradelab-helm.selectorLabels" -}}
app.kubernetes.io/name: {{ .name }}
app.kubernetes.io/instance: {{ .context.Release.Name }}
{{- end -}}

{{/*
Fails unless host is empty or a bare DNS name. The app's Host check compares
names only, so a scheme, port, path, wildcard or whitespace would make `serve`
exit at start (the api crash-loops) while the Ingress still accepts it.
*/}}
{{- define "tradelab-helm.checkHost" -}}
{{- if and .Values.host (regexMatch "[:/*[:space:]]" .Values.host) }}
{{- fail (printf "tradelab-helm: host must be a bare DNS name such as tradelab.example.com (no scheme, port, path, wildcard or whitespace), got %q" .Values.host) }}
{{- end }}
{{- end -}}

{{/*
Fails unless ollama.url is empty or an http:// or https:// URL with a host
and no whitespace. The app reads it only at its first LLM call, so a bad value
would otherwise surface long after the deploy.
*/}}
{{- define "tradelab-helm.checkOllamaUrl" -}}
{{- with .Values.ollama.url }}
{{- if or (regexMatch "[[:space:]]" .) (not (regexMatch "^https?://[^/?#:@[:space:]]" .)) }}
{{- fail (printf "tradelab-helm: ollama.url must be an http:// or https:// URL with a host and no whitespace, such as http://192.168.10.11:11434, got %q" .) }}
{{- end }}
{{- end }}
{{- end -}}

{{/*
TRADELAB_OLLAMA_URL from ollama.url, for the api, worker and live. Renders
nothing while ollama.url is empty (the app then uses its own default).
*/}}
{{- define "tradelab-helm.ollamaEnv" -}}
{{- with .Values.ollama.url -}}
- name: TRADELAB_OLLAMA_URL
  value: {{ . | quote }}
{{- end }}
{{- end -}}

{{/*
An emptyDir volume source, with sizeLimit when the given limit is set.
Pass (dict "sizeLimit" <value or "">).
*/}}
{{- define "tradelab-helm.emptyDir" -}}
{{- if .sizeLimit -}}
emptyDir:
  sizeLimit: {{ .sizeLimit | quote }}
{{- else -}}
emptyDir: {}
{{- end -}}
{{- end -}}

{{/*
The pod security context, with seLinuxOptions.level from seLinuxLevel when set.
The app pod and the backup Job use the same one, so the Job never relabels the
shared data volume.
*/}}
{{- define "tradelab-helm.podSecurityContext" -}}
{{- $psc := deepCopy (.Values.podSecurityContext | default dict) }}
{{- if .Values.seLinuxLevel }}
{{- $se := deepCopy ($psc.seLinuxOptions | default dict) }}
{{- $_ := set $se "level" .Values.seLinuxLevel }}
{{- $_ := set $psc "seLinuxOptions" $se }}
{{- end }}
{{- toYaml $psc }}
{{- end -}}

{{/*
The data volume (`name: data`); fails without persistence.volume.
*/}}
{{- define "tradelab-helm.dataVolume" -}}
- name: data
  {{- if .Values.persistence.volume }}
  {{- toYaml .Values.persistence.volume | nindent 2 }}
  {{- else }}
  {{- fail "tradelab-helm: set persistence.volume (or persistence.claim.size and point volume at <release>-tradelab-data)" }}
  {{- end }}
{{- end -}}

{{/*
The /data mount, with the subPath when set.
*/}}
{{- define "tradelab-helm.dataMount" -}}
- name: data
  mountPath: /data
  {{- with .Values.persistence.subPath }}
  subPath: {{ . }}
  {{- end }}
{{- end -}}

{{/*
The Alpaca keys from alpaca.existingSecret, for the worker and live only.
Include it only when alpaca.existingSecret is set.
*/}}
{{- define "tradelab-helm.alpacaEnv" -}}
{{- with .Values.alpaca.existingSecret -}}
- name: APCA_API_KEY_ID
  valueFrom:
    secretKeyRef:
      name: {{ . }}
      key: APCA_API_KEY_ID
- name: APCA_API_SECRET_KEY
  valueFrom:
    secretKeyRef:
      name: {{ . }}
      key: APCA_API_SECRET_KEY
{{- end }}
{{- end -}}

{{/*
The worker or live container: the same image and env, told apart by its args and
its values (worker.* or live.*). Pass (dict "context" $ "name" "worker|live").
*/}}
{{- define "tradelab-helm.marketContainer" -}}
{{- if not (has .name (list "worker" "live")) -}}
{{- fail (printf "tradelab-helm.marketContainer: name must be worker or live (got %q)" .name) -}}
{{- end -}}
{{- $ctx := .context -}}
{{- $values := index $ctx.Values .name -}}
- name: {{ .name }}
  image: {{ printf "%s:%s" $ctx.Values.image.repository $ctx.Values.image.tag }}
  imagePullPolicy: {{ $ctx.Values.image.pullPolicy }}
  args: [{{ .name }}]
  env:
    - name: TRADELAB_DATA_DIR
      value: /data
    - name: TRADELAB_ALPACA_REQUESTS_PER_MINUTE
      value: {{ $values.requestsPerMinute | quote }}
    {{- if $ctx.Values.ollama.url }}
    {{- include "tradelab-helm.ollamaEnv" $ctx | nindent 4 }}
    {{- end }}
    {{- if $ctx.Values.alpaca.existingSecret }}
    {{- include "tradelab-helm.alpacaEnv" $ctx | nindent 4 }}
    {{- end }}
  volumeMounts:
    {{- include "tradelab-helm.dataMount" $ctx | nindent 4 }}
    - name: tmp
      mountPath: /tmp
  resources:
    {{- toYaml $values.resources | nindent 4 }}
  securityContext:
    {{- toYaml $ctx.Values.securityContext | nindent 4 }}
{{- end -}}
