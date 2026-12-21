#!/bin/sh
# Copy finished Home Assistant backups from the eMMC to the external disk.
# Keeps the newest $KEEP copies. Does nothing if the disk is not mounted.
MNT=${MNT:-/mnt/data}
SRC=${SRC:-/opt/docker/homeassistant/config/backups}
DST=${DST:-$MNT/homelab/ha-backup}
KEEP=${KEEP:-8}

log() { logger -t ha-backup-copy "$1"; echo "$1"; }

if ! grep -qs " $MNT " /proc/mounts; then
    log "ERROR: $MNT is not mounted, nothing copied"
    exit 1
fi
mkdir -p "$DST" || exit 1

# Newest first. Files touched in the last 2 minutes may still be written: skip them.
ls -1t "$SRC" | grep '\.tar$' | head -n "$KEEP" | while IFS= read -r n; do
    [ -e "$DST/$n" ] && continue
    [ -n "$(find "$SRC/$n" -mmin -2)" ] && continue
    # When the limit is reached, ignore backups older than the oldest one kept
    oldest=$(ls -1t "$DST" | grep '\.tar$' | sed -n "${KEEP}p")
    [ -n "$oldest" ] && [ "$SRC/$n" -ot "$DST/$oldest" ] && continue
    if cp -p "$SRC/$n" "$DST/$n.part" && cmp -s "$SRC/$n" "$DST/$n.part"; then
        mv "$DST/$n.part" "$DST/$n" && log "copied: $n"
    else
        rm -f "$DST/$n.part"
        log "ERROR: copy failed: $n"
    fi
done

# Remove the oldest copies beyond the limit
ls -1t "$DST" | grep '\.tar$' | tail -n +$((KEEP + 1)) | while IFS= read -r n; do
    rm -f "$DST/$n" && log "removed old copy: $n"
done
