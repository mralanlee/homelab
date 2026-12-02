#!/usr/bin/env bash
# Second Blocky instance, outside Kubernetes: an LXC on a Proxmox node, with
# the same config as charts/blocky. Run from the repo root, on a machine that
# has helm, dig and SSH access to the node.
#
#   scripts/blocky-lxc.sh create root@NODE CTID IP/CIDR GATEWAY STORAGE [BRIDGE]
#   scripts/blocky-lxc.sh update root@NODE CTID IP/CIDR
#
# create: new container, Blocky installed and started. Refuses if CTID exists.
# update: new config and binary into the existing container, restart.
# Lost or broken container: `pct destroy CTID` on the node, then create again.
set -euo pipefail

usage() { sed -n '2,12p' "$0"; exit 1; }
[ $# -ge 4 ] || usage
MODE=$1 HOST=$2 CTID=$3 IP=$4 GW=${5:-} STORAGE=${6:-} BRIDGE=${7:-vmbr0}
case $MODE in
  create) [ -n "$GW" ] && [ -n "$STORAGE" ] || usage ;;
  update) ;;
  *) usage ;;
esac

CHART=charts/blocky
VERSION=$(awk '/^appVersion:/ {gsub(/"/, "", $2); print $2}' "$CHART/Chart.yaml")
# Same config as the chart. Only the port differs: 53 here, the pod is non-root.
CONFIG=$(helm template blocky "$CHART" --show-only templates/configmap.yaml \
  --set blocky.config.ports.dns=53 | awk 'f {sub(/^    /, ""); print} /config.yml: \|/ {f=1}')
grep -q '^upstreams:' <<<"$CONFIG" || { echo "could not render the Blocky config" >&2; exit 1; }

# Runs on the Proxmox node.
remote() {
  set -euo pipefail
  mode=$1 ctid=$2 ip=$3 gw=$4 storage=$5 bridge=$6 version=$7 config_b64=$8

  if [ "$mode" = create ]; then
    if pct status "$ctid" >/dev/null 2>&1; then
      echo "container $ctid already exists: use update, or destroy it first" >&2; exit 1
    fi
    pveam update >/dev/null
    # The list also holds other architectures: take the node's own.
    tmpl=$(pveam available --section system | awk -v a="_$(dpkg --print-architecture)." \
      '/debian-1[23]-standard/ && index($2, a) {print $2}' | sort -V | tail -1)
    [ -n "$tmpl" ] || { echo "no Debian template for this node" >&2; exit 1; }
    pveam list local | grep -q "$tmpl" || pveam download local "$tmpl"
    pct create "$ctid" "local:vztmpl/$tmpl" --hostname blocky --unprivileged 1 --features nesting=1 \
      --cores 1 --memory 256 --swap 0 --rootfs "$storage:2" \
      --net0 "name=eth0,bridge=$bridge,ip=$ip,gw=$gw" \
      --nameserver "$gw" --onboot 1 --start 1
    sleep 5
    # Blocky fetches its blocklists over HTTPS.
    pct exec "$ctid" -- bash -c 'apt-get update -qq && apt-get install -y -qq ca-certificates >/dev/null'
  fi

  case $(uname -m) in x86_64) arch=x86_64 ;; aarch64) arch=arm64 ;; *) echo "unknown arch" >&2; exit 1 ;; esac
  work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
  base=https://github.com/0xERR0R/blocky/releases/download/$version
  file=blocky_${version}_Linux_$arch.tar.gz
  wget -q -P "$work" "$base/$file" "$base/blocky_checksums.txt"
  (cd "$work" && grep " $file\$" blocky_checksums.txt | sha256sum -c - >/dev/null)
  tar -xzf "$work/$file" -C "$work" blocky
  echo "$config_b64" | base64 -d > "$work/config.yml"
  cat > "$work/blocky.service" <<'UNIT'
[Unit]
Description=Blocky DNS proxy
After=network-online.target
Wants=network-online.target

[Service]
ExecStart=/usr/local/bin/blocky --config /etc/blocky/config.yml
Restart=always
RestartSec=2

[Install]
WantedBy=multi-user.target
UNIT
  pct exec "$ctid" -- mkdir -p /etc/blocky
  pct push "$ctid" "$work/blocky" /usr/local/bin/blocky --perms 755
  pct push "$ctid" "$work/config.yml" /etc/blocky/config.yml
  pct push "$ctid" "$work/blocky.service" /etc/systemd/system/blocky.service
  pct exec "$ctid" -- bash -c 'systemctl daemon-reload && systemctl enable -q blocky && systemctl restart blocky'
  sleep 3
  pct exec "$ctid" -- systemctl is-active blocky
}

# shellcheck disable=SC2029  # expanded here on purpose
ssh "$HOST" "$(declare -f remote); remote '$MODE' '$CTID' '$IP' '$GW' '$STORAGE' '$BRIDGE' '$VERSION' '$(base64 <<<"$CONFIG" | tr -d '\n')'"

# Self-check from here: it must resolve, and it must block. The lists load in
# the background after start, so give blocking a minute.
addr=${IP%/*}
[ -n "$(dig +short +time=3 +tries=2 "@$addr" example.com)" ] || { echo "FAIL: $addr does not resolve example.com" >&2; exit 1; }
for _ in $(seq 1 20); do
  [ "$(dig +short +time=3 "@$addr" googlesyndication.com | head -1)" = 0.0.0.0 ] && { echo "OK: blocky $VERSION on $addr resolves and blocks"; exit 0; }
  sleep 3
done
echo "FAIL: $addr resolves but does not block googlesyndication.com" >&2; exit 1
