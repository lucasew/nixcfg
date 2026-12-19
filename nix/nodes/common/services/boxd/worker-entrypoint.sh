#!/bin/bash
set -euo pipefail
share=/usr/local/share/boxd
mkdir -p /etc/boxd/tls /run/boxd /var/log/boxd /var/lib/boxd /var/lib/boxd/worker
ulimit -n 1048576 2>/dev/null || true
ulimit -l unlimited 2>/dev/null || true
[ -c /dev/kvm ] || { echo "boxd-worker: /dev/kvm not available" >&2; exit 1; }
cp /etc/boxd-src/worker.toml /etc/boxd/worker.toml
chmod 0600 /etc/boxd/worker.toml
mkdir -p /etc/boxd/docker
printf '{}\n' > /etc/boxd/docker/config.json
chmod 0600 /etc/boxd/docker/config.json
export DOCKER_CONFIG=/etc/boxd/docker
data=/mnt/boxd-data
mkdir -p "$data"/images "$data"/vms "$data"/kernels "$data"/sdk "$data"/state/worker \
  /var/lib/boxd/automations/registry /var/lib/boxd/automations/bundles /var/lib/boxd/textfile
install -m 0644 "$share/vmlinux" "$data/vmlinux"
install -m 0644 "$share/initrd.img" "$data/initrd.img"
install -m 0644 "$share/uefi.fd" "$data/uefi.fd"
for f in boxd boxd-automations run xclip-shim; do
  install -m 0755 "$share/sdk/$f" "$data/sdk/$f"
done
for f in boxd.exe run.exe; do
  [ ! -f "$share/sdk/$f" ] || install -m 0644 "$share/sdk/$f" "$data/sdk/$f"
done
rm -rf /var/lib/boxd/automations/registry/v2
cp -a "$share/automations-registry/v2" /var/lib/boxd/automations/registry/
state=$(sed -n 's/^raft_dir = "\(.*\)\/raft"/\1/p' /etc/boxd/worker.toml)
[ -n "$state" ] && mkdir -p "$state"
if [ -f /etc/boxd-src/guest-fw-args ]; then
  # shellcheck disable=SC2046
  boxd-guest-fw $(cat /etc/boxd-src/guest-fw-args)
fi
boxd-guest-fw --routed --verify
if [ -f /etc/boxd-src/wait-for ]; then
  read -r wait_host wait_port < /etc/boxd-src/wait-for
  i=0
  while ! timeout 2 bash -c "exec 3<>/dev/tcp/$wait_host/$wait_port" 2>/dev/null; do
    i=$((i + 1))
    if [ "$i" -gt 150 ]; then
      echo "boxd-worker: timed out waiting for $wait_host:$wait_port" >&2
      exit 1
    fi
    sleep 2
  done
fi
for _ in $(seq 1 60); do
  [ -S /run/boxd/docker.sock ] && break
  sleep 1
done
exec boxd-worker --config=/etc/boxd/worker.toml
