# AGENTS.md

This is a Helm charts repository containing application-specific and shared charts.

## Project Structure

```
helm-charts/
├── charts/
│   ├── firstdime-helm/  # Chart for First Dime personal finance application
│   ├── data-lab-helm/   # Shared infra for the Spark/Flink learning labs
│   ├── patchmon-helm/   # Chart for PatchMon application
│   ├── tompero-helm/    # Chart for Chez Tomperô recipe manager
│   ├── padel-score-helm/ # Chart for padel-score match scorer
│   ├── tradelab-helm/   # Chart for tradelab, the investment-agent test bench
│   ├── volley-helm/     # Chart for volley browser arena brawler
│   ├── meiun-helm/      # Chart for meiun, the LLM-villager village sim
│   ├── eng-metrics-lab-helm/  # Chart for the eng-metrics-lab code-quality reporting stack
│   ├── ticket-live-event-scanner-helm/  # Chart for Ticket Live Event Scanner
│   ├── synology-csi/    # Vendored upstream chart (Synology CSI driver), unchanged
│   └── common/          # Generic chart for multiple applications
└── .github/workflows/   # CI/CD pipelines
```

## Charts

### data-lab-helm
Shared infrastructure for the Spark and Flink learning labs (the exercise scripts live in the obsidian-vault repo). Includes:
- `spark` / `flink` namespaces, each with a ServiceAccount + scoped namespaced Role
- Nothing else: the object store the labs reach over `s3a://` (RustFS) and its buckets are provisioned by helm-argo-cd's data-lab Application and terraform-provision, not this chart

