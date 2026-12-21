#!/bin/sh
# Start media containers only after the HDD is mounted at /mnt/data.
# Called from rc.local at boot and from the block hotplug handler.
PATH=/usr/sbin:/usr/bin:/sbin:/bin
MNT=/mnt/data
CONTAINERS="qbittorrent jellyfin"

i=0
while [ $i -lt 60 ]; do
    # Proceed only when both the HDD mount and the Docker daemon are ready
    if grep -qs " $MNT " /proc/mounts && docker info >/dev/null 2>&1; then
        docker start $CONTAINERS >/dev/null
        logger -t media-guard "HDD mounted, started: $CONTAINERS"
        exit 0
    fi
    i=$((i + 1))
    sleep 5
done
logger -t media-guard "HDD not mounted after 5 min, containers left stopped"
