{{/*
Chart name and version, for the helm.sh/chart label.
*/}}
{{- define "eng-metrics-lab-helm.chart" -}}
{{- printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{/*
Standard labels. Pass (dict "context" $ "name" "postgres|migrate|collector|backup" "component" "...").
*/}}
{{- define "eng-metrics-lab-helm.labels" -}}
{{ include "eng-metrics-lab-helm.podLabels" . }}
helm.sh/chart: {{ include "eng-metrics-lab-helm.chart" .context }}
{{- end -}}

{{/*
Pod-template labels: the standard labels minus helm.sh/chart, so a chart
release that does not change a workload's spec does not restart its pods.
Same arguments as eng-metrics-lab-helm.labels.
*/}}
{{- define "eng-metrics-lab-helm.podLabels" -}}
app.kubernetes.io/name: {{ .name }}
app.kubernetes.io/instance: {{ .context.Release.Name }}
app.kubernetes.io/component: {{ .component }}
app.kubernetes.io/part-of: eng-metrics-lab
app.kubernetes.io/managed-by: {{ .context.Release.Service }}
{{- end -}}

{{/*
Selector labels: immutable after creation, so never chart-version-derived. Pass (dict "context" $ "name" "...").
*/}}
{{- define "eng-metrics-lab-helm.selectorLabels" -}}
app.kubernetes.io/name: {{ .name }}
app.kubernetes.io/instance: {{ .context.Release.Name }}
{{- end -}}

{{/*
The Postgres Service's name, which is also its in-cluster host.
*/}}
{{- define "eng-metrics-lab-helm.postgresHost" -}}
{{ .Release.Name }}-postgres
{{- end -}}

{{/*
An env var read from the existing Secret. Pass (dict "context" $ "name" "KEY" "optional" bool).
*/}}
{{- define "eng-metrics-lab-helm.secretEnv" -}}
- name: {{ .name }}
  valueFrom:
    secretKeyRef:
      name: {{ .context.Values.existingSecret }}
      key: {{ .name }}
      {{- if .optional }}
      optional: true
      {{- end }}
{{- end -}}

{{/*
Hardening for the quality-collector image, which has no USER: uid 1000, read-only root, writable /tmp (HOME).
*/}}
{{- define "eng-metrics-lab-helm.collectorSecurityContext" -}}
runAsUser: 1000
runAsNonRoot: true
allowPrivilegeEscalation: false
readOnlyRootFilesystem: true
capabilities:
  drop:
    - ALL
{{- end -}}

{{/*
The pod-level settings shared by the migrate, collector and hotspots pods.
*/}}
{{/*
Pod placement shared by all five pod specs; each key is omitted when its value is empty.
*/}}
{{- define "eng-metrics-lab-helm.placement" -}}
{{- with .Values.nodeSelector }}
nodeSelector:
  {{- toYaml . | nindent 2 }}
{{- end }}
{{- with .Values.affinity }}
affinity:
  {{- toYaml . | nindent 2 }}
{{- end }}
{{- with .Values.tolerations }}
tolerations:
  {{- toYaml . | nindent 2 }}
{{- end }}
{{- end -}}

{{- define "eng-metrics-lab-helm.collectorPodSpec" -}}
automountServiceAccountToken: false
securityContext:
  seccompProfile:
    type: RuntimeDefault
{{- with .Values.imagePullSecrets }}
imagePullSecrets:
  {{- toYaml . | nindent 2 }}
{{- end }}
{{- with (include "eng-metrics-lab-helm.placement" . | trim) }}
{{- . | nindent 0 }}
{{- end }}
{{- end -}}

{{/*
A persistence volume source: the explicit `volume` wins, else the PVC the chart creates from `claim`. Fails when
neither is set, or for an emptyDir. Pass (dict "persistence" <map> "claimName" "<name>" "key" "postgres.persistence").
*/}}
{{- define "eng-metrics-lab-helm.volumeSource" -}}
{{- $p := .persistence -}}
{{- if $p.volume -}}
  {{- if hasKey $p.volume "emptyDir" -}}
    {{- fail (printf "eng-metrics-lab-helm: %s.volume must be persistent storage, not emptyDir" .key) -}}
  {{- end -}}
  {{- toYaml $p.volume -}}
{{- else if (get ($p.claim | default dict) "storageClassName") -}}
persistentVolumeClaim:
  claimName: {{ .claimName }}
{{- else -}}
  {{- fail (printf "eng-metrics-lab-helm: set %s.volume, or %s.claim to have the chart create a PVC" .key .key) -}}
{{- end -}}
{{- end -}}

{{/*
podFailurePolicy for the CronJobs' Jobs (indent 6 under jobTemplate.spec): a pod
with the DisruptionTarget condition is replaced instead of counting against
backoffLimit: 0. The condition is set by scheduler preemption, the Eviction API
(a drain), kubelet node-pressure eviction, and the taint manager once a node is
unreachable past the pod's 300 s toleration (the new pod waits until the old one
has terminated). Still fails the Job: a node rebooted without a drain and back
within 300 s (graceful node shutdown is off in this cluster), and a kubelet
eviction for a local-storage limit (no condition set). activeDeadlineSeconds
bounds the replacements. Needs restartPolicy: Never. 2026-12-01: a Woodpecker step pod (priority 1000)
preempted the 03:00 collector and the Job failed with BackoffLimitExceeded.
*/}}
{{- define "eng-metrics-lab-helm.ignoreDisruptions" -}}
podFailurePolicy:
  rules:
    - action: Ignore
      onPodConditions:
        - type: DisruptionTarget
{{- end -}}

{{/*
The schedule and history settings the three CronJobs share (indent 2 under the
CronJob's spec). Pass the CronJob's values (e.g. .Values.collector).
*/}}
{{- define "eng-metrics-lab-helm.cronJobPolicy" -}}
schedule: {{ .schedule | quote }}
concurrencyPolicy: Forbid
successfulJobsHistoryLimit: 3
failedJobsHistoryLimit: 1
{{- end -}}

{{/*
The Job settings the three CronJobs share (indent 6 under jobTemplate.spec): no
retries, a deadline when activeDeadlineSeconds is set, cleanup after a day and
eng-metrics-lab-helm.ignoreDisruptions.
Pass (dict "context" $ "values" .Values.collector), plus "backoffComment" for a line above backoffLimit.
*/}}
{{- define "eng-metrics-lab-helm.jobPolicy" -}}
# Finished Jobs are deleted after a day: kube-prometheus-stack's
# KubeJobFailed fires for each failed Job until it is gone.
ttlSecondsAfterFinished: 86400
{{- with .backoffComment }}
# {{ . }}
{{- end }}
backoffLimit: 0
# Bounds a Job whose pods keep being replaced (podFailurePolicy below).
{{- with .values.activeDeadlineSeconds }}
activeDeadlineSeconds: {{ . }}
{{- end }}
# A preempted, evicted or drained pod is replaced, not counted.
{{ include "eng-metrics-lab-helm.ignoreDisruptions" .context }}
{{- end -}}

{{/*
The collector and hotspots containers' first env vars: HOME and the
quality_collector connection URL (with its password from the Secret).
*/}}
{{- define "eng-metrics-lab-helm.collectorDatabaseEnv" -}}
- name: HOME
  value: /tmp
# QUALITY_COLLECTOR_PASSWORD must stay above QUALITY_COLLECTOR_URL: $(VAR) only expands earlier entries.
{{ include "eng-metrics-lab-helm.secretEnv" (dict "context" . "name" "QUALITY_COLLECTOR_PASSWORD") }}
- name: QUALITY_COLLECTOR_URL
  value: postgresql://quality_collector:$(QUALITY_COLLECTOR_PASSWORD)@{{ include "eng-metrics-lab-helm.postgresHost" . }}:5432/{{ .Values.postgres.database }}
{{- end -}}
