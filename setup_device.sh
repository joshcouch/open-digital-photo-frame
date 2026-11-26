#!/usr/bin/env bash
# ==============================================================================
# FrameOpen Automated Device Setup
# ==============================================================================
# Installs and configures a fresh Allwinner-based digital frame (Android 12)
# into a standalone, autonomous photo frame running Aves Gallery.
# ==============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

echo "=================================================="
echo "    FrameOpen Fresh Device Installer"
echo "=================================================="

# 1. Verify ADB connection
echo -n "[1/8] Checking ADB connection... "
if ! command -v adb >/dev/null 2>&1; then
    echo "ERROR: 'adb' command not found. Please install android-tools / platform-tools."
    exit 1
fi

DEVICE_STATE=$(adb get-state 2>/dev/null || true)
if [ "$DEVICE_STATE" != "device" ]; then
    echo "ERROR: Device not connected or unauthorized."
    echo "       Please ensure USB debugging is enabled and the computer is authorized."
    exit 1
fi
echo "Connected!"

# 2. Gain root privileges
echo -n "[2/8] Requesting root access... "
adb root >/dev/null 2>&1 || true
sleep 1
echo "Root active."

# 3. Install Applications
echo "[3/8] Installing APKs..."
echo "  - Installing KISS Launcher (neutral home launcher)..."
adb install -r -d "$SCRIPT_DIR/apps/kiss-launcher.apk" >/dev/null
echo "  - Installing Aves Gallery (slideshow kiosk)..."
adb install -r -d "$SCRIPT_DIR/apps/aves-libre-armeabi-v7a.apk" >/dev/null

echo "  - Setting KISS as default home activity..."
adb shell cmd package set-home-activity fr.neamar.kiss/.MainActivity >/dev/null 2>&1 || true

echo "  - Disabling stock Frameo application..."
adb shell pm disable-user --user 0 net.frameo.app >/dev/null 2>&1 || true
adb shell pm disable-user --user 0 net.frameo.frame >/dev/null 2>&1 || true

# 4. Deploy System Binaries & Boot Hook
echo "[4/8] Installing boot persistence scripts..."
# Enable overlayfs and remount system partition as writable
adb remount >/dev/null 2>&1 || true
adb shell "mount -o rw,remount /system 2>/dev/null || mount -o rw,remount / 2>/dev/null" || true

adb push "$SCRIPT_DIR/device_scripts/launch_aves.sh" /system/bin/launch_aves.sh >/dev/null
adb shell chmod 755 /system/bin/launch_aves.sh

# Inject boot hook into Allwinner thermal daemon and ensure it runs as root
if adb shell "[ -f /system/bin/aw_thermal ]" 2>/dev/null; then
    if ! adb shell "grep -q 'launch_aves.sh' /system/bin/aw_thermal" 2>/dev/null; then
        echo "  - Hooking launch_aves.sh into /system/bin/aw_thermal..."
        adb push "$SCRIPT_DIR/device_scripts/aw_thermal" /system/bin/aw_thermal >/dev/null
        adb shell chmod 755 /system/bin/aw_thermal
    fi
fi
if adb shell "[ -f /system/etc/init/aw_thermal.rc ]" 2>/dev/null; then
    adb shell "sed -i 's/user shell/user root/' /system/etc/init/aw_thermal.rc" 2>/dev/null || true
fi

# Configure persistent DNS nameservers for rclone
adb shell "echo 'nameserver 8.8.8.8' > /system/etc/resolv.conf && echo 'nameserver 1.1.1.1' >> /system/etc/resolv.conf && chmod 644 /system/etc/resolv.conf" 2>/dev/null || true

adb shell "mount -o ro,remount /system 2>/dev/null || mount -o ro,remount / 2>/dev/null" || true

# 5. Deploy Rclone and Daily Sync Daemon
echo "[5/8] Setting up rclone synchronization..."
adb shell mkdir -p /data/local/tmp/.config/rclone
adb shell mkdir -p /sdcard/Pictures/Slideshow

adb push "$SCRIPT_DIR/bin/rclone" /data/local/tmp/rclone >/dev/null
adb shell chmod 755 /data/local/tmp/rclone

# Push rclone configuration (prefer newer host config if available)
if [ -f "$HOME/.config/rclone/rclone.conf" ] && { [ ! -f "$SCRIPT_DIR/config/rclone.conf" ] || [ "$HOME/.config/rclone/rclone.conf" -nt "$SCRIPT_DIR/config/rclone.conf" ]; }; then
    cp "$HOME/.config/rclone/rclone.conf" "$SCRIPT_DIR/config/rclone.conf"
fi

if [ -f "$SCRIPT_DIR/config/rclone.conf" ]; then
    echo "  - Deploying rclone.conf from config/rclone.conf..."
    adb push "$SCRIPT_DIR/config/rclone.conf" /data/local/tmp/.config/rclone/rclone.conf >/dev/null
