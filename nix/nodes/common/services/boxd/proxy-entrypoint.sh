#!/bin/bash
set -euo pipefail
mkdir -p /var/lib/boxd/proxy /run/boxd
ulimit -n 1048576 2>/dev/null || true
ulimit -l unlimited 2>/dev/null || true
[ -L /var/lib/boxd/downloads ] || ln -sfn /usr/local/share/boxd/downloads /var/lib/boxd/downloads
exec boxd-proxy --config=/etc/boxd/proxy.toml
