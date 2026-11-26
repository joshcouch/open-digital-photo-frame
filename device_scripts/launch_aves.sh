#!/system/bin/sh
# ==============================================================================
# FrameOpen Kiosk Boot & Watchdog
# ==============================================================================
# Triggered at system boot by aw_thermal.
# Unlocks user storage, sets default home launcher, starts Aves slideshow
# immediately, runs background photo sync, and keeps the kiosk alive.
# ==============================================================================

# Ensure single instance of launch_aves.sh without stale PID file bugs
CURRENT_PID=$$
OTHER_PID=$(ps -ef | grep 'launch_aves.sh' | grep -v 'grep' | awk '{print $2}' | grep -v "^${CURRENT_PID}$" | head -n 1)
if [ -n "$OTHER_PID" ]; then
    exit 0
fi

while [ "$(getprop sys.boot_completed)" != "1" ]; do
    sleep 1
done

# Unlock user 0 CE storage
am start-user 0

# Stop boot animation
setprop ctl.stop bootanim

# Keep display awake indefinitely
svc power stayon true

# Ensure Wi-Fi is always enabled on boot and never sleeps
settings put global wifi_on 1 2>/dev/null || true
settings put global wifi_sleep_policy 2 2>/dev/null || true
svc wifi enable 2>/dev/null || true

# Ensure KISS launcher is always the default home activity (no prompts)
cmd package set-home-activity fr.neamar.kiss/.MainActivity >/dev/null 2>&1 || true

# Configure screensaver settings
settings put secure screensaver_enabled 1
settings put secure screensaver_components deckers.thibault.aves.libre/deckers.thibault.aves.ScreenSaverService
settings put secure screensaver_activate_on_sleep 1
settings put secure screensaver_activate_on_dock 1

# Disable system Wi-Fi wakeup notifications and background popup attempts
settings put global wifi_wakeup_available 0 2>/dev/null || true
settings put global wifi_wakeup_enabled 0 2>/dev/null || true
settings put global wifi_networks_available_notification_on 0 2>/dev/null || true

# Ensure metadata db and databases directory have full permissions
chmod 777 /data/data/deckers.thibault.aves.libre 2>/dev/null || true
chmod -R 777 /data/data/deckers.thibault.aves.libre/databases 2>/dev/null || true

# Wait up to 20 seconds for known Wi-Fi to connect automatically
CONNECTED=0
for i in $(seq 1 20); do
    if ping -c 1 -W 2 8.8.8.8 >/dev/null 2>&1; then
        CONNECTED=1
        break
    fi
    sleep 1
done

# If no Wi-Fi connection after 20s, open Wi-Fi Settings so user can connect
if [ "$CONNECTED" -eq 0 ]; then
    am start -a android.settings.WIFI_SETTINGS >/dev/null 2>&1
    for i in $(seq 1 60); do
        if ping -c 1 -W 2 8.8.8.8 >/dev/null 2>&1; then
            CONNECTED=1
            break
        fi
        sleep 2
    done
    # Force-stop Settings so it is removed from the background task stack
    # and can never resurface behind Aves later
    am force-stop com.android.settings >/dev/null 2>&1
fi

# Sync photos on startup if network is available
if [ "$CONNECTED" -eq 1 ]; then
    /system/bin/sh /data/local/tmp/sync_daily.sh --once
fi

# Launch Aves Gallery kiosk and activate screensaver slideshow
am start -n deckers.thibault.aves.libre/deckers.thibault.aves.MainActivity
sleep 3
service call dreams 1

# Continue with recurring daily sync daemon (08:00 daily)
/system/bin/sh /data/local/tmp/sync_daily.sh &

# Continuous idle watchdog:
# Automatically restarts the screensaver after inactivity whenever the frame is awake,
# actively ensures Aves is running, and recovers from crashes.
while true; do
    sleep 3
    DREAM=$(dumpsys dreams | grep 'mCurrentDreamName=' | cut -d= -f2)
    if [ "$DREAM" = "null" ]; then
        WAKEFULNESS=$(dumpsys power | grep 'mWakefulness=' | cut -d= -f2)
        if [ "$WAKEFULNESS" = "Dreaming" ]; then
            # Android is in a zombie dream state where dream service crashed
            service call dreams 2 >/dev/null 2>&1
        fi

        # Verify Aves process is running. If it crashed or was killed, relaunch it!
        if ! pidof deckers.thibault.aves.libre >/dev/null 2>&1; then
            am start -n deckers.thibault.aves.libre/deckers.thibault.aves.MainActivity >/dev/null 2>&1
            sleep 2
        fi

        read UPTIME_RAW REST < /proc/uptime
        UPTIME_S=${UPTIME_RAW%.*}
        LAST_ACT=$(dumpsys power | grep 'mLastUserActivityTime(excludingAttention)=' | tr -cd '0-9')
        if [ -n "$LAST_ACT" ]; then
            LAST_ACT_S=$(( LAST_ACT / 1000 ))
            IDLE_S=$(( UPTIME_S - LAST_ACT_S ))

            # Check current focus (allow 60s for Settings, 15s otherwise)
            FOCUS=$(dumpsys window | grep 'mCurrentFocus')
            case "$FOCUS" in
                *com.android.settings*) THRESHOLD=60 ;;
                *) THRESHOLD=15 ;;
            esac

            if [ "$IDLE_S" -ge "$THRESHOLD" ]; then
                # If leaving Settings or Launcher, bring Aves to front before starting dream
                case "$FOCUS" in
                    *com.android.settings*|*fr.neamar.kiss*)
                        am start -n deckers.thibault.aves.libre/deckers.thibault.aves.MainActivity >/dev/null 2>&1
                        sleep 1
                        ;;
                esac
                service call dreams 1 >/dev/null 2>&1
            fi
        fi
    fi
done
