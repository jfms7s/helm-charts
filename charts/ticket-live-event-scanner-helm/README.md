# ticket-live-event-scanner-helm

A Helm chart for deploying [Ticket Live Event Scanner](https://github.com/jfms7s/ticket-live-event-scanner),
a scraper/notifier pipeline that watches ticketline.pt event listings, pushes
Telegram alerts, and emails a calendar invite (.ics) when an event is marked
purchased. Everything runs in one pod (web-ui-api) on one SQLite file; there is no message broker. The app's
[README](https://github.com/jfms7s/ticket-live-event-scanner#readme)
describes its settings.

## Prerequisites

- Kubernetes 1.19+
- Helm 3.0+
- A ReadWriteOnce volume for the SQLite database, a Telegram bot, and an
  SMTP relay (e.g. Gmail with an App Password), credentials for the last two
  supplied by the caller (see Secrets below)

## Installing the Chart

```bash
helm install my-release .
```

Set `database.sqlite.claim.storageClassName` and `.size` (or `database.sqlite.existingClaim`), `telegram.botToken`,
`telegram.chatId`, `smtp.username` and `smtp.password` (each as `.value` or
`.valueFrom`), plus `smtp.from` and `smtp.to`, before installing. The chart
refuses to render while any of them is empty or the `CHANGE_ME` placeholder
without a `valueFrom` (since 0.7.0); see the note below.

## Configuration

| Parameter | Description | Default |
|-----------|-------------|---------|
| `database.sqlite.allowEmpty` | Start on an empty database (a fresh install); without it an empty file is refused | `false` |
| `database.sqlite.path` | The file inside the container; its directory is the mount point | `/data/ticket-scanner.db` |
| `database.sqlite.claim.storageClassName` / `.size` | Have the chart create the PVC `<release>-ticket-scanner-web-ui-api-data` (kept on uninstall/prune); required unless `existingClaim` is set | unset |
| `database.sqlite.existingClaim` | Use a PVC you manage instead | `""` |
| `telegram.botToken` / `telegram.chatId` | Telegram bot credentials for web-ui-api's Telegram channel, each a standard Kubernetes EnvVarSource (see note below) | `value: "CHANGE_ME"` |
| `scraper.hubPages` | Comma-separated ticketline.pt hub page slugs or URLs; seeds the watches table (manage them on the dashboard's Watches page afterwards) | `auchan-live-academia-maia-98164,auchan-live-academia-aveiro-98167` |
| `scraper.userAgent` | HTTP User-Agent sent by the scraper; add your own contact to it | `ticket-live-event-scanner (+https://github.com/jfms7s/ticket-live-event-scanner)` |
| `scraper.requestDelayMs` | Delay between scrape requests, in milliseconds | `1500` |
| `scraper.enabled` | Run the scraper (a scrape at start-up and every hour) and the weekly digest (Sunday 19:00 Europe/Lisbon) inside web-ui-api (app >= v0.11.0); `false` sets `SCRAPER_ENABLED=false` | `true` |
| `digest.enabled` | Post the weekly digest to the Telegram chat (Sunday 19:00 Europe/Lisbon); `false` sets `DIGEST_ENABLED=false`, which turns off the digest only and leaves the scraper running (app >= v0.16.0) | `true` |
| `smtp.host` / `smtp.port` | SMTP relay address for web-ui-api's email channel | `smtp.gmail.com` / `587` |
| `smtp.username` / `smtp.password` | SMTP auth credentials, each a standard Kubernetes EnvVarSource (see note below) | `value: "CHANGE_ME"` |
| `smtp.from` / `smtp.to` | From address and comma-separated recipient list for the calendar-invite email | `CHANGE_ME` |
| `webUiApi.image.*` | Web UI API image | `ghcr.io/jfms7s/ticket-live-event-scanner-web-ui-api:latest` |
| `webUiApi.corsOrigin` | `CORS_ORIGIN`, only for a dashboard served from another origin (dev). Empty: no CORS headers (web-ui-api serves the dashboard itself) | `""` |
| `webUiApi.trustedProxyCidrs` | `TRUSTED_PROXY_CIDRS`, the proxies whose `X-Forwarded-For` names the client for the rate limit (app > v0.16.0; see [Security](#security)). Empty: not set, trust none | `""` |
| `webUiApi.metrics.serviceMonitor.enabled` / `.interval` / `.labels` | ServiceMonitor for web-ui-api's `/metrics` (scraper run health, app >= v0.6.0); needs the Prometheus Operator CRDs. The alert rules belong with your Prometheus | `false` / `60s` / `{}` |
| `webUiApi.resources` | Web UI API container resources | `requests: {cpu: 50m, memory: 64Mi}, limits: {cpu: 200m, memory: 128Mi}` |
| `ingress.enabled` / `ingress.className` / `ingress.hosts` / `ingress.tls` | Ingress for the web UI (web-ui-api serves the dashboard at `/` and the API under `/api`); a path's `service` routes it to another Service instead, always on that Service's port named `http` (a path's `port` key is ignored) | disabled |

### Secrets

Argo CD does not support Helm's `lookup` function, so this chart can't
safely auto-generate random secrets and persist them across syncs the way a
plain `helm install` could — they would silently rotate on the next sync.
`telegram.botToken`, `telegram.chatId`, `smtp.username`, and `smtp.password` are each a standard Kubernetes `EnvVarSource` (the same
shape as a container's `env[].valueFrom`): set `<field>.value` to a plain
literal, e.g. from a secrets file kept out of version control, or
`<field>.valueFrom` (e.g. a `secretKeyRef`) to source it from a Secret you
manage yourself instead (an external secrets manager, ...). `valueFrom`
takes precedence whenever it's set, and each field toggles independently:

```yaml
smtp:
  password:
    valueFrom:
      secretKeyRef:
        name: smtp-credentials
        key: password
```

A credential given as `value` is stored in a chart-owned Secret,
`<release>-ticket-scanner-credentials` (one key per credential, e.g. `SMTP_PASSWORD`), and the
containers read it through `secretKeyRef`, so it never appears in a
Deployment or CronJob spec. The Secret is rendered only while at least one
credential uses `value`. A pod that reads one carries a
`checksum/credentials` annotation (sha256 of just the credentials it reads),
so changing a `value` rolls only the pods that use it. The hash is unsalted
and readable with the workload, so give `value` credentials high entropy, or
use `valueFrom`.

### web-ui-api replica count

`webUiApi` is hardcoded to 1 replica (and `Recreate`) because it owns one SQLite file on a ReadWriteOnce volume.

## Security

web-ui-api has no authentication, and some of its calls have side effects
(marking an event purchased sends email and calendar invites). With the
ingress off it is reachable only in-cluster. Turning the ingress on
publishes the dashboard and the API (same origin, app >= v0.7.0) to anyone
who can reach that host, so protect it there, e.g. with a Traefik forward-auth
or basic-auth middleware:

```yaml
ingress:
  annotations:
    traefik.ingress.kubernetes.io/router.middlewares: <namespace>-<middleware>@kubernetescrd
```

Mutating calls need an `X-Requested-With` header, so other sites cannot
trigger them from a visitor's browser; that is not authentication and does
not stop direct requests. No CORS headers are sent unless
`webUiApi.corsOrigin` is set.

The mutating routes are rate-limited per client address (app > v0.16.0; see
[Rate limit on mutating routes](https://github.com/jfms7s/ticket-live-event-scanner#rate-limit-on-mutating-routes)).
Behind an ingress the app sees only the proxy's address, so without
`webUiApi.trustedProxyCidrs` all visitors share one budget and one client can
block everyone's writes. On k3s, Traefik runs in the pod range,
`10.42.0.0/16` by default:

```yaml
webUiApi:
  trustedProxyCidrs: "10.42.0.0/16"
```

Any pod in that range can then name any client address, so let only the
ingress and this namespace reach the pod (a NetworkPolicy, which this chart
does not create).

## Resource names

Part of the chart's interface (unit tests pin them). With release `ticket-live-event-scanner` in namespace `ticket-scanner`:

| Object | Name | Example name (helm-argo-cd release; the Service is reachable at `<name>.ticket-scanner.svc`) |
|---|---|---|
| Service (web-ui-api, port 80 named `http`) | `<release>-ticket-scanner-web-ui-api` | `ticket-live-event-scanner-ticket-scanner-web-ui-api.ticket-scanner.svc` |
| Deployment (web-ui-api) | `<release>-ticket-scanner-web-ui-api` | `ticket-live-event-scanner-ticket-scanner-web-ui-api` |
| Ingress (when `ingress.enabled`) | `<release>-ticket-scanner-web-ui` | `ticket-live-event-scanner-ticket-scanner-web-ui` |
| PVC (SQLite database, unless `database.sqlite.existingClaim` is set) | `<release>-ticket-scanner-web-ui-api-data` | `ticket-live-event-scanner-ticket-scanner-web-ui-api-data` |
| Secret (credentials given as `value`) | `<release>-ticket-scanner-credentials` | `ticket-live-event-scanner-ticket-scanner-credentials` |
| ServiceMonitor (when `webUiApi.metrics.serviceMonitor.enabled`) | `<release>-ticket-scanner-web-ui-api` | `ticket-live-event-scanner-ticket-scanner-web-ui-api` |

The chart-made claim is mounted automatically. Every Ingress path goes to the web-ui-api Service by default, so a path needs no `service` key.

## Deployment

This chart creates: a Deployment + Service (+ optional Ingress) for web-ui-api, which serves the dashboard, scrapes and sends the weekly digest, and delivers the Telegram and email notifications from a database outbox (app >= v0.14.0), plus its SQLite volume and an optional ServiceMonitor (`webUiApi.metrics.serviceMonitor.enabled`).

Every pod runs as uid/gid 1000 (`fsGroup` 1000) with the `RuntimeDefault`
seccomp profile and no service account token; every container has a
read-only root filesystem, no capabilities, no privilege escalation and a
`/tmp` emptyDir.

## Uninstalling

```bash
helm uninstall my-release
```

## Upgrading to 0.15.0

The NATS broker is gone (needs app >= v0.15.0, which no longer connects to it). The `nats.*` and `networkPolicy.*` values are removed; remove them from your values. A sync that prunes the old objects also deletes the NATS volume claim, so move to this version only after app v0.14.0 or later has been delivering from the outbox for a day.

## Upgrading to 0.16.0

The libSQL/Turso database is gone: the database is always the SQLite file on the volume (app >= v0.13.0). `database.sqlite.enabled`, `database.sqlite.importFromSqld` and `turso.*` are removed; remove them from your values, and set the claim (or `existingClaim`), since the volume is no longer optional.
