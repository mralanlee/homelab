# openobserve

Wraps `openobserve-standalone` (openobserve chart 1.1.5, image v1.1.2), single-node
local-disk mode — no MinIO, no HA dependencies.

- 50Gi PVC on `truenas-iscsi` (`allowVolumeExpansion: true` — bump `size` to grow)
- 30-day retention for all streams (`ZO_COMPACT_DATA_RETENTION_DAYS`)
- Root credentials pulled from 1Password by external-secrets (item `openobserve-root`
  → Secret `openobserve-root`), never stored in git
- HTTPRoute on `openobserve.k8s.shimmerlabs.xyz` via the shared `homelab` gateway
- ServiceMonitor labeled `release: kube-prometheus-stack` so Prometheus scrapes OO's metrics

## Auth: no SSO

OpenObserve OSS v1.x has no OIDC path — the old Dex integration (`ZO_DEX_*`) was
removed and native OIDC is enterprise-only. Login is the root user stored in the
1Password item `openobserve-root` (vault `shimmer-labs`). Create it once:

```sh
op item create --vault shimmer-labs --category login --title openobserve-root \
  --generate-password='letters,digits,symbols,32' username=openobserve@shimmerlabs.xyz
```

OpenObserve refuses to start unless the password has a lowercase letter, an uppercase
letter, a digit and a special character.

## Ingesting telemetry (OTLP)

The service speaks OTLP in-cluster; applications need no collector in between
(pod logs are tailed by `charts/otel-collector`):

- HTTP: `http://openobserve.openobserve:5080/api/default/v1/traces` (and `/v1/logs`, `/v1/metrics`)
- gRPC: `openobserve.openobserve:5081`

Auth is basic auth as the ingest user `ingest@shimmerlabs.xyz` (1Password item
`openobserve-ingest`), not root. The user was created by hand through
`POST /api/default/users` with role `admin`: the open-source build rejects every
lower role ("Custom roles not allowed").

## Functions, pipelines and dashboards in git

`files/provision/` holds them as JSON, named `function-*`, `pipeline-*` and
`dashboard-*`. After each ArgoCD sync the PostSync Job `openobserve-provision`
runs `provision.py`, which creates or updates each one through the API as root.
Objects are matched by name (dashboards by title).

- Change them in git, not in the UI: the next sync overwrites UI edits
- To add one: build it in the UI, export its JSON into `files/provision/`, and
  delete the server-set ids (`pipeline_id`, `version`, `dashboardId`)
- Removing a file does not delete the object in OpenObserve
- Now there: the OPNsense firewall log (stream `opnsense`, fed by
  `charts/otel-collector`): function `opnsense_geo` adds country, city,
  coordinates and network owner for `src_ip`; pipeline `opnsense-geo` runs it at
  ingest; dashboard `Firewall: OPNsense`
- Also there: dashboard `Network: Traffic`, bandwidth per LAN host from OPNsense
  NetFlow (stream `netflow`)
- Also there: dashboard `DNS: Blocky`, queries and blocks per device from the
  Blocky query log (pod logs in stream `k8s`, JSON fields read with `spath`).
  Kubernetes instance only: the LXC instance does not ship its log
- In a dashboard file, a table panel shows only the columns listed in its `x`
  and `y` fields, and a map panel needs `layer_type` in its query config. A
  query that returns rows is not enough

## Deploy

Synced by ArgoCD (app-of-apps, namespace `openobserve`, wave 10). Push to `main` deploys.
