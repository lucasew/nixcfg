#!/bin/bash
set -euo pipefail
share=${BOXD_SHARE:?}
config_dir=${BOXD_CONFIG_DIR:-/run/boxd-config}
data=${BOXD_DATA_DIR:?}
state=${BOXD_STATE_DIR:-/var/lib/boxd}
mkdir -p /etc/boxd/tls /run/boxd /var/log/boxd "$state" "$state/worker"
ulimit -n 1048576 2>/dev/null || true
ulimit -l unlimited 2>/dev/null || true
[ -c /dev/kvm ] || { echo "boxd-worker: /dev/kvm not available" >&2; exit 1; }
mkdir -p /etc/boxd/docker
printf '{}\n' > /etc/boxd/docker/config.json
chmod 0600 /etc/boxd/docker/config.json
export DOCKER_CONFIG=/etc/boxd/docker
mkdir -p "$data"/images "$data"/vms "$data"/kernels "$data"/sdk "$data"/state/worker \
  "$state/automations/registry" "$state/automations/bundles" "$state/textfile"
install -m 0644 "$share/vmlinux" "$data/vmlinux"
install -m 0644 "$share/initrd.img" "$data/initrd.img"
install -m 0644 "$share/uefi.fd" "$data/uefi.fd"
for f in boxd boxd-automations run xclip-shim; do
  install -m 0755 "$share/sdk/$f" "$data/sdk/$f"
done
for f in boxd.exe run.exe; do
  [ ! -f "$share/sdk/$f" ] || install -m 0644 "$share/sdk/$f" "$data/sdk/$f"
done
rm -rf "$state/automations/registry/v2"
cp -a "$share/automations-registry/v2" "$state/automations/registry/"
state_dir=$(sed -n 's/^raft_dir = "\(.*\)\/raft"/\1/p' "$config_dir/worker.toml")
[ -n "$state_dir" ] && mkdir -p "$state_dir"
if [ -n "${DOCKER_HOST:-}" ]; then
  for _ in $(seq 1 60); do [ -S "${DOCKER_HOST#unix://}" ] && break; sleep 1; done
fi
exec boxd-worker --config="$config_dir/worker.toml"
