#!/bin/sh
# CPU affinity policy:
#   A76 (4-7) -> network data path (IRQ, softirq, Tailscale/WireGuard)
#   A55 (0-3) -> background services (Docker, SMB, telemetry, web UI)
# cpu4 carries the WAN IRQ, so Tailscale is kept on 5-7 to avoid contention.

BACKGROUND="0-3"
NETWORK="5-7"

pin() {
  mask="$1"; shift
  for name in "$@"; do
    for pid in $(pgrep -f "$name" 2>/dev/null); do
      # Pin every thread, not just the main one
      for t in /proc/$pid/task/*; do
        taskset -pc "$mask" "$(basename $t)" >/dev/null 2>&1
      done
    done
  done
}

pin "$NETWORK"    tailscaled
pin "$BACKGROUND" dockerd containerd containerd-shim-runc-v2 \
                  smbd nmbd collectd uhttpd wsdd2 avahi-daemon
