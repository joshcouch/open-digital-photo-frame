# FrameOpen: Agent Execution & Operations Manual

This document provides clear, deterministic instructions for an AI coding agent to set up, operate, debug, and maintain the **FrameOpen** digital photo frame system.

---

## 1. System Architecture & Context

- **Target Device**: Allwinner-based digital photo frame (`ceres-aw`, ARMv7 / 32-bit `armeabi-v7a`, Android 12).
- **Physical Resolution**: `1280 × 800` (native **16:10** aspect ratio, 160 dpi).
- **Kiosk Slideshow App**: **Aves Gallery Libre** (`deckers.thibault.aves.libre`), utilizing Android's Dreams / Screensaver service (`ScreenSaverService`).
- **Media Pipeline**: Offloaded to a host laptop using Python (`process_images/optimize.py`) and `uv`:
  - **Source**: Google Drive `PhotoFrameRaw` (raw uploads from family/users).
  - **Destination**: Google Drive `PhotoFrame` (clean, 16:10 optimized files).
  - **Device Sync**: Synced via `rclone` (ARMv7 binary at `/data/local/tmp/rclone`) on boot and daily at 08:00.

---

## 2. Critical Constraints & Strict Rules

1. **NEVER TAKE SCREENSHOTS TO VERIFY DISPLAY**:
   - Do **NOT** run `screencap`, take screenshots, or inspect visual framebuffers.
   - Always instruct the human user to view the physical device display directly.
2. **ZERO LAPTOP FOOTPRINT**:
   - The laptop optimization script must always clean up `./temp_media` in a `finally` block to leave 0 bytes on the laptop.
3. **USE `uv` FOR PYTHON**:
   - Manage virtualenvs and run the optimization script via `uv run python optimize.py`.
4. **DO NOT ENABLE `fill_screen` IN AVES**:
   - In Aves/Flutter, `fill_screen = true` performs non-uniform distortion (`BoxFit.fill`), stretching non-16:10 media.
   - Keep `flutter.screen_saver_fill_screen = false` and `flutter.slideshow_fill_screen = false`. The Python script pre-renders all media to native 16:10 canvases (`1920×1200`) with blurred backgrounds.

---

## 3. Fresh Device Setup Protocol

When instructed to configure a fresh device from scratch:

### Step 1: Verify Prerequisites
```bash
# Ensure ADB sees the device
adb get-state
# Gain root
adb root
```

### Step 2: Run Setup Script
```bash
cd frameopen_final
./setup_device.sh
```

### What `setup_device.sh` Executes Internally:
1. Installs `apps/kiss-launcher.apk` and sets it as default home (`cmd package set-home-activity fr.neamar.kiss/.MainActivity`).
2. Installs `apps/aves-libre-armeabi-v7a.apk` (`deckers.thibault.aves.libre`).
3. Disables stock Frameo app (`pm disable-user --user 0 net.frameo.app`).
4. Remounts `/system` as rw and deploys `/system/bin/launch_aves.sh`.
5. Patches `/system/bin/aw_thermal` so `/system/bin/sh /system/bin/launch_aves.sh &` runs automatically on boot.
6. Pushes `bin/rclone` to `/data/local/tmp/rclone` (`chmod 755`).
7. Pushes `config/rclone.conf` to `/data/local/tmp/.config/rclone/rclone.conf`.
8. Pushes `device_scripts/sync_daily.sh` to `/data/local/tmp/sync_daily.sh` (`chmod 755`).
9. Configures Android settings:
   - `svc power stayon true`
   - `cmd uimode night yes`
   - `media volume --set 0`
   - `settings put secure screensaver_enabled 1`
   - `settings put secure screensaver_components deckers.thibault.aves.libre/deckers.thibault.aves.ScreenSaverService`
   - `settings put secure screensaver_activate_on_sleep 1`
   - `settings put secure screensaver_activate_on_dock 1`
   - Disables Wi-Fi wakeup notifications (`wifi_wakeup_available 0`, `wifi_wakeup_enabled 0`, `wifi_networks_available_notification_on 0`).
10. Deploys `config/kiss_preferences.xml` (pins Aves Gallery and Settings to launcher favorites) and `config/aves_preferences.xml`.
11. Launches `/system/bin/sh /system/bin/launch_aves.sh &`.

*(Note: To quickly update existing frames without full reinstall, run `./update_device.sh`).*

---

## 4. Laptop Media Optimization Protocol

To process raw media from Google Drive (`PhotoFrameRaw`) into frame-ready media (`PhotoFrame`):

