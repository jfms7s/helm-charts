# tradelab-helm

A Helm chart for deploying [tradelab](https://github.com/jfms7s/tradelab), a
platform to test investment agents on a simulated stock market with real minute
prices, then run a trusted one with fake money on live prices. One pod runs
three containers from one image (`ghcr.io/jfms7s/tradelab`), all sharing one
SQLite database under `/data`:

- `api`: `tradelab-app serve`, the dashboard and its API on port 8080;
- `worker`: `tradelab-app worker`, queued replay runs;
- `live`: `tradelab-app live`, the live driver (live prices, fake money).

An optional nightly CronJob copies the database with `tradelab-app backup`. The
image is private, so set a pull secret.

## Prerequisites

- Kubernetes 1.23+ (`batch/v1` CronJob, `ttlSecondsAfterFinished`)
- Helm 3.0+
- linux/amd64 nodes: the image is built for amd64 only, so on a cluster with
  other architectures set `nodeSelector: {kubernetes.io/arch: amd64}`
- A Secret with the Alpaca paper keys `APCA_API_KEY_ID` and
  `APCA_API_SECRET_KEY` (needed while `live.enabled`)

## Installing the Chart

```bash
helm install my-release . \
  --set imagePullSecrets[0].name=ghcr-pull \
  --set alpaca.existingSecret=tradelab-alpaca \
  --set persistence.claim.size=5Gi \
  --set persistence.volume.persistentVolumeClaim.claimName=my-release-tradelab-data
```

## Configuration

| Parameter | Description | Default |
|-----------|-------------|---------|
| `image.repository` / `image.tag` / `image.pullPolicy` | tradelab image, for every container and the backup | `ghcr.io/jfms7s/tradelab:v0.3.0` |
| `imagePullSecrets` | Pull secrets (the image is private) | `[]` |
| `host` | Ingress host, a bare DNS name; also in the api's `TRADELAB_ALLOWED_HOSTS` after the pod IP. Rendering fails on a scheme, port, path, wildcard or whitespace | `""` |
| `alpaca.existingSecret` | Secret with `APCA_API_KEY_ID` and `APCA_API_SECRET_KEY`, for worker and live only (never the api). Rendering fails while `live.enabled` and this is empty | `""` |
| `ollama.url` | `TRADELAB_OLLAMA_URL` for api, worker and live: the Ollama the LLM agents call (e.g. `http://192.168.10.11:11434`). Empty: not set, and the app uses its default `http://localhost:11434`. Rendering fails unless it is an `http://` or `https://` URL with a host and no whitespace | `""` |
| `api.resources` | api container resources | `{}` |
| `worker.enabled` / `worker.requestsPerMinute` / `worker.resources` | The worker container and its Alpaca pace (`TRADELAB_ALPACA_REQUESTS_PER_MINUTE`) | `true` / `110` / `{}` |
| `live.enabled` / `live.requestsPerMinute` / `live.resources` | The live container and its Alpaca pace | `true` / `60` / `{}` |
| `persistence.volume` | Volume source (excl. `name`) for `/data`; rendering fails while empty | `{}` |
| `persistence.claim` | `{storageClassName, size}`: when `size` is set, render a PVC `<release>-tradelab-data` (RWO, kept on uninstall/prune; empty class = cluster default); point `persistence.volume` at it | unset |
| `persistence.subPath` | Subdirectory of the volume to mount as `/data` | `""` |
| `seLinuxLevel` | `seLinuxOptions.level` for the app pod and the backup Job; required while `backup.enabled` | `""` |
| `tmpSizeLimit` | `sizeLimit` of every `/tmp` emptyDir (app pod and backup Job) | unset |
| `backup.enabled` / `backup.schedule` / `backup.keep` | Nightly backup CronJob, its schedule and the copies kept | `false` / `30 2 * * *` / `14` |
| `backup.volume` | Volume source (excl. `name`) for `/backup`; required when enabled | `{}` |
| `backup.claim` | `{storageClassName, size}`: when enabled and `size` is set, render a PVC `<release>-tradelab-backup` (kept on uninstall/prune) | unset |
| `backup.workSizeLimit` | `sizeLimit` of the `/work` emptyDir (one copy of the database) | unset |
| `backup.resources` | Backup container resources | `{}` |
| `metrics.serviceMonitor.enabled` / `.interval` / `.labels` | ServiceMonitor for `GET /metrics` on the Service's `http` port | `false` / `30s` / `{}` |
| `networkPolicy.enabled` | A NetworkPolicy for the app pod (not the backup Job); see [Network policy](#network-policy) | `false` |
| `networkPolicy.ingress.from` | NetworkPolicyPeer objects allowed on the `http` port; rendering fails while empty | k3s Traefik (`kube-system`) and Prometheus (`monitoring`) |
| `networkPolicy.egress.dns` | NetworkPolicyPeer objects for DNS (UDP/TCP 53); empty drops the rule | `kube-system` pods with `k8s-app: kube-dns` |
| `networkPolicy.egress.https` | ipBlock objects (`{cidr, except}`) for TCP 443, Alpaca's hosts; empty drops the rule | `0.0.0.0/0` minus private, CGNAT, link-local and loopback ranges |
| `networkPolicy.egress.ollama` | `{cidr, port}` per Ollama server; rendering fails while `ollama.url` is set and this is empty | `[]` |
| `networkPolicy.egress.extraRules` | Further NetworkPolicyEgressRule objects, as given | `[]` |
| `nodeSelector` / `affinity` / `tolerations` | App pod placement (the backup Job takes `nodeSelector` and `tolerations`, and follows the app pod by affinity). The image is amd64 only: set `kubernetes.io/arch: amd64` on mixed clusters | unset |
| `securityContext` / `podSecurityContext` | Container/pod settings, for every container and the backup | hardened (uid/gid 65532, read-only root, drop ALL, seccomp RuntimeDefault, fsGroup 65532) |
| `ingress.enabled` / `ingress.className` / `ingress.annotations` | Ingress for `host` on `/`; rendering fails without `host` | disabled |

### Persistent storage

`/data` holds the SQLite database (WAL mode) and the price store, shared by the
three containers of the one pod. WAL needs a local block volume: use a
ReadWriteOnce iSCSI claim, never NFS or a ReadWriteMany volume. The containers
run as uid 65532, so the volume must be writable by it (`fsGroup: 65532` does
that for claims). Leaving `persistence.volume` unset fails the render, so data
is never lost silently.

### The Host check

The app answers only to the Host names in `TRADELAB_ALLOWED_HOSTS`. The chart
sets it to `$(POD_IP),<host>`: Kubernetes expands the pod's own IP, which the
kubelet's probes and Prometheus send as Host, so both pass without any
exemption in the app.

The chart starts the api with `--allow-remote`, and with that flag the app
refuses the loopback names (`localhost`, `127.0.0.1`, `[::1]`) as Host, so a
pod cannot get past the check with `Host: localhost`. It also refuses every
POST, PUT, PATCH and DELETE that has no non-empty `X-authentik-username`
header, which the Authentik outpost adds. Reads need no header.

Break-glass, when the Ingress or Authentik is down: `kubectl port-forward`
still reaches the pod (it does not pass through the NetworkPolicy), but a
browser on `localhost` gets 400. Use `curl` with the pod IP as Host, and the
identity header for anything that changes data:

```bash
POD_IP=$(kubectl -n tradelab get pod -l app.kubernetes.io/component=app -o jsonpath='{.items[0].status.podIP}')
kubectl -n tradelab port-forward deploy/tradelab-tradelab 8080:8080 &
curl -H "Host: $POD_IP" http://127.0.0.1:8080/api/health
curl -X POST -H "Host: $POD_IP" -H 'X-authentik-username: <you>' http://127.0.0.1:8080/api/...
```

### Network policy

The app has no login. Behind the Ingress, the Authentik outpost signs the user
in and adds `X-authentik-username`, but any pod in the cluster could send that
header itself, and reads under `/api` need no identity at all. With
`networkPolicy.enabled`, a NetworkPolicy makes the app pod reachable only from
the peers in `networkPolicy.ingress.from` (by default k3s's Traefik and
Prometheus) on the `http` port, and lets it out only to:

- DNS (`networkPolicy.egress.dns`);
- TCP 443 to `networkPolicy.egress.https`, for Alpaca (`data.alpaca.markets`
  and `paper-api.alpaca.markets`). NetworkPolicy matches addresses, not names,
  and Alpaca publishes no address range, so the default is the public IPv4
  internet without the private, CGNAT, link-local and loopback ranges: the pod
  can reach no other pod, Service or LAN host there. To pin it to Alpaca's
  current addresses, list them as `/32`s, and re-check them if the live driver
  stops getting prices;
- each Ollama server in `networkPolicy.egress.ollama`, on its port only. A
  server saved in the dashboard's Ollama pool needs an entry too, or the LLM
  agents cannot reach it.

The backup Job is not selected: it uses no network.

NetworkPolicy only works on a CNI that enforces it. k3s does, through its
embedded kube-router policy controller (unless it was started with
`--disable-network-policy`); kube-router lets the kubelet's probes in from the
node without a rule. On another CNI, check both before enabling: a policy that
is not enforced looks like protection and is not, and one that is too tight
cuts off the dashboard or the scrape.

### Probes

The api's startup and readiness probes hit `GET /api/health` (the startup
probe allows up to 5 minutes). `/api/health` answers 500 when the database
cannot be read, so the liveness probe asks for `GET /` (the dashboard's page,
which reads no database) instead: a passing database error takes the pod out of
the Service, it does not restart it. The worker and live containers have no
probes.

The three containers are one pod, so a pod is Ready only while all three are.
When `worker` or `live` crash-loops, the pod turns NotReady and the Service and
Ingress drop it: the dashboard is unreachable exactly when you would look at
it. Read the failing container's logs (`kubectl logs <pod> -c live`) then.

### Alpaca keys

Only `worker` and `live` get the keys, from `alpaca.existingSecret`. The live
driver exits 9 without them, so the chart refuses to render with `live.enabled`
and no Secret. The worker alone runs without keys on stored prices. The two
share Alpaca's limit of 200 requests a minute: keep `worker.requestsPerMinute`
and `live.requestsPerMinute` below it together.

### Backup

With `backup.enabled`, a CronJob `<release>-tradelab-backup` runs
`tradelab-app backup --to /backup --work /work --keep <keep>`: SQLite's online
backup (safe while the app writes) into `/work`, a local `emptyDir`, then kept
on `/backup` (`backup.volume`; NFS is fine there) with the newest `keep`
copies. `concurrencyPolicy: Forbid`, `activeDeadlineSeconds: 900` (a SIGTERM is
only handled once SQLite's copy call returns, so the deadline is the backstop),
`backoffLimit: 2`, finished Jobs deleted after a day. `/data` is mounted
read-write, since SQLite's WAL needs its `-shm` file even to read. The data
claim is RWO, so the Job has a required pod affinity to the app pod's node.
`seLinuxLevel` is required while `backup.enabled` (the render fails without
it): the Job shares the app pod's level, so its start never relabels the volume
and locks the running app out of `/data`. Nodes without SELinux ignore the
level. `backup.workSizeLimit` and `tmpSizeLimit` cap `/work` and `/tmp`.

### Hardening

Defaults are hardened: non-root uid/gid 65532, read-only root filesystem (a
`/tmp` emptyDir is mounted), no privilege escalation, all capabilities dropped,
`RuntimeDefault` seccomp, `fsGroup` 65532, no service account token.

## Deployment

A Deployment (one replica, `Recreate`, `terminationGracePeriodSeconds: 60`:
SQLite has one writer pod) + Service (+ optional Ingress, PVCs, backup CronJob
and ServiceMonitor).

## Resource names

Part of the chart's interface (unit tests pin them). With release `tradelab` in namespace `tradelab`:

| Object | Name | Example |
|---|---|---|
| Service (port `http` 8080) | `<release>-tradelab` | `tradelab-tradelab.tradelab.svc` |
| Deployment / Ingress / ServiceMonitor | `<release>-tradelab` | `tradelab-tradelab` |
| Data PVC (when `persistence.claim.size` is set) | `<release>-tradelab-data` | `tradelab-tradelab-data` |
| Backup PVC and CronJob | `<release>-tradelab-backup` | `tradelab-tradelab-backup` |

A chart-made claim is not mounted automatically: point `persistence.volume` (or
`backup.volume`) at its `persistentVolumeClaim.claimName`.

## Uninstalling

```bash
helm uninstall my-release
```

Chart-created PVCs are kept on uninstall; delete them by hand to remove the data.