### firstdime-helm
Application-specific chart for deploying [First Dime](https://github.com/jfms7s/firstdime) (Number One Dime), a personal finance application. Includes:
- API server deployment + Service + Ingress
- Web UI frontend deployment + Service + Ingress
- Async worker deployment (scheduler, event relay)
- NATS JetStream message bus deployment + Service
- Optional Frankfurter exchange-rate API (Deployment + Service + PVC, off by default; the worker gets `FRANKFURTER_URL` when enabled)
- Optional bank-sync (Enable Banking client feeding `POST /imports`; Deployment + Service + Ingress + PVC, off by default; at most one replica (0 or 1), Recreate; metrics port never routed)
- Postgres 18 StatefulSet (iSCSI claim kept on uninstall) + nightly `pg_dump` CronJob to NFS + optional one-shot copy Job (sqld to Postgres)
- Optional `postgres_exporter` Deployment (never a StatefulSet sidecar) + PodMonitor behind `monitoring.enabled` and the CRD (both off by default)
- Optional worker `/metrics` port (`worker.metrics.enabled`) and `prometheus-nats-exporter` Deployment (`nats.exporter.enabled`, never a NATS sidecar), each with a PodMonitor behind `monitoring.enabled` and the CRD (all off by default)
- The old sqld, kept behind `sqld.enabled` (off by default) for the move
- File attachments shared storage
- Security hardening: non-root containers, read-only root filesystem, dropped capabilities

### patchmon-helm
Application-specific chart for deploying [PatchMon](https://patchmon.net/), a Linux patch management platform. Modeled on upstream's [docker-compose.yml](https://github.com/PatchMon/PatchMon/blob/main/docker/docker-compose.yml). Includes:
- PatchMon server deployment
- PostgreSQL database
- Redis cache
- guacd (in-browser RDP) sidecar
- Ingress configuration

### meiun-helm
Application-specific chart for deploying [meiun](https://github.com/jfms7s/meiun), a village sim with LLM-driven villagers. Includes:
- API deployment (Better Auth, tRPC, SSE; migrations on start) + Service
- Worker deployment (scheduler, minds queue, Web Push; single replica, Recreate) + metrics Service
- Web (static PWA on nginx-unprivileged) deployment + Service
- Optional pgvector Postgres (single replica, Recreate) with an optional chart-created PVC (kept on uninstall)
- One Ingress host, path-split: `/trpc` and `/api` to the API, `/` to the web app (one origin, no CORS)
- Optional ServiceMonitor for the API's and the worker's metrics ports (never routed by the Ingress)

### eng-metrics-lab-helm
Application-specific chart for deploying eng-metrics-lab, a code-quality reporting stack (`ghcr.io/jfms7s/quality-report`). Includes:
- Postgres (single replica, Recreate; PVC kept on uninstall; superuser password from an existing Secret)
- Argo CD PostSync migrate Job (schema and least-privilege roles)
- Nightly collector CronJob (GitHub artifacts into Postgres, plus the `mutation-report` artifacts of `collector.mutationRepos`; `GITHUB_TOKEN` optional in the Secret)
- Weekly hotspots CronJob (churn × complexity per file; blob-less clones of `hotspots.repos` in a size-limited `/tmp`; rendered only when the list is set)
- Nightly backup CronJob (`pg_dump` to an NFS-backed PVC, old dumps pruned after `backup.keepDays`)
- Security hardening: non-root containers, dropped capabilities, read-only root filesystem on the collector, hotspots, migrate and backup pods

### tompero-helm
Application-specific chart for deploying [Chez Tomperô](https://github.com/jfms7s/tompero), a self-hosted recipe manager and meal planner. Includes:
- Server deployment (single replica, Recreate) + Service + optional Ingress
- `/data` volume for the SQLite database and images, with an optional chart-created PVC (kept on uninstall)
- Optional external Postgres via `server.databaseUrl` (EnvVarSource)

### padel-score-helm
Application-specific chart for deploying [padel-score](https://github.com/jfms7s/padel-score), a padel match scorer with live spectator links (SSE). Modeled on tompero-helm. Includes:
- Server deployment (single replica, Recreate; SQLite single writer) + Service + optional Ingress
- `/data` volume for the SQLite database, with an optional chart-created PVC (kept on uninstall)
- Public image, so no pull secret by default

### tradelab-helm
Application-specific chart for deploying [tradelab](https://github.com/jfms7s/tradelab), a platform to test investment agents on simulated and live (fake-money) markets. Modeled on padel-score-helm. Includes:
- One Deployment (single replica, Recreate) with three containers from one private image sharing one SQLite volume: `api` (dashboard, `/api/health`, `/metrics`), `worker` (replay runs) and `live` (the live driver); Alpaca keys from an existing Secret on worker and live only
- `/data` on a ReadWriteOnce volume (SQLite WAL, never NFS), with an optional chart-created PVC (kept on uninstall); the render fails without a volume
- The api's `TRADELAB_ALLOWED_HOSTS` is `$(POD_IP),<host>`, so probes and Prometheus pass the app's Host check
- Optional nightly backup CronJob (`tradelab-app backup`, copy made in a local emptyDir, kept on its own volume; pod affinity to the app pod and a shared SELinux level), optional Ingress and ServiceMonitor

### volley-helm
Application-specific chart for deploying [volley](https://github.com/jfms7s/volley), a browser arena brawler (WebSocket game server). Modeled on padel-score-helm. Includes:
- Server deployment (single replica, Recreate; rooms live in memory) + Service + optional Ingress
- Stateless: no volume; probes on `/healthz`

### ticket-live-event-scanner-helm
Application-specific chart for deploying [Ticket Live Event Scanner](https://github.com/jfms7s/ticket-live-event-scanner), a scraper/notifier pipeline for ticketline.pt event listings. Modeled on upstream's own [deploy/k8s](https://github.com/jfms7s/ticket-live-event-scanner/tree/master/deploy/k8s) manifests. Includes:
- Scraper CronJob (+ ServiceAccount/Role/RoleBinding)
- Telegram notifier deployment
- Email notifier deployment (calendar-invite emails on purchase)
- Web UI API deployment + Service
- Web UI frontend deployment + Service
- Ingress configuration
- Security hardening: every pod non-root (uid/gid 1000), read-only root filesystem, dropped capabilities, no service account token

### synology-csi
A vendored, unchanged copy of christian-schlichtherle's [synology-csi chart](https://github.com/christian-schlichtherle/synology-csi-chart) (owner decision, 2026-10-09: a republish of the chart or image upstream must not change what runs without a commit in the owner's repos). Its `version` follows upstream (0.11.3, so the release tag `synology-csi-0.11.3` is new), and it keeps its upstream `LICENSE` (Apache-2.0). Do not edit its files (bump it by re-vendoring, per `charts/synology-csi/VENDORED.md`); its nested `CLAUDE.md`, `Makefile` and `.github/` are upstream's and do not apply to this repo. helm-argo-cd pins its images by digest through values.

### common
Generic chart for one application (one Deployment) per release, consumed from helm-argo-cd. Its scope has a written limit (see "Choosing a composition model"). Provides:
- One Deployment: the app container plus init containers, sidecars (`deploy.extraContainers`), probes, update strategy, pod placement and pod annotations (`deploy.podAnnotations`)
- One Service
- Optional Ingress
- Optional PersistentVolumeClaims
- Optional chart-owned ConfigMaps (`configMaps`), each with a `checksum/config-<key>` pod annotation so a data change rolls the pod
- ServiceAccount management

## Constraints

These charts have one deployer and one consumer, and the templates assume both:

- **Deployed by Argo CD through helm-argo-cd**, never by `helm install`: multi-source Applications render each chart with a `valuesObject`, at a pinned chart version. A chart release changes nothing in the cluster until helm-argo-cd bumps that pin.
- **No Helm `lookup`, no Helm-only hooks.** Argo CD renders with `helm template`, so `lookup` returns nothing and `helm.sh/hook` annotations become Argo hooks with different semantics. Use Argo hooks (`argocd.argoproj.io/hook`, as eng-metrics-lab's migrate Job does). This is also why credentials are never auto-generated.
- **`argocd.argoproj.io/*` annotations are intentional** (sync waves, `Prune=false,Delete=false` on kept PVCs): keep them.
- **Credentials use the `{value, valueFrom}` shape**, rendered by each chart's `credentialEnv` helper; helm-argo-cd passes `secretKeyRef`s. In every chart with credentials (firstdime-helm, meiun-helm, patchmon-helm, ticket-live-event-scanner-helm, tompero-helm) a `value` goes into a chart-owned `<release>-<app>-credentials` Secret and the env var uses `secretKeyRef`; no chart inlines a credential field as `env[].value`. Free-form `extraEnv` entries are passed through as given, so a secret there belongs in a `valueFrom`. Charts with credentials refuse to render while one is empty or `CHANGE_ME` without a `valueFrom`. Exception: tradelab-helm takes the Alpaca keys only by Secret name (`alpaca.existingSecret`), never as values.
- **Pod templates carry no chart-version labels** (`<chart>.podLabels`, `common.labels.pod`), so a release that does not change a workload's spec does not restart it.

## Choosing a composition model

Owner decision, 2026-10-09, revised 2026-11-03:

- **One Deployment, no chart-specific logic** -> a `common` release (configured from helm-argo-cd values). If it needs something outside `common`'s scope limit below, use bjw-s [`app-template`](https://bjw-s-labs.github.io/helm-charts/docs/app-template/) (`oci://ghcr.io/bjw-s-labs/helm/app-template`) instead.
- **Several workloads, or render-time validation** (required-value guards, derived config) -> a bespoke `<app>-helm` chart in this repo.
- **A backing service used by one app** (database, broker, cache) -> embedded in the app's chart behind `<svc>.enabled` (owner, 2026-11-24). Not a companion source next to the app in helm-argo-cd. `firstdime-helm`'s sqld follows this (`sqld.enabled`, off by default since the move to Postgres). The ticket scanner's old companion sqld is gone: its database is now a SQLite file on a claim inside `ticket-live-event-scanner-helm` (`database.sqlite`), so no exception is left. Moving a component into an app chart changes its Service DNS name and so its consumers' config.

**`common`'s scope limit** (owner, 2026-11-03; replaces the 2026-10-09 freeze): `common` keeps growing, inside this limit. One Deployment per release (the app container plus init containers and sidecars), its Service, an optional Ingress, PVCs, chart-owned ConfigMaps, an optional ServiceMonitor and a ServiceAccount. Out of scope: StatefulSets, CronJobs, Jobs, a second controller and free-form `extraObjects`; an app that needs one of those gets its own `<app>-helm` chart or uses `app-template`. Every new `common` key goes into `values.schema.json` in the same change.

## Development Commands

```bash
# The gate: every check CI's lint-test job runs (helm lint, helm template,
# kubeconform, helm-unittest) on every chart under charts/. Paste its tail into PRs.
make test

# The same steps one at a time
make lint
make template
make validate                                    # kubeconform -strict (cluster k8s version) on every render: values + each ci/*-values.yaml
make helm-unittest                               # every chart
make helm-unittest HELM_CHART=firstdime-helm     # one chart
make helm-unittest HELM_CHART=firstdime-helm HELM_UNITTEST_FILE=tests/api-deployment_test.yaml
make check-version                               # version-bump check CI runs on PRs

# By hand, one chart that renders on its defaults
helm lint charts/data-lab-helm
helm template my-release charts/data-lab-helm

# common, firstdime-helm, meiun-helm, padel-score-helm, patchmon-helm, tradelab-helm and
# ticket-live-event-scanner-helm refuse to render on their defaults by design (required image, credential and volume guards): pass
# their CI values
helm lint charts/firstdime-helm -f charts/firstdime-helm/ci/test-values.yaml
helm template my-release charts/firstdime-helm -f charts/firstdime-helm/ci/test-values.yaml
```

Without the `-f`, `helm lint` on those charts reports a misleading first error (`unable to parse YAML`): it treats the chart's `fail` as INFO and keeps rendering. The `make` targets (which CI runs) already pass each chart's `ci/` values: `scripts/chart-values-sets.sh` renders `ci/test-values.yaml` (else `values.yaml`), then each other `ci/*-values.yaml` layered on it, so a new chart or fixture needs no Makefile or CI edit.

See the [Makefile](Makefile) (`make help`) for the same checks CI runs, including `kubeconform` schema validation and `helm-unittest`. Use the `helm-chart-test` skill (`.claude/skills/helm-chart-test/SKILL.md`) to add or expand test coverage for a chart.

## Chart Versions

Any change to what a chart publishes (`templates/`, `values.yaml`, `Chart.yaml`, `README.md`, `.helmignore`, other chart files) needs a `version` bump in that chart's `Chart.yaml`: the release workflow uses chart-releaser with `skip_existing`, so an unbumped change is never published. Changes only under a chart's `tests/` or `ci/` need no bump.

`make check-version` (`scripts/check-version-bump.sh`, `BASE=origin/main` by default) fails naming each chart whose content changed without a higher version; the `lint-test` workflow runs it on every pull request. It is not part of `make test` because it needs a base ref.

`appVersion` names the app version the chart's defaults pin: it equals the main app image's default tag, written the same way (with or without the `v`; backing services such as Postgres, Redis or NATS don't count, and charts whose components share one app version use that version). A commit that changes that default tag changes `appVersion` in the same commit, and a chart with no image of its own (`data-lab-helm`) or no default tag (`common`) has no `appVersion`. It says what the chart was built and tested against, not what the cluster runs: helm-argo-cd's per-app tag pins are the source of truth for that. `synology-csi` keeps upstream's value. One known gap: `firstdime-helm`'s `appVersion` is `0.18.0` against `v0.18.0` tags; it is left as is (no functional effect) and its next tag bump writes `v…`.

Charts are released by the `release` job in `.github/workflows/lint-test.yml` ("Lint and Test Charts"). It runs only on a push to `main` and only after the `lint-test` job (lint, template, kubeconform, helm-unittest) passed in the same run. chart-releaser (`skip_existing: true`) then packages every chart whose `Chart.yaml` version has no GitHub Release yet, publishes it as a GitHub Release and adds it to the `gh-pages` `index.yaml`. A published version is permanent. Pull requests run `lint-test` (plus the version-bump check) and never the release job.

If CI cannot run (runner outage), re-run it and merge only once `lint-test` is green; never hand-publish to `gh-pages` or Releases. If a release job fails after merge, fix forward: the next green push to `main` publishes any version still missing.

### If CI cannot run: owner-only manual publish

Agents never run this; they re-run the workflow and wait, or stop and report. Re-run the `Lint and Test Charts` workflow first. Only when a publish truly cannot wait for the runner, the owner publishes by hand with the same chart-releaser (`cr`) version the `release` job uses (v1.6.1, the default of `helm/chart-releaser-action` v1.6.0), the same calls the action makes:

1. A clean checkout of the exact `main` commit being released (`git status` clean, `HEAD` equal to `origin/main`), and `make test` passes there.
2. A GitHub token with `contents: write` on this repo in `CR_TOKEN` (never on the command line, never committed).
3. For each chart whose version has no GitHub Release yet:
   ```bash
   cr package charts/<chart> --package-path .cr-release-packages
   ```
4. Then, once:
   ```bash
   cr upload --owner jfms7s --git-repo helm-charts --commit "$(git rev-parse HEAD)" --skip-existing
   cr index --owner jfms7s --git-repo helm-charts --push
   ```
   `cr upload` creates the GitHub Releases from `.cr-release-packages/`; `cr index` adds them to `gh-pages` `index.yaml` and pushes it. `.cr-release-packages/` and `.cr-index/` are scratch: delete them afterwards.
5. Record the manual publish (chart, version, commit, why) in the PR that merged the change or in the release notes. The next green `release` job skips the versions that already exist.

## Verification

Every PR says how it was checked; `.github/pull_request_template.md` has the sections. What counts depends on the change, and a PR that does both meets both:

- **Kubernetes shape** (objects, labels, probes, resources, volumes, scheduling, RBAC, Ingress): `make test` and a look at the render are enough. Write "n/a: Kubernetes shape only" under "Verified on a running app" ("n/a: docs / chart metadata only" for a PR that changes no render).
- **App configuration** (env vars, mounted config files, app flags or arguments): a key the app ignores still renders, lints and unit-tests cleanly, so these checks prove nothing about it. The PR cites an observed result on a running instance: a pod log line, UI behaviour or command output, with the date and the image tag it ran. Never paste a secret value or an env dump, and never use `kubectl exec`, `logs` or `describe` to read env vars or mounted secrets: show behaviour or log lines that don't echo config. If nothing can be run yet, say so in the PR and don't call the fix verified.

`640f263` is the model for the shape of the evidence: it names the failure, the reproduction and its result (default checkpointing wedged 3 of 3 runs; a 30 s interval survived 3 of 3). A PR like it also gives the image tag and the date of the run.

## Review before merge

Run the `platform-reviewer` agent on infrastructure changes (Helm charts, Terraform, Ansible, Argo CD manifests) before merging. Its findings are input to weigh: each names where the rule comes from and can be rejected.

## Quality gate

The PR quality gate fails if duplication, dead code, complexity, cognitive complexity, CRAP or coverage get worse than `.quality-baseline.json`. It also fails if one improved and the baseline wasn't lowered. The fix is to copy the JSON between the `----- BEGIN .quality-baseline.json -----` and `----- END .quality-baseline.json -----` markers in the CI log into `.quality-baseline.json` in the same PR. This repo reports duplication only, so the baseline has no CRAP keys.
