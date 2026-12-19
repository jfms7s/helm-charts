# meiun-helm

Deploys [meiun](https://github.com/jfms7s/meiun), a village sim whose villagers are LLM-driven, as four parts behind one host:

| Part | Image | Notes |
|---|---|---|
| `api` | `ghcr.io/jfms7s/meiun-api` | Better Auth, tRPC, SSE on 3000; runs the database migrations on start; metrics on 9464 |
| `worker` | `ghcr.io/jfms7s/meiun-worker` | the village scheduler, the minds' job queue, Web Push; one replica, Recreate; metrics on 9464 |
| `web` | `ghcr.io/jfms7s/meiun-web` | the PWA, static files on nginx-unprivileged (8080) |
| `postgres` | `docker.io/pgvector/pgvector` (pg18) | optional (`postgres.enabled`); one replica, Recreate, on a persistent volume |

The Ingress serves one host: `/trpc` and `/api` go to the API, everything else to the PWA. The app sets no CORS headers, so the two must share the origin. The metrics port is never routed; enable `metrics.serviceMonitor` for Prometheus.

## Required values

- `host`: the bare public hostname. `BETTER_AUTH_URL` and `WEB_ORIGIN` are `https://<host>`.
- `betterAuthSecret`: at least 32 characters.
- With the in-chart Postgres: `postgres.password` and a persistent `postgres.persistence.volume` (the chart can create the claim with `postgres.persistence.claim`). Otherwise `database.url`.

Credentials are `{value, valueFrom}` maps; `valueFrom` (for example a `secretKeyRef`) wins and is passed to the env var unchanged. The chart never generates a secret, and the render fails while a required one is unset or `CHANGE_ME`.

## Credentials and the chart Secret

A credential given as `value` is stored in a chart-owned Secret, `<release>-meiun-credentials`, and the workloads read it with `secretKeyRef`: it never appears in a pod spec. The Secret holds only the credentials a rendered workload reads (an unset optional one, or the Postgres password when `postgres.enabled` is false, is left out), and it is not rendered at all when every credential uses `valueFrom`. The keys are the env var names (`BETTER_AUTH_SECRET`, `POSTGRES_PASSWORD`, `MEIUN_LOCAL_API_KEY`, `ANTHROPIC_API_KEY`, `OIDC_CLIENT_ID`, `OIDC_CLIENT_SECRET`, `VAPID_PUBLIC_KEY`, `VAPID_PRIVATE_KEY`); the API, the worker and Postgres share the one `POSTGRES_PASSWORD` key.

A pod that reads a `value` credential carries a `checksum/credentials` annotation (a sha256 of only the values it reads), so it rolls when one of them changes. A pod whose credentials all use `valueFrom` has no annotation. The hash is unsalted, so like any hash of a secret it can be brute-forced offline: give a `value` credential high entropy, or use `valueFrom`.

## Optional values

- `oidc`: login through an OpenID Connect provider, on when `issuer`, `clientId` and `clientSecret` are all set. Register `https://<host>/api/auth/callback/<providerId>` (default `homelab`) as the redirect URI.
- `vapid`: Web Push, on when `subject`, `publicKey` and `privateKey` are all set. The private key reaches the worker only.
- `minds`: the model routes (`MEIUN_*`) and `anthropicApiKey`, given to the API and the worker.
- `minds.globalTokensPerDay`: a daily token budget shared by every village (`MEIUN_GLOBAL_TOKENS_PER_DAY`, API and worker). Blank or `0` leaves it off.
- `api.maxVillagesPerOwner`: how many villages one player may own (`MEIUN_MAX_VILLAGES_PER_OWNER`, API only). Default `3`; `0` turns the cap off; blank leaves the app's default.
- `api.extraEnv`, `worker.extraEnv`: extra env vars, each `{name, value}` or `{name, valueFrom}`. A `valueFrom` (for example a `secretKeyRef`) wins and is passed through unchanged.

`ci/test-values.yaml` has valid dummy values for linting and the unit tests.