else
    echo "  [WARNING] No rclone.conf found! You will need to push your Google Drive token to:"
    echo "            /data/local/tmp/.config/rclone/rclone.conf"
fi

adb push "$SCRIPT_DIR/device_scripts/sync_daily.sh" /data/local/tmp/sync_daily.sh >/dev/null
adb shell chmod 755 /data/local/tmp/sync_daily.sh

# 6. Configure Android OS Settings
echo "[6/8] Configuring Android system settings..."
# Keep display awake indefinitely
adb shell svc power stayon true
# Ensure Wi-Fi is enabled and never sleeps
adb shell settings put global wifi_on 1 2>/dev/null || true
adb shell settings put global wifi_sleep_policy 2 2>/dev/null || true
adb shell svc wifi enable 2>/dev/null || true
# Enable system dark mode (eliminates white borders)
adb shell cmd uimode night yes
# Mute system volume
adb shell media volume --set 0 >/dev/null 2>&1 || true

# Configure screensaver subsystem to target Aves
adb shell settings put secure screensaver_enabled 1
adb shell settings put secure screensaver_components deckers.thibault.aves.libre/deckers.thibault.aves.ScreenSaverService
adb shell settings put secure screensaver_activate_on_sleep 1
adb shell settings put secure screensaver_activate_on_dock 1

# Disable system Wi-Fi wakeup notifications and background popup attempts
adb shell settings put global wifi_wakeup_available 0 2>/dev/null || true
adb shell settings put global wifi_wakeup_enabled 0 2>/dev/null || true
adb shell settings put global wifi_networks_available_notification_on 0 2>/dev/null || true

# Configure KISS Launcher favorites bar (Aves Gallery + Settings)
if [ -f "$SCRIPT_DIR/config/kiss_preferences.xml" ]; then
    echo "  - Configuring KISS Launcher favorites bar..."
    KISS_UID=$(adb shell "dumpsys package fr.neamar.kiss | grep userId= | head -n1 | tr -cd '0-9'")
    if [ -n "$KISS_UID" ]; then
        adb shell mkdir -p /data/data/fr.neamar.kiss/shared_prefs
        adb push "$SCRIPT_DIR/config/kiss_preferences.xml" /data/data/fr.neamar.kiss/shared_prefs/fr.neamar.kiss_preferences.xml >/dev/null
        adb shell chown "$KISS_UID:$KISS_UID" /data/data/fr.neamar.kiss/shared_prefs/fr.neamar.kiss_preferences.xml
        adb shell chmod 660 /data/data/fr.neamar.kiss/shared_prefs/fr.neamar.kiss_preferences.xml
    fi
fi

# 7. Configure Aves Gallery Preferences
echo "[7/8] Configuring Aves Gallery slideshow preferences..."
# Launch briefly so shared_prefs dir is initialized
adb shell am start -n deckers.thibault.aves.libre/deckers.thibault.aves.MainActivity >/dev/null 2>&1 || true
sleep 2
adb shell am force-stop deckers.thibault.aves.libre

# Determine package UID
APP_UID=$(adb shell "dumpsys package deckers.thibault.aves.libre | grep userId= | head -n1 | tr -cd '0-9'")
if [ -z "$APP_UID" ]; then
    APP_UID="10064"
fi

adb shell mkdir -p /data/data/deckers.thibault.aves.libre/shared_prefs
adb push "$SCRIPT_DIR/config/aves_preferences.xml" /data/data/deckers.thibault.aves.libre/shared_prefs/FlutterSharedPreferences.xml >/dev/null
adb shell chown "$APP_UID:$APP_UID" /data/data/deckers.thibault.aves.libre/shared_prefs/FlutterSharedPreferences.xml
adb shell chmod 660 /data/data/deckers.thibault.aves.libre/shared_prefs/FlutterSharedPreferences.xml

# Clear internal SQLite metadata cache to ensure fresh start
adb shell "sqlite3 /data/data/deckers.thibault.aves.libre/databases/metadata.db 'DELETE FROM entry; DELETE FROM metadata; DELETE FROM covers; DELETE FROM dateTaken;' >/dev/null 2>&1" || true

# 8. Launch Kiosk
echo "[8/8] Starting FrameOpen kiosk..."
adb shell "nohup /system/bin/sh /system/bin/launch_aves.sh >/dev/null 2>&1 < /dev/null &"

echo ""
echo "=================================================="
echo "    [SUCCESS] FrameOpen Setup Completed!"
echo "=================================================="
echo "The digital frame will now automatically:"
echo "  1. Sync media from Google Drive as soon as Wi-Fi is connected."
echo "  2. Start the full-screen Aves slideshow."
echo "  3. Resume automatically after 10s of inactivity."
echo "  4. Sync every morning at 08:00."
echo "=================================================="
