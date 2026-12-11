# eng-metrics-lab-helm

Deploys eng-metrics-lab, a code-quality reporting stack built on `ghcr.io/jfms7s/quality-report`:

| Part | Kind | Notes |
|---|---|---|
| `<release>-postgres` | Deployment + Service + PVC | Postgres 18, one replica, Recreate; the PVC is kept on uninstall and prune |
| `<release>-migrate` | Job (Argo CD `PostSync` hook) | `quality-collector migrate`: schema and least-privilege roles; `backoffLimit: 6` waits out Postgres startup |
| `<release>-collector` | CronJob | `quality-collector collect`: GitHub artifacts into Postgres, plus the `mutation-report` artifacts of `collector.mutationRepos` (image ≥0.6.0); no concurrency, no retries except after a disruption |
| `<release>-hotspots` | CronJob | `quality-collector hotspots` (image ≥0.4.0): weekly churn × complexity per file into the `hotspots` table; one blob-less clone at a time in a size-limited `/tmp`; rendered only when `hotspots.repos` is set |
| `<release>-backup` | CronJob + PVC | `pg_dump -Fc` to `/backups` on an NFS-backed PVC, written to `.tmp` and renamed only on success (umask 077); dumps older than `backup.keepDays` are pruned even when the dump fails, which still fails the job |

The three CronJobs run with `backoffLimit: 0`, so a failure of the program itself fails the Job at once. A pod with the `DisruptionTarget` condition does not count: a `podFailurePolicy` rule ignores it and the Job starts a new pod. Kubernetes sets that condition on scheduler preemption, on eviction through the API (a node drain), on kubelet node-pressure eviction, and when a node stays unreachable past the pod's 300 s toleration (the new pod starts only once the old one has terminated, so when the node comes back or its Node object is deleted). A node that reboots without a drain and is back within 300 s, or a kubelet eviction for a local-storage limit (the hotspots `/tmp` `sizeLimit`), still fails the Job, as does any graceful node shutdown unless the kubelet's `shutdownGracePeriod` is set. `activeDeadlineSeconds` (default 3600 s each) bounds a Job whose pods keep being replaced (not one waiting on a pod stuck on a lost node); with `concurrencyPolicy: Forbid` a running Job holds back the next schedule.

The quality-collector image has no USER and its inherited ENTRYPOINT/CMD are node's, so the chart must set `command: [quality-collector]`; it runs the migrate, collector and hotspots containers as uid 1000, read-only root, `HOME=/tmp` on an `emptyDir`. Postgres runs as uid 999.

## Resource names

Names carry no chart prefix (unit tests pin them). Consumers hard-code the Postgres Service: with release `eng-metrics-lab` in namespace `eng-metrics-lab`, the in-cluster DSN host is `eng-metrics-lab-postgres.eng-metrics-lab.svc:5432`.

| Object | Name | Example |
|---|---|---|
| Service (Postgres, 5432) | `<release>-postgres` | `eng-metrics-lab-postgres` |
| PVC (Postgres data, unless `postgres.persistence.claim.storageClassName` is cleared) | `<release>-postgres-data` | `eng-metrics-lab-postgres-data` |
| PVC (backups, unless `backup.persistence.claim.storageClassName` is cleared) | `<release>-backup` | `eng-metrics-lab-backup` |

## Secret

`existingSecret` (default `eng-metrics-lab-secrets`) must hold `POSTGRES_PASSWORD`, `QUALITY_WRITER_PASSWORD`, `QUALITY_COLLECTOR_PASSWORD`, `QUALITY_GRAFANA_PASSWORD` and `GITHUB_TOKEN`. The hotspots CronJob clones every repo in `hotspots.repos` with `GITHUB_TOKEN`, so the token needs *Contents: read* on the private ones. The chart never generates a secret. Passwords must be alphanumeric: connection URLs are built with Kubernetes `$(VAR)` expansion, unescaped. `GITHUB_TOKEN` may be absent: its `secretKeyRef` is `optional`, so the collector (and hotspots) starts and exits 2 naming the missing variable instead of the pod failing with `CreateContainerConfigError`.

