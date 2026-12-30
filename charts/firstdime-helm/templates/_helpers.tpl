{{/*
Chart name and version, for the helm.sh/chart label.
*/}}
{{- define "firstdime-helm.chart" -}}
{{- printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{/*
Base name for every resource: the release name when it already says firstdime
(release "firstdime" -> firstdime-api), else <release>-firstdime. Replaces the
pre-0.7.0 "<release>-<chart>-<x>" scheme, which doubled the name.
50, not 63: the longest Service suffix, -frankfurter, still fits in a
63-character DNS label. (PVC names are DNS subdomains, 253 characters.)
*/}}
{{- define "firstdime-helm.fullname" -}}
{{- if contains "firstdime" .Release.Name -}}
{{- .Release.Name | trunc 50 | trimSuffix "-" -}}
{{- else -}}
{{- printf "%s-firstdime" .Release.Name | trunc 50 | trimSuffix "-" -}}
{{- end -}}
{{- end -}}

{{/*
"true" when SMTP is configured (smtp.url has a value or a valueFrom), else
empty. The one test behind the api's EMAIL_CONFIGURED, the worker's SMTP_URL
and SMTP_FROM, and the smtp.from guard. Use: if include "firstdime-helm.smtpEnabled" $
*/}}
{{- define "firstdime-helm.smtpEnabled" -}}
{{- if or .Values.smtp.url.value .Values.smtp.url.valueFrom -}}true{{- end -}}
{{- end -}}

{{/*
Standard labels for a component. Pass (dict "context" $ "name" <workload> "component" <role>):
name is the workload (api, web, worker, bank-sync, nats, sqld, postgres, frankfurter, an exporter,
a Job, or a claim's slug) and component its role (api, frontend, worker, bank-sync, message-bus,
database, exchange-rates, metrics, backup, migration, storage).
*/}}
{{- define "firstdime-helm.labels" -}}
app.kubernetes.io/name: {{ .name }}
app.kubernetes.io/instance: {{ .context.Release.Name }}
app.kubernetes.io/component: {{ .component }}
app.kubernetes.io/part-of: firstdime
app.kubernetes.io/managed-by: {{ .context.Release.Service }}
helm.sh/chart: {{ include "firstdime-helm.chart" .context }}
{{- end -}}

{{/*
Labels for a pod template: firstdime-helm.labels without helm.sh/chart. Pod
templates must not change on a chart bump, so a release that leaves a
workload's spec alone does not restart it. Same arguments as firstdime-helm.labels.
*/}}
{{- define "firstdime-helm.podLabels" -}}
app.kubernetes.io/name: {{ .name }}
app.kubernetes.io/instance: {{ .context.Release.Name }}
app.kubernetes.io/component: {{ .component }}
app.kubernetes.io/part-of: firstdime
app.kubernetes.io/managed-by: {{ .context.Release.Service }}
{{- end -}}

{{/*
Host name of the chart's Postgres Service.
*/}}
{{- define "firstdime-helm.postgresHost" -}}
{{- printf "%s-postgres" (include "firstdime-helm.fullname" .) -}}
{{- end -}}

{{/*
Selector labels for a component. Kept separate from
firstdime-helm.labels because selectors (Deployment
matchLabels / Service selector) are immutable after creation, so this must
never gain chart-version-derived keys. Pass
(dict "context" $ "name" "api|web|worker|nats").
*/}}
{{- define "firstdime-helm.selectorLabels" -}}
app.kubernetes.io/name: {{ .name }}
app.kubernetes.io/instance: {{ .context.Release.Name }}
{{- end -}}

{{/*
Every credential the chart's workloads read, as Secret key (the env var name)
-> its {value, valueFrom} map. Fills the dict passed as .out; pass
(dict "ctx" $ "out" (dict)). A credential of an optional component is listed
only while that component renders (bankSync.enabled; smtp via smtpEnabled), so
a disabled component's defaults never reach the Secret.
*/}}
{{- define "firstdime-helm.credentials" -}}
{{- $v := .ctx.Values -}}
{{- $_ := set .out "SESSION_COOKIE_SECRET" ($v.sessionCookieSecret | default dict) -}}
{{- $_ := set .out "APP_ENCRYPTION_KEY" ($v.appEncryptionKey | default dict) -}}
{{- if $v.bankSync.enabled -}}
{{- $_ := set .out "BANK_SYNC_EB_APP_ID" ($v.bankSync.ebAppId | default dict) -}}
{{- $_ := set .out "BANK_SYNC_FD_TOKEN" ($v.bankSync.fdToken | default dict) -}}
{{- $_ := set .out "BANK_SYNC_ADMIN_PASSWORD_HASH" ($v.bankSync.adminPasswordHash | default dict) -}}
{{- $_ := set .out "BANK_SYNC_SESSION_SECRET" ($v.bankSync.sessionSecret | default dict) -}}
{{- end -}}
{{- if include "firstdime-helm.smtpEnabled" .ctx -}}
{{- $_ := set .out "SMTP_URL" ($v.smtp.url | default dict) -}}
{{- $_ := set .out "SMTP_FROM" ($v.smtp.from | default dict) -}}
{{- end -}}
{{- end -}}

{{/*
Name of the chart-owned Secret that holds every credential given as value.
*/}}
{{- define "firstdime-helm.credentialsSecretName" -}}
{{- printf "%s-firstdime-credentials" .Release.Name | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{/*
One credential value as the string the app receives. YAML numbers arrive as
float64, so an integral one is printed as an integer instead of in exponent
form. Missing or empty becomes CHANGE_ME (the required-credential guards
reject that before it can render).
*/}}
{{- define "firstdime-helm.credentialString" -}}
{{- $v := . | default "CHANGE_ME" -}}
{{- if and (kindIs "float64" $v) (eq $v (float64 (int64 $v))) -}}
{{- printf "%d" (int64 $v) -}}
{{- else -}}
{{- toString $v -}}
{{- end -}}
{{- end -}}

{{/*
Secret data: one base64 key per credential given as value (no valueFrom),
sorted. Pass (dict "ctx" $) for every credential, or add "keys" (a list of
Secret keys) for just those. Renders nothing when none of them uses value.
*/}}
{{- define "firstdime-helm.credentialsSecretData" -}}
{{- $creds := dict -}}
{{- include "firstdime-helm.credentials" (dict "ctx" .ctx "out" $creds) -}}
{{- $only := .keys | default (keys $creds) -}}
{{- range $key := keys $creds | sortAlpha -}}
{{- $cred := get $creds $key -}}
{{- if and (has $key $only) (not $cred.valueFrom) }}
{{ $key }}: {{ include "firstdime-helm.credentialString" $cred.value | b64enc | quote }}
{{- end -}}
{{- end -}}
{{- end -}}

{{/*
Pod-template annotation that rolls a workload when one of the credentials it
reads changes while given as value (its env var points at the chart Secret,
so the pod spec itself would not change). Pass (dict "ctx" $ "keys" (list
...)) with the Secret keys the workload reads. Renders nothing when none of
them uses value. The hash is unsalted: like any hash of a secret it can be
brute-forced offline, so give value credentials high entropy (or use
valueFrom).
*/}}
{{- define "firstdime-helm.credentialsChecksum" -}}
{{- with include "firstdime-helm.credentialsSecretData" . -}}
annotations:
  checksum/credentials: {{ sha256sum . }}
{{- end -}}
{{- end -}}

{{/*
Render an env var's valueFrom body for one credential, by its Secret key, e.g.
{{- include "firstdime-helm.credentialEnv" (dict "ctx" $ "key" "SESSION_COOKIE_SECRET") | nindent N }}
A credential's own valueFrom (a standard corev1 EnvVarSource body, e.g.
secretKeyRef) is passed through; a credential given as value is read from the
chart Secret, so it never appears in a workload spec. Never emits both value
and valueFrom on one EnvVar. Fails on a key that is not a credential of a
rendered component. Credentials are never generated: Argo CD does not support
Helm's `lookup`, so a generated value would rotate on every sync; callers
pin one explicitly.
*/}}
{{- define "firstdime-helm.credentialEnv" -}}
{{- $creds := dict -}}
{{- include "firstdime-helm.credentials" (dict "ctx" .ctx "out" $creds) -}}
{{- if not (hasKey $creds .key) -}}
{{- fail (printf "firstdime-helm: unknown credential key %s" .key) -}}
{{- end -}}
{{- $cred := get $creds .key -}}
{{- if $cred.valueFrom -}}
valueFrom: {{- toYaml $cred.valueFrom | nindent 2 }}
{{- else -}}
valueFrom:
  secretKeyRef:
    name: {{ include "firstdime-helm.credentialsSecretName" .ctx }}
    key: {{ .key }}
{{- end -}}
{{- end -}}

{{/*
Fail the render if a required {value, valueFrom} credential is not properly set:
no valueFrom, and a value that is missing, null, blank, whitespace or CHANGE_ME.
A null or missing credential map fails too.
Pass: (dict "credentialName" "sessionCookieSecret" "credential" .Values.sessionCookieSecret)
*/}}
{{- define "firstdime-helm.requiredCredential" -}}
{{- $cred := .credential | default dict -}}
{{- $v := trim (toString ($cred.value | default "")) -}}
{{- if and (or (eq $v "") (eq $v "CHANGE_ME")) (not $cred.valueFrom) -}}
  {{- fail (printf "firstdime-helm: %s must be set (value or valueFrom)" .credentialName) -}}
{{- end -}}
{{- end -}}

{{/*
Name of a component's chart-created PVC: persistence.claim.name, else
<fullname>-<component>-data (bankSync -> bank-sync). pvc.yaml names the claim
with this and dataVolume mounts it, so the two always match.
Pass (dict "context" $ "component" "sqld|nats|frankfurter|bankSync").
*/}}
{{- define "firstdime-helm.claimName" -}}
{{- $claim := (index .context.Values .component).persistence.claim | default dict -}}
{{- $claim.name | default (printf "%s-%s-data" (include "firstdime-helm.fullname" .context) (kebabcase .component)) -}}
{{- end -}}

{{/*
A component's data volume source, as YAML (no `name`): persistence.volume when
set (an explicit volume wins), else the chart's own claim when
persistence.claim.storageClassName is set, else nothing. Same arguments as
firstdime-helm.claimName. Guards check this effective volume via fromYaml.
*/}}
{{- define "firstdime-helm.dataVolume" -}}
{{- $persistence := (index .context.Values .component).persistence -}}
{{- if $persistence.volume -}}
{{- toYaml $persistence.volume -}}
{{- else if ($persistence.claim | default dict).storageClassName -}}
persistentVolumeClaim:
  claimName: {{ include "firstdime-helm.claimName" . | quote }}
{{- end -}}
{{- end -}}

{{/*
Fail the render unless a volume source is persistent storage: it must be set
and not an emptyDir (and, with noHostPath, not a hostPath either).
Pass: (dict "volume" .Values.sqld.persistence.volume "message" "sqld.persistence.volume must be ...")
and "noHostPath" true for a volume that several pods on different nodes share.
*/}}
{{- define "firstdime-helm.requirePersistentVolume" -}}
{{- $msg := printf "firstdime-helm: %s" .message -}}
{{- if not .volume -}}
  {{- fail $msg -}}
{{- else if hasKey .volume "emptyDir" -}}
  {{- fail (printf "%s (emptyDir is not persistent)" $msg) -}}
{{- else if and .noHostPath (hasKey .volume "hostPath") -}}
  {{- fail (printf "%s (hostPath is not shared between nodes)" $msg) -}}
{{- end -}}
{{- end -}}

{{/*
Validate that an origin is a valid URL (^https?://[^/]+$). originName is the
values key it came from (an override, or the ingress host it was derived from).
Pass: (dict "originName" "webOrigin" "origin" .Values.webOrigin)
*/}}
{{- define "firstdime-helm.validateOrigin" -}}
{{- if and (.origin) (not (regexMatch "^https?://[^/]+$" .origin)) -}}
  {{- fail (printf "firstdime-helm: %s must be a valid origin (e.g. https://example.com, got %q)" .originName .origin) -}}
{{- end -}}
{{- end -}}

{{/*
Resolve one origin: the override if set, else https://<ingress.<component>.host>
if that host is set, else "". A non-empty result is validated, the message
naming the key it came from. Use the webOrigin/apiOrigin wrappers below.
Pass: (dict "context" $ "override" "webOrigin" "component" "web")
*/}}
{{- define "firstdime-helm.resolveOrigin" -}}
{{- $values := .context.Values -}}
{{- $origin := toString (index $values .override | default "") -}}
{{- $source := .override -}}
{{- if not $origin -}}
  {{- $host := toString (dig .component "host" "" ($values.ingress | default dict)) -}}
  {{- if $host -}}
    {{- $origin = printf "https://%s" $host -}}
    {{- $source = printf "ingress.%s.host" .component -}}
  {{- end -}}
{{- end -}}
{{- include "firstdime-helm.validateOrigin" (dict "originName" $source "origin" $origin) -}}
{{- $origin -}}
{{- end -}}

{{/*
WEB_ORIGIN for the api and the worker (CORS, session cookies): webOrigin, else
https://<ingress.web.host>. Empty when neither is set: leave the env var out.
*/}}
{{- define "firstdime-helm.webOrigin" -}}
{{- include "firstdime-helm.resolveOrigin" (dict "context" . "override" "webOrigin" "component" "web") -}}
{{- end -}}

{{/*
API_ORIGIN for the web frontend: apiOrigin, else https://<ingress.api.host>.
Empty when neither is set: leave the env var out.
*/}}
{{- define "firstdime-helm.apiOrigin" -}}
{{- include "firstdime-helm.resolveOrigin" (dict "context" . "override" "apiOrigin" "component" "api") -}}
{{- end -}}

{{/*
Values that were renamed: a leftover old key fails the render with its new name
instead of being silently ignored. Included by both validate helpers, so it runs
whether or not bankSync is enabled.
*/}}
{{- define "firstdime-helm.renamedValues" -}}
{{- if hasKey (.Values.bankSync | default dict) "bmToken" -}}
  {{- fail "firstdime-helm: bankSync.bmToken was renamed to bankSync.fdToken (0.8.0)" -}}
{{- end -}}
{{- if hasKey .Values "database" -}}
  {{- fail "firstdime-helm: database.url and database.authToken were removed in 0.10.0: api and worker read DATABASE_URL from postgres.existingSecret" -}}
{{- end -}}
{{- end -}}

{{/*
Every chart-wide render-time guard, in one place. The api, web, worker,
postgres StatefulSet, backup CronJob and copy Job templates all include it, so none can ever render on its own with a placeholder
credential, a missing database, an unshared attachments volume or a bad origin.
*/}}
{{- define "firstdime-helm.validate" -}}
{{- $ := . -}}
{{- include "firstdime-helm.renamedValues" $ }}
{{- if not $.Values.postgres.existingSecret -}}
  {{- fail "firstdime-helm: postgres.existingSecret must name a Secret with keys POSTGRES_PASSWORD and DATABASE_URL" -}}
{{- end -}}
{{- range $name := list "api" "web" -}}
  {{- $r := toString (index $.Values $name).replicas -}}
  {{- if not (regexMatch "^[0-9]+$" $r) -}}
    {{- fail (printf "firstdime-helm: %s.replicas must be a whole number, 0 or more (0 stops it; got %s)" $name $r) -}}
  {{- end -}}
{{- end -}}
{{- if not (has (toString $.Values.worker.replicas) (list "0" "1")) -}}
  {{- fail "firstdime-helm: worker.replicas must be 0 or 1 (the worker runs the scheduler and the outbox relay: never two)" -}}
{{- end -}}
{{- if not (kindIs "bool" $.Values.worker.jobsEnabled) -}}
  {{- fail (printf "firstdime-helm: worker.jobsEnabled must be true or false (got %v)" $.Values.worker.jobsEnabled) -}}
{{- end -}}
{{- include "firstdime-helm.requiredCredential" (dict "credentialName" "sessionCookieSecret" "credential" $.Values.sessionCookieSecret) }}
{{- include "firstdime-helm.requiredCredential" (dict "credentialName" "appEncryptionKey" "credential" $.Values.appEncryptionKey) }}
{{- if not ($.Values.ingress | default dict).enabled -}}
  {{- $missing := list -}}
  {{- range $key := list "webOrigin" "apiOrigin" -}}
    {{- if not (index $.Values $key) -}}{{- $missing = append $missing $key -}}{{- end -}}
  {{- end -}}
  {{- if $missing -}}
    {{- fail (printf "firstdime-helm: set webOrigin and apiOrigin when ingress.enabled=false (the ingress hosts are not served, so no origin can be derived from them; missing: %s)" (join ", " $missing)) -}}
  {{- end -}}
{{- end -}}
{{- $_ := include "firstdime-helm.webOrigin" $ -}}
{{- $_ = include "firstdime-helm.apiOrigin" $ -}}
{{- if include "firstdime-helm.smtpEnabled" $ -}}
  {{- if and (or (eq ($.Values.smtp.from.value | default "") "") (eq ($.Values.smtp.from.value | default "") "CHANGE_ME")) (not $.Values.smtp.from.valueFrom) -}}
    {{- fail "firstdime-helm: smtp.from must be set when smtp.url is configured" -}}
  {{- end -}}
{{- end -}}
{{- include "firstdime-helm.requirePersistentVolume" (dict "volume" $.Values.attachments.volume "noHostPath" true "message" "attachments.volume must be a volume shared by the api and the worker (e.g. nfs: or a ReadWriteMany persistentVolumeClaim)") }}
{{- end -}}

{{/*
bank-sync's render-time guards (bankSync.enabled only): every value it can't
start without, checked here so a misconfigured release fails at render rather
than as a crash-looping pod.
*/}}
{{- define "firstdime-helm.bankSyncValidate" -}}
{{- $ := . -}}
{{- include "firstdime-helm.renamedValues" $ }}
{{- $bs := $.Values.bankSync -}}
{{- if not (has (toString $bs.replicas) (list "0" "1")) -}}
  {{- fail "firstdime-helm: bankSync.replicas must be 0 or 1 (startup clears the run lease a previous pod left: never two)" -}}
{{- end -}}
{{- if not $bs.host -}}
  {{- fail "firstdime-helm: bankSync.host must be set (the admin page's ingress host; BANK_SYNC_PUBLIC_URL is https://<host>)" -}}
{{- end -}}
{{- if not (regexMatch "^[a-z0-9]([-a-z0-9]*[a-z0-9])?(\\.[a-z0-9]([-a-z0-9]*[a-z0-9])?)*$" $bs.host) -}}
  {{- fail (printf "firstdime-helm: bankSync.host must be a bare lower-case hostname, no scheme, port or path (got %q)" $bs.host) -}}
{{- end -}}
{{- $dataVolume := fromYaml (include "firstdime-helm.dataVolume" (dict "context" $ "component" "bankSync")) -}}
{{- if or (not $dataVolume) (hasKey $dataVolume "emptyDir") -}}
  {{- fail "firstdime-helm: bankSync.persistence.volume must be persistent storage, not emptyDir (its SQLite database lives there), or empty with bankSync.persistence.claim set" -}}
{{- end -}}
{{- if or (not $bs.privateKeySecret.name) (not $bs.privateKeySecret.key) -}}
  {{- fail "firstdime-helm: bankSync.privateKeySecret.name and .key must be set (the Secret holding the Enable Banking private key)" -}}
{{- end -}}
{{- include "firstdime-helm.requiredCredential" (dict "credentialName" "bankSync.ebAppId" "credential" $bs.ebAppId) }}
{{- include "firstdime-helm.requiredCredential" (dict "credentialName" "bankSync.fdToken" "credential" $bs.fdToken) }}
{{- include "firstdime-helm.requiredCredential" (dict "credentialName" "bankSync.adminPasswordHash" "credential" $bs.adminPasswordHash) }}
{{- include "firstdime-helm.requiredCredential" (dict "credentialName" "bankSync.sessionSecret" "credential" $bs.sessionSecret) }}
{{- if and (not $bs.sessionSecret.valueFrom) (lt (len ($bs.sessionSecret.value | default "")) 32) -}}
  {{- fail "firstdime-helm: bankSync.sessionSecret must be at least 32 characters" -}}
{{- end -}}
{{- $trust := toString ($bs.trustProxy | default "") -}}
{{- if $trust -}}
  {{- /* Each entry an IPv4/IPv6 address, optionally with a /prefix in range (0-32 or 0-128), as bank-sync's own parser requires. */ -}}
  {{- $ipv4 := "^((25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9]?[0-9])\\.){3}(25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9]?[0-9])$" -}}
  {{- $ipv6 := "^[0-9A-Fa-f]*:[0-9A-Fa-f:.]*$" -}}
  {{- range $entry := splitList "," $trust -}}
    {{- $parts := splitList "/" (trim $entry) -}}
    {{- $addr := first $parts -}}
    {{- $max := -1 -}}
    {{- if regexMatch $ipv4 $addr }}{{ $max = 32 }}{{ else if regexMatch $ipv6 $addr }}{{ $max = 128 }}{{ end -}}
    {{- $ok := and (ge $max 0) (le (len $parts) 2) -}}
    {{- if and $ok (eq (len $parts) 2) -}}
      {{- $prefix := last $parts -}}
      {{- $ok = and (regexMatch "^[0-9]{1,3}$" $prefix) (le (atoi $prefix) $max) -}}
    {{- end -}}
    {{- if not $ok -}}
      {{- fail (printf "firstdime-helm: bankSync.trustProxy must be a comma-separated list of IP addresses or CIDR ranges, never \"true\" or a hop count (got %q)" $trust) -}}
    {{- end -}}
  {{- end -}}
{{- end -}}
{{- end -}}

{{/*
libSQL URL the copy Job reads from: copyJob.sourceUrl, else this chart's own sqld.
*/}}
{{- define "firstdime-helm.copySourceUrl" -}}
{{- if .Values.copyJob.sourceUrl -}}
{{- .Values.copyJob.sourceUrl -}}
{{- else -}}
{{- printf "http://%s-sqld:8080" (include "firstdime-helm.fullname" .) -}}
{{- end -}}
{{- end -}}

{{/*
A pod spec's imagePullSecrets, nodeSelector, tolerations and affinity, each only
when set; nothing at all otherwise. Each line comes with its own leading newline
and indentation, so include it with {{- and no nindent:
  {{- include "firstdime-helm.imagePullSecrets" (dict "context" $ "indent" 6) }}
  {{- include "firstdime-helm.podPlacement" (dict "values" .Values.postgres "indent" 6) }}
podPlacement takes the component's values (e.g. .Values.postgres).
*/}}
{{- define "firstdime-helm.imagePullSecrets" -}}
{{- with .context.Values.imagePullSecrets }}
{{ "imagePullSecrets:" | indent $.indent }}
{{- toYaml . | nindent (int (add $.indent 2)) }}
{{- end }}
{{- end -}}

{{- define "firstdime-helm.podPlacement" -}}
{{- range $key := list "nodeSelector" "tolerations" "affinity" }}
{{- with index $.values $key }}
{{ printf "%s:" $key | indent $.indent }}
{{- toYaml . | nindent (int (add $.indent 2)) }}
{{- end }}
{{- end }}
{{- end -}}

{{/*
Every container's securityContext: no privilege escalation, a read-only root
filesystem and no capabilities. Include it with nindent at the container's indentation.
*/}}
{{- define "firstdime-helm.containerSecurityContext" -}}
securityContext:
  allowPrivilegeEscalation: false
  readOnlyRootFilesystem: true
  capabilities:
    drop:
      - ALL
{{- end -}}

{{/*
The volumeMounts of the api and worker containers (attachments, /tmp), and the
matching pod volumes: attachments.volume when set, else an emptyDir.
Include each with nindent at the container's (mounts) or pod spec's (volumes) indentation.
*/}}
{{- define "firstdime-helm.attachmentsVolumeMounts" -}}
volumeMounts:
  - name: attachments
    mountPath: /data/attachments
  - name: tmp
    mountPath: /tmp
{{- end -}}

{{- define "firstdime-helm.attachmentsVolumes" -}}
volumes:
  - name: attachments
    {{- if .Values.attachments.volume }}
    {{- toYaml .Values.attachments.volume | nindent 4 }}
    {{- else }}
    emptyDir: {}
    {{- end }}
  - name: tmp
    emptyDir: {}
{{- end -}}

{{/*
Env vars the api and the worker both read: the encryption key, the event bus,
the web origin (when set) and the attachments directory. Pass the root context;
include it with nindent at the env list's indentation.
*/}}
{{- define "firstdime-helm.appEnv" -}}
- name: APP_ENCRYPTION_KEY
  {{- include "firstdime-helm.credentialEnv" (dict "ctx" . "key" "APP_ENCRYPTION_KEY") | nindent 2 }}
- name: NATS_URL
  value: "nats://{{ include "firstdime-helm.fullname" . }}-nats:4222"
{{- with include "firstdime-helm.webOrigin" . }}
- name: WEB_ORIGIN
  value: {{ . | quote }}
{{- end }}
- name: ATTACHMENTS_DIR
  value: "/data/attachments"
{{- end -}}

{{/*
An Ingress sending every path of one host to a component's Service (<fullname>-<name>, port 80),
with ingress.className and ingress.annotations.
Pass (dict "context" $ "name" "api" "component" "api" "host" <host> "tls" <tls list>), plus
"comment" for a line rendered above the rule.
*/}}
{{- define "firstdime-helm.ingress" -}}
{{- $ctx := .context -}}
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: {{ include "firstdime-helm.fullname" $ctx }}-{{ .name }}
  labels:
    {{- include "firstdime-helm.labels" (dict "context" $ctx "name" .name "component" .component) | nindent 4 }}
  {{- with $ctx.Values.ingress.annotations }}
  annotations:
    {{- toYaml . | nindent 4 }}
  {{- end }}
spec:
  ingressClassName: {{ $ctx.Values.ingress.className }}
  {{- with .tls }}
  tls:
    {{- toYaml . | nindent 4 }}
  {{- end }}
  rules:
    {{- with .comment }}
    # {{ . }}
    {{- end }}
    - host: {{ .host | quote }}
      http:
        paths:
          - path: /
            pathType: Prefix
            backend:
              service:
                name: {{ include "firstdime-helm.fullname" $ctx }}-{{ .name }}
                port:
                  number: 80
{{- end -}}

{{/*
nats.conf, shared by its ConfigMap and the NATS pod's checksum annotation. Sizes stay unquoted: nats-server reads
MB as a number suffix and rejects a quoted "800MB".
*/}}
{{- define "firstdime-helm.natsConf" -}}
http_port: 8222
jetstream {
  store_dir: "/data"
  {{- with .Values.nats.jetstream.maxMemoryStore }}
  max_memory_store: {{ . }}
  {{- end }}
  {{- with .Values.nats.jetstream.maxFileStore }}
  max_file_store: {{ . }}
  {{- end }}
}
{{- end -}}
