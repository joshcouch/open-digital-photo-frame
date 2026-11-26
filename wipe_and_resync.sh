#!/usr/bin/env bash
# ==============================================================================
# FrameOpen Wipe & Resync Utility
# ==============================================================================
# Wipes all media from the connected frame and re-downloads the latest
# clean media directly from Google Drive, re-indexing Aves.
# ==============================================================================

set -euo pipefail

echo "=================================================="
echo "    FrameOpen Wipe & Resync Utility"
echo "=================================================="

# Check ADB
if ! adb get-state >/dev/null 2>&1; then
    echo "ERROR: Device not connected via ADB."
    exit 1
fi

adb root >/dev/null 2>&1 || true

echo "[1/4] Wiping existing media from frame (/sdcard/Pictures/Slideshow)..."
adb shell "rm -rf /sdcard/Pictures/Slideshow/*"

if adb shell "wm size 2>/dev/null" | grep -q "1920x1080"; then
    REMOTE="gdrive_frameo:PhotoFrameWide"
else
    REMOTE="gdrive_frameo:PhotoFrame"
fi
echo "[2/4] Downloading latest media from Google Drive ($REMOTE)..."
adb shell "/data/local/tmp/rclone --config /data/local/tmp/.config/rclone/rclone.conf --no-check-certificate sync $REMOTE /sdcard/Pictures/Slideshow --progress"

echo "[3/4] Triggering Android MediaScanner for all files..."
adb shell 'for f in /sdcard/Pictures/Slideshow/*; do [ -f "$f" ] && am broadcast -a android.intent.action.MEDIA_SCANNER_SCAN_FILE -d "file://$f" >/dev/null 2>&1; done'

echo "[4/4] Invalidating Aves cache and restarting slideshow..."
adb shell 'sqlite3 /data/data/deckers.thibault.aves.libre/databases/metadata.db "DELETE FROM entry; DELETE FROM metadata; DELETE FROM covers; DELETE FROM dateTaken;" >/dev/null 2>&1 || true'
adb shell 'am force-stop deckers.thibault.aves.libre && sleep 1 && am start -n deckers.thibault.aves.libre/deckers.thibault.aves.MainActivity >/dev/null 2>&1 && sleep 4 && service call dreams 1 >/dev/null 2>&1'

echo ""
echo "[SUCCESS] Frame media wiped and re-synced! Slideshow is active."