```bash
cd frameopen_final/process_images
uv run python optimize.py
```

### Key Processing Mechanics in `optimize.py`:
- **EXIF Transposition**: Calls `ImageOps.exif_transpose(img)` *before* modifying or deleting orientation tags to ensure portrait camera shots are properly upright.
- **Boundary Fitting**: Calculates `scale = min(1920 / width, 1200 / height)` so the sharp photo touches screen boundaries on at least one axis (avoiding blur on all four sides).
- **Blurred Backgrounds**:
  - Vertical/portrait photos (`height >= width`): Soft blurred crop fills left and right pillarboxes.
  - 16:9 widescreen landscape photos: Soft blurred crop fills top and bottom letterboxes (vertically extended).
  - 4:3 landscape photos: Soft blurred crop fills left and right borders.
  - 16:10 photos: Fits cleanly without blur.
- **Vertical Videos**: Uses static FFmpeg to render 16:10 blurred pillarboxes encoded with `H.264/yuv420p`, `-movflags +faststart`, and `-metadata:s:v:0 rotate=0`.
- **Apple HEIC**: Automatically converted to optimized JPEG.
- **Metadata & Timestamps**: Preserves EXIF datetime tags and file modification timestamps for chronological sorting.
- **Incremental Processing**: Compares `PhotoFrameRaw` against `PhotoFrame` via `rclone lsf` and only downloads/processes files that are newly uploaded and not yet in the final directory. Pass `--force` to re-process everything from scratch.

---

## 5. Media Refresh & Wipe Protocol

To wipe existing media on the frame and re-download fresh files:

```bash
cd frameopen_final
./wipe_and_resync.sh
```

### Manual Command Sequence:
```bash
# 1. Wipe local device storage
adb shell "rm -rf /sdcard/Pictures/Slideshow/*"

# 2. Sync clean files from Google Drive
adb shell "/data/local/tmp/rclone --config /data/local/tmp/.config/rclone/rclone.conf --no-check-certificate sync gdrive_frameo:PhotoFrame /sdcard/Pictures/Slideshow --progress"

# 3. Trigger Android MediaScanner
adb shell 'for f in /sdcard/Pictures/Slideshow/*; do [ -f "$f" ] && am broadcast -a android.intent.action.MEDIA_SCANNER_SCAN_FILE -d "file://$f" >/dev/null 2>&1; done'

# 4. Invalidate Aves internal SQLite cache
adb shell 'sqlite3 /data/data/deckers.thibault.aves.libre/databases/metadata.db "DELETE FROM entry; DELETE FROM metadata; DELETE FROM covers; DELETE FROM dateTaken;" >/dev/null 2>&1 || true'

# 5. Restart Aves and Dream Screensaver
adb shell "am force-stop deckers.thibault.aves.libre && sleep 1 && am start -n deckers.thibault.aves.libre/deckers.thibault.aves.MainActivity >/dev/null 2>&1 && sleep 2 && service call dreams 1 >/dev/null 2>&1"
```

---

## 6. Troubleshooting & Diagnostics

| Symptom | Cause | Solution |
|---|---|---|
| **Images display squashed/stretched** | Stale dimensions in Aves SQLite database (`metadata.db`). | Run `adb shell "sqlite3 /data/data/deckers.thibault.aves.libre/databases/metadata.db 'DELETE FROM entry; DELETE FROM metadata;'"` and restart Aves. |
| **Images rotated sideways** | EXIF orientation tag stripped prior to transpose. | Ensure `ImageOps.exif_transpose(img)` is called *before* removing tag 0x0112 in `optimize.py`. |
| **Blur on all 4 sides of an image** | `thumbnail()` used without upscale on smaller images (< 1920x1200). | Ensure `scale = min(1920/w, 1200/h)` is used with `resize()` so it touches at least one axis. |
| **No devices found via ADB** | USB cable disconnected, or ChromeOS USB pass-through reset. | Ask user to check cable or re-authorize USB debugging. |
| **Screensaver stops playing** | Screen touched, user opened Settings, or process crashed. | Inactivity watchdog in `launch_aves.sh` auto-relaunches Aves and starts slideshow after idle timeout (15s, or 60s in Settings). User can also tap "Aves Libre" on the KISS launcher screen. |
| **Wi-Fi needs configuration** | New Wi-Fi network or credentials. | Tap "Settings" directly on the KISS launcher home screen, or swipe down notification shade to configure Wi-Fi. `launch_aves.sh` never hijacks the screen automatically. |
