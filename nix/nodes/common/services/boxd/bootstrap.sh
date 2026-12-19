#!/bin/sh
set -eu
sizes=$1
image_name=$2
image_tag=$3

ctl() {
  boxd-ctl --socket /run/boxd/control.sock "$@"
}

i=0
until ctl status 2>/dev/null | grep -q 'this node'; do
  i=$((i + 1))
  if [ "$i" -gt 150 ]; then
    ctl status || true
    exit 1
  fi
  sleep 2
done
ctl sync-config
ctl license init-cluster-id || true
ctl cluster-config set machine_specs on || true
# shellcheck disable=SC2086
ctl machine-sizes set $sizes
ctl image set --name "$image_name" --tag "$image_tag"
