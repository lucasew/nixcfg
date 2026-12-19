#!/bin/sh
set -eu
sizes=$1
image_name=$2
image_tag=$3
i=0
until podman exec boxd-control boxd-ctl --socket /run/boxd/control.sock status 2>/dev/null | grep -q 'this node'; do
  i=$((i + 1))
  if [ "$i" -gt 150 ]; then
    podman exec boxd-control boxd-ctl --socket /run/boxd/control.sock status || true
    exit 1
  fi
  sleep 2
done
podman exec boxd-control boxd-ctl --socket /run/boxd/control.sock sync-config
podman exec boxd-control boxd-ctl --socket /run/boxd/control.sock license init-cluster-id || true
podman exec boxd-control boxd-ctl --socket /run/boxd/control.sock cluster-config set machine_specs on || true
# shellcheck disable=SC2086
podman exec boxd-control boxd-ctl --socket /run/boxd/control.sock machine-sizes set $sizes
podman exec boxd-control boxd-ctl --socket /run/boxd/control.sock image set --name "$image_name" --tag "$image_tag"
