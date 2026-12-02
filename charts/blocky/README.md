# blocky

[Blocky](https://0xerr0r.github.io/blocky/) v0.37.0: a DNS proxy that blocks ad
and tracker domains. Plain templates, no upstream chart. Listens on
`10.22.6.54` (UDP and TCP 53).

```
LAN client → Blocky (10.22.6.54) → Unbound on OPNsense (10.22.0.1) → internet
```

- Two replicas on different nodes. Blocky keeps no state: the whole setup is
  `blocky.config` in `values.yaml`
- Blocklist: Hagezi Pro. Loaded in the background at start and every 24h, so a
  list host that is down does not stop DNS
- `k8s.shimmerlabs.xyz` and all other names resolve through Unbound, as before
- Query log: one JSON line per query on stdout, shipped by `charts/otel-collector`
  to OpenObserve stream `k8s` (filter `k8s_namespace_name = 'blocky'`)
- Metrics: ServiceMonitor, scraped by kube-prometheus-stack
- The client address is kept (`externalTrafficPolicy: Local`), so the query log
  shows which device asked

## Second instance outside Kubernetes

DNS for the house must not depend on the cluster alone. `scripts/blocky-lxc.sh`
makes a small LXC on a Proxmox node that runs the same Blocky version with the
same config, rendered from this chart's `values.yaml`:

```sh
# new container (Debian, unprivileged, 1 core, 256 MB, 2 GB, starts on boot)
scripts/blocky-lxc.sh create root@NODE CTID 10.22.1.54/16 10.22.0.1 local-lvm
# after a config or version change in this chart
scripts/blocky-lxc.sh update root@NODE CTID 10.22.1.54/16
```

The running instance is container 119 on `singed` (`root@10.22.1.4`), address
`10.22.1.54`. Keep the address outside the DHCP pool (`10.22.0.10` to
`10.22.0.245`). Use the node's address for SSH: the `*.pve.int` names point at
the Caddy proxy, not at the node.

It ends with a check from your machine: the address must resolve
`example.com` and answer `0.0.0.0` for a blocked name. Nothing in the container
is worth saving: if it breaks, `pct destroy CTID` and create again.

Pick an address outside the Cilium pool (`10.22.6.10` to `10.22.8.254`) and the
DHCP range, a node that does not carry the whole cluster, and local storage.
DHCP then hands out both addresses, `10.22.6.54` and the LXC's. Its query log
stays in the container (`journalctl -u blocky`).

## Who should use it

Phones, laptops, TVs: through DHCP on OPNsense. **Not** the servers: Proxmox,
k8s nodes and TrueNAS stay on Unbound (`10.22.0.1`), so the cluster never needs
Blocky to start Blocky, and nothing you need for repairs depends on it.

## If DNS breaks

Set the DHCP DNS server on OPNsense back to `10.22.0.1`. Blocking is off, DNS
works, debug at leisure.

## Everyday

- **Something is wrongly blocked:** add the domain under
  `blocking.allowlists.ads` in `values.yaml`, merge.
- **Pause blocking** (in-cluster API, no login, not exposed on the LAN):
  `kubectl -n blocky exec deploy/blocky -- /app/blocky blocking disable --duration 10m`
  (one replica only: run it per pod, or scale to 1 while testing)
- **Test:** `dig @10.22.6.54 googlesyndication.com` answers `0.0.0.0`;
  `dig @10.22.6.54 openobserve.k8s.shimmerlabs.xyz` answers the gateway address.

## Deploy

Registered in `charts/argocd-apps` (namespace `blocky`). That chart is a manual
release: the Application has to be applied once by hand, then pushes to `main`
deploy.
