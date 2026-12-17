#!/bin/bash
set -euo pipefail

# Wait up to 20s for both lan0 and wan0 to be renamed and registered by udev/drivers
for _ in $(seq 1 40); do
    if [[ -d /sys/class/net/lan0 && -d /sys/class/net/wan0 ]]; then
        exit 0
    fi
    sleep 0.5
done

echo "Warning: timed out waiting for lan0/wan0; current interfaces: $(ls /sys/class/net | tr '\n' ' ')" >&2
exit 0
