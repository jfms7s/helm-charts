## Summary

<!-- What changes and why. Link the issue or note it resolves. -->

## Chart(s) and new version(s)

<!-- e.g. `firstdime-helm` 0.16.0 -> 0.17.0. Every change to what a chart publishes needs a bump (see AGENTS.md, "Chart Versions"). -->

## Checks

<!-- Paste the tail of `make test`, and the `make check-version` line for each touched chart. -->

```
```

## Verified on a running app

<!--
Required when the change alters how an app is configured: env vars, mounted config files,
app flags or arguments. Rendering, linting and unit tests cannot show that the app reads
a key, so cite what you observed on a running instance: a pod log line, UI behaviour, or
command output, with the date and the image tag it ran. Never paste a secret value or an
env dump. See AGENTS.md, "Verification".

Otherwise write: n/a: Kubernetes shape only (or n/a: docs / chart metadata only).
-->

## Consumer impact

<!-- Does helm-argo-cd need a chart pin bump, a values change, or nothing? Merging publishes the chart; it deploys nothing. -->
