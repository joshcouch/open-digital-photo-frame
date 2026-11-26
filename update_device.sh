#!/usr/bin/env bash
# ==============================================================================
# FrameOpen Device Updater
# ==============================================================================
# Quickly applies the latest kiosk stability fixes to an existing device:
#   1. Deploys updated boot/watchdog script (launch_aves.sh)
#   2. Pins Aves Gallery & Settings to KISS Launcher favorites bar
#   3. Disables Android system Wi-Fi wakeup popup notifications
#   4. Restarts the watchdog and resumes the slideshow immediately
# ==============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

echo "=================================================="
echo "    FrameOpen Fast Device Updater"
echo "=================================================="

# 1. Check ADB
echo -n "[1/4] Checking ADB connection... "
if ! command -v adb >/dev/null 2>&1; then
    echo "ERROR: 'adb' command not found."
    exit 1
fi

DEVICE_STATE=$(adb get-state 2>/dev/null || true)
if [ "$DEVICE_STATE" != "device" ]; then
    echo "ERROR: Device not connected or unauthorized."
    exit 1
fi
echo "Connected!"

# 2. Gain root
adb root >/dev/null 2>&1 || true
sleep 1

# 3. Deploy updated launch_aves.sh, DNS, and root thermal hook
echo "[2/4] Deploying updated launch_aves.sh and system settings..."
adb remount >/dev/null 2>&1 || true
adb shell "mount -o rw,remount /system 2>/dev/null || mount -o rw,remount / 2>/dev/null" || true
adb push "$SCRIPT_DIR/device_scripts/launch_aves.sh" /system/bin/launch_aves.sh >/dev/null
adb shell chmod 755 /system/bin/launch_aves.sh
if adb shell "[ -f /system/etc/init/aw_thermal.rc ]" 2>/dev/null; then
    adb shell "sed -i 's/user shell/user root/' /system/etc/init/aw_thermal.rc" 2>/dev/null || true
fi
adb shell "echo 'nameserver 8.8.8.8' > /system/etc/resolv.conf && echo 'nameserver 1.1.1.1' >> /system/etc/resolv.conf && chmod 644 /system/etc/resolv.conf" 2>/dev/null || true
adb shell "mount -o ro,remount /system 2>/dev/null || mount -o ro,remount / 2>/dev/null" || true

# Sync fresher rclone.conf if available
if [ -f "$HOME/.config/rclone/rclone.conf" ] && { [ ! -f "$SCRIPT_DIR/config/rclone.conf" ] || [ "$HOME/.config/rclone/rclone.conf" -nt "$SCRIPT_DIR/config/rclone.conf" ]; }; then
    cp "$HOME/.config/rclone/rclone.conf" "$SCRIPT_DIR/config/rclone.conf"
fi
if [ -f "$SCRIPT_DIR/config/rclone.conf" ]; then
    adb shell mkdir -p /data/local/tmp/.config/rclone
    adb push "$SCRIPT_DIR/config/rclone.conf" /data/local/tmp/.config/rclone/rclone.conf >/dev/null
fi

# 4. Deploy KISS Launcher & Aves Preferences
echo "[3/4] Updating KISS launcher and Aves Gallery (20s interval) preferences..."
if [ -f "$SCRIPT_DIR/config/kiss_preferences.xml" ]; then
    KISS_UID=$(adb shell "dumpsys package fr.neamar.kiss | grep userId= | head -n1 | tr -cd '0-9'")
    if [ -n "$KISS_UID" ]; then
        adb shell mkdir -p /data/data/fr.neamar.kiss/shared_prefs
        adb push "$SCRIPT_DIR/config/kiss_preferences.xml" /data/data/fr.neamar.kiss/shared_prefs/fr.neamar.kiss_preferences.xml >/dev/null
        adb shell chown "$KISS_UID:$KISS_UID" /data/data/fr.neamar.kiss/shared_prefs/fr.neamar.kiss_preferences.xml
        adb shell chmod 660 /data/data/fr.neamar.kiss/shared_prefs/fr.neamar.kiss_preferences.xml
        adb shell "cmd package set-home-activity fr.neamar.kiss/.MainActivity >/dev/null 2>&1 || true"
    fi
fi

if [ -f "$SCRIPT_DIR/config/aves_preferences.xml" ]; then
    APP_UID=$(adb shell "dumpsys package deckers.thibault.aves.libre | grep userId= | head -n1 | tr -cd '0-9'")
    if [ -n "$APP_UID" ]; then
        adb shell am force-stop deckers.thibault.aves.libre >/dev/null 2>&1 || true
        adb shell mkdir -p /data/data/deckers.thibault.aves.libre/shared_prefs
        adb push "$SCRIPT_DIR/config/aves_preferences.xml" /data/data/deckers.thibault.aves.libre/shared_prefs/FlutterSharedPreferences.xml >/dev/null
        adb shell chown "$APP_UID:$APP_UID" /data/data/deckers.thibault.aves.libre/shared_prefs/FlutterSharedPreferences.xml
        adb shell chmod 660 /data/data/deckers.thibault.aves.libre/shared_prefs/FlutterSharedPreferences.xml
    fi
fi

# 5. Enable persistent Wi-Fi, disable wakeup popups, and restart kiosk
echo "[4/4] Configuring Wi-Fi persistence & restarting kiosk..."
adb shell settings put global wifi_on 1 2>/dev/null || true
adb shell settings put global wifi_sleep_policy 2 2>/dev/null || true
adb shell svc wifi enable 2>/dev/null || true
adb shell settings put global wifi_wakeup_available 0 2>/dev/null || true
adb shell settings put global wifi_wakeup_enabled 0 2>/dev/null || true
adb shell settings put global wifi_networks_available_notification_on 0 2>/dev/null || true

# Restart watchdog
adb shell "pkill -f launch_aves.sh 2>/dev/null || true"
adb shell "rm -f /data/local/tmp/launch_aves.pid"
adb shell "nohup /system/bin/sh /system/bin/launch_aves.sh >/dev/null 2>&1 < /dev/null &"

echo ""
echo "=================================================="
echo "    [SUCCESS] Device updated successfully!"
echo "=================================================="
echo "  - Wi-Fi Settings popup bug eliminated."
echo "  - Aves Gallery is pinned to KISS launcher favorites."
echo "  - Slideshow watchdog is active and watching."
echo "=================================================="
