#!/bin/bash
set -euo pipefail
mkdir -p /var/lib/boxd/control /run/boxd
ulimit -n 1048576 2>/dev/null || true
ulimit -l unlimited 2>/dev/null || true
exec boxd-control --config=/etc/boxd/control.toml
