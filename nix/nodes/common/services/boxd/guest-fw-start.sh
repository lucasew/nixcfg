#!/bin/bash
set -euo pipefail
# shellcheck disable=SC2046
boxd-guest-fw $(cat /run/boxd-config/guest-fw-args)
boxd-guest-fw --routed --verify