## Values

| Key | Default | Description |
|---|---|---|
| `image.repository` | `ghcr.io/jfms7s/quality-report` | quality-collector image (private) |
| `image.tag` | `0.6.0` | image tag (the hotspots CronJob needs ≥0.4.0, `collector.mutationRepos` ≥0.6.0) |
| `image.pullPolicy` | `IfNotPresent` | |
| `imagePullSecrets` | `[]` | pull secrets for the migrate and collector pods |
| `existingSecret` | `eng-metrics-lab-secrets` | Secret holding the keys above |
| `nodeSelector` | `{}` | node selector for all five pod specs (Postgres, migrate, collector, hotspots, backup); the image is amd64-only, so set `kubernetes.io/arch: amd64` |
| `affinity` | `{}` | affinity for all five pod specs |
| `tolerations` | `[]` | tolerations for all five pod specs |
| `postgres.image.repository` | `docker.io/library/postgres` | also used by the backup CronJob (it has `pg_dump`) |
| `postgres.image.tag` | `18-bookworm` | |
| `postgres.image.pullPolicy` | `IfNotPresent` | |
| `postgres.database` | `quality` | database name |
| `postgres.persistence.volume` | `{}` | volume source for the data directory (e.g. `persistentVolumeClaim.claimName`); empty means the chart-created PVC; emptyDir is refused |
| `postgres.persistence.claim.storageClassName` | `synology-iscsi` | the chart creates PVC `<release>-postgres-data` while this is set; clear it to skip |
| `postgres.persistence.claim.size` | `2Gi` | size of the created PVC |
| `postgres.persistence.subPath` | `pgdata` | subdirectory of the volume mounted at `/var/lib/postgresql/data` |
| `postgres.resources` | `{}` | |
| `migrate.activeDeadlineSeconds` | `900` | hard cap on the PostSync migrate Job, so a stuck pod fails the sync instead of hanging it |
| `collector.schedule` | `0 3 * * *` | cron schedule |
| `collector.activeDeadlineSeconds` | `3600` | hard cap on each collector Job, retries after a disruption included; empty for none |
| `collector.githubOwner` | `jfms7s` | `QUALITY_GITHUB_OWNER` |
| `collector.githubRepos` | `[replica-sync]` | joined with commas into `QUALITY_GITHUB_REPOS` |
| `collector.mutationRepos` | `[]` | GitHub repos whose `mutation-report` artifacts are scored (quality-report ≥0.6.0), joined with commas into `QUALITY_MUTATION_REPOS`; empty skips that part |
| `collector.lookbackDays` | `3` | `QUALITY_LOOKBACK_DAYS` |
| `collector.resources` | `{}` | also applied to the migrate Job |
| `hotspots.repos` | `[]` | repos under `collector.githubOwner` to measure, joined into `QUALITY_HOTSPOT_REPOS`; empty renders no CronJob |
| `hotspots.schedule` | `0 4 * * 0` | cron schedule (Sunday, after the collector and the backup) |
| `hotspots.activeDeadlineSeconds` | `3600` | hard cap on each hotspots Job; empty for none |
| `hotspots.workdirSizeLimit` | `1Gi` | `sizeLimit` of the `/tmp` emptyDir holding the clone |
| `hotspots.resources` | `{}` | |
| `backup.schedule` | `30 3 * * *` | cron schedule |
| `backup.activeDeadlineSeconds` | `3600` | hard cap on each backup Job; empty for none |
| `backup.keepDays` | `30` | dumps older than this are deleted |
| `backup.persistence.volume` | `{}` | volume source for `/backups`; empty means the chart-created PVC |
| `backup.persistence.claim.storageClassName` | `nfs-client` | the chart creates PVC `<release>-backup` while this is set; clear it to skip |
| `backup.persistence.claim.size` | `1Gi` | size of the created PVC |
| `backup.resources` | `{}` | |

Both created PVCs carry `helm.sh/resource-policy: keep` and `argocd.argoproj.io/sync-options: Prune=false,Delete=false`.
