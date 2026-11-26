#!/system/bin/sh
# ==============================================================================
# FrameOpen Photo Synchronization Daemon
# ==============================================================================
# Syncs photos from Google Drive (remote:PhotoFrame) to local Slideshow dir.
# Supports standalone single-run mode via '--once' or recurring daily daemon.
# ==============================================================================

RCLONE="/data/local/tmp/rclone"
CONF="/data/local/tmp/.config/rclone/rclone.conf"
if wm size 2>/dev/null | grep -q "1920x1080"; then
    REMOTE="gdrive_frameo:PhotoFrameWide"
else
    REMOTE="gdrive_frameo:PhotoFrame"
fi
DEST="/sdcard/Pictures/Slideshow"
LOG="/sdcard/Pictures/rclone_sync.log"

wait_for_network() {
    MAX_WAIT=${1:-60}
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] Checking network connectivity (timeout ${MAX_WAIT}s)..." >> "$LOG"
    WAITED=0
    while ! ping -c 1 -W 2 8.8.8.8 >/dev/null 2>&1; do
        sleep 3
        WAITED=$(( WAITED + 3 ))
        if [ "$WAITED" -ge "$MAX_WAIT" ]; then
            echo "[$(date '+%Y-%m-%d %H:%M:%S')] Network check timed out after ${WAITED}s." >> "$LOG"
            return 1
        fi
    done
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] Network connected." >> "$LOG"
    return 0
}

run_sync() {
    if ! wait_for_network 60; then
        echo "[$(date '+%Y-%m-%d %H:%M:%S')] Skipping sync: network unreachable." >> "$LOG"
        return 1
    fi

    echo "[$(date '+%Y-%m-%d %H:%M:%S')] Starting rclone sync from $REMOTE..." >> "$LOG"
    mkdir -p "$DEST"
    $RCLONE --config "$CONF" --no-check-certificate sync "$REMOTE" "$DEST" --log-file="$LOG" --log-level INFO
    SYNC_EXIT=$?
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] Sync finished (Exit code: $SYNC_EXIT)." >> "$LOG"

    # Trigger Android MediaScanner so newly synced files are indexed
    for f in "$DEST"/*; do
        if [ -f "$f" ]; then
            am broadcast -a android.intent.action.MEDIA_SCANNER_SCAN_FILE -d "file://$f" >/dev/null 2>&1
        fi
    done

    # Invalidate Aves metadata cache if database exists
    if [ -f "/data/data/deckers.thibault.aves.libre/databases/metadata.db" ]; then
        sqlite3 /data/data/deckers.thibault.aves.libre/databases/metadata.db "DELETE FROM entry; DELETE FROM metadata;" >/dev/null 2>&1 || true
    fi

    # If Aves is currently running (e.g. daily 08:00 sync), refresh the slideshow so new photos appear immediately
    if pidof deckers.thibault.aves.libre >/dev/null 2>&1; then
        echo "[$(date '+%Y-%m-%d %H:%M:%S')] Reloading active Aves slideshow..." >> "$LOG"
        service call dreams 2 >/dev/null 2>&1
        sleep 1
        am force-stop deckers.thibault.aves.libre >/dev/null 2>&1
        sleep 1
        am start -n deckers.thibault.aves.libre/deckers.thibault.aves.MainActivity >/dev/null 2>&1
        sleep 4
        service call dreams 1 >/dev/null 2>&1
    fi

    return $SYNC_EXIT
}

# Standalone single-run mode (used during boot by launch_aves.sh)
if [ "$1" = "--once" ]; then
    run_sync
    exit $?
fi

# Daemon mode: daily schedule at 08:00
while true; do
    CURRENT_SEC=$(date +%s)
    TARGET_SEC=$(date -d "08:00:00" +%s 2>/dev/null)

    if [ -z "$TARGET_SEC" ]; then
        H=$(date +%H)
        M=$(date +%M)
        S=$(date +%S)
        ELAPSED=$(( (10#$H * 3600) + (10#$M * 60) + 10#$S ))
        TARGET_OFFSET=28800

        if [ "$ELAPSED" -lt "$TARGET_OFFSET" ]; then
            SLEEP_SEC=$(( TARGET_OFFSET - ELAPSED ))
        else
            SLEEP_SEC=$(( 86400 - ELAPSED + TARGET_OFFSET ))
        fi
    else
        if [ "$CURRENT_SEC" -ge "$TARGET_SEC" ]; then
            SLEEP_SEC=$(( TARGET_SEC + 86400 - CURRENT_SEC ))
        else
            SLEEP_SEC=$(( TARGET_SEC - CURRENT_SEC ))
        fi
    fi

    echo "[$(date '+%Y-%m-%d %H:%M:%S')] Sleeping for $SLEEP_SEC seconds until 08:00..." >> "$LOG"
    sleep "$SLEEP_SEC"
    run_sync
done
