# FrameOpen: Open Digital Photo Frame System

**FrameOpen** transforms standard Allwinner-based digital picture frames (such as Frameo devices running Android 12) into standalone, autonomous digital photo frames running **Aves Gallery Libre**.

Media is automatically synced directly from **Google Drive** over Wi-Fi, optimized on your laptop to eliminate hardware lag and progressive pixelation, and presented in a sleek, pure black kiosk slideshow.

---

## Features

- **Autonomous Operation**: Boots directly into a fullscreen slideshow. Recovers automatically after 10 seconds of inactivity if touched or woken up.
- **Auto-Sync on Boot & Daily Schedule**: Automatically pulls new media from Google Drive as soon as Wi-Fi connects on startup, and repeats daily at 08:00.
- **Wi-Fi Friendly**: If placed on a new Wi-Fi network, the frame automatically opens the Wi-Fi settings screen for password entry, then immediately starts syncing and playing once connected.
- **Blurred Backgrounds**: Vertical photos, vertical videos, and non-16:10 landscape photos receive soft blurred backgrounds to fill the 16:10 screen with zero black bars, zero cropping, and zero stretching.
- **Apple Media Support**: Converts Apple `.heic` / `.heif` images to fast JPEGs and optimizes videos to Android hardware-accelerated H.264 MP4s.
- **Zero Laptop Footprint**: The laptop optimization pipeline cleans up all temporary media upon completion.

---

## Directory Contents

```
frameopen_final/
├── README.md                      # This human setup guide
├── AGENT_INSTRUCTIONS.md          # Complete guide for AI coding assistants
├── setup_device.sh                # 1-click installer to configure a fresh device
├── wipe_and_resync.sh             # Utility script to wipe device media and re-download
├── apps/
│   ├── aves-libre-armeabi-v7a.apk # Aves Gallery APK (ARMv7 32-bit Android 12)
│   └── kiss-launcher.apk          # KISS minimal home launcher APK
├── bin/
│   └── rclone                     # rclone binary for ARMv7 Android
├── config/
│   ├── aves_preferences.xml       # Kiosk slideshow settings (10s interval, fade, black)
│   └── rclone.conf.template       # rclone Google Drive configuration template
├── device_scripts/
│   ├── launch_aves.sh             # Boot kiosk launcher, Wi-Fi fallback, and watchdog
│   ├── sync_daily.sh              # Background sync daemon (pulls media, refreshes Aves)
│   └── aw_thermal                 # Patched Allwinner thermal script (boot hook)
└── process_images/                # Laptop optimization pipeline
    ├── optimize.py                # Media optimization script
    ├── pyproject.toml             # uv package manager config
    └── README.md                  # Optimizer documentation
```

---

## Prerequisites

1. **Hardware**:
   - Digital photo frame running Android 12 (Allwinner CPU, e.g. `ceres-aw`).
   - USB cable to connect the frame to your computer.
2. **Software on your Computer**:
   - `adb` (Android Debug Bridge, e.g. `sudo apt install adb` or Android Platform Tools).
   - `rclone` ([https://rclone.org/](https://rclone.org/)).
   - `uv` ([https://github.com/astral-sh/uv](https://github.com/astral-sh/uv)) for Python environment management.

---

## Step 1: Set Up Google Drive

1. In your Google Drive, create two folders:
   - `PhotoFrameRaw` — where you, family, or friends upload raw photos and videos from phones/cameras.
   - `PhotoFrame` — where optimized, frame-ready media will live (this is what the digital frame reads).

2. On your computer, configure `rclone` to connect to your Google Drive:
   ```bash
   rclone config
   ```
   - Choose `n` (New remote).
   - Name: `gdrive_frameo`
   - Storage type: `drive`
   - Scope: `drive` (full access so your laptop can upload to `PhotoFrame`).
   - Follow the web browser authentication prompt to authorize Google Drive.

3. Save a copy of your configuration for the frame:
   ```bash
   cp ~/.config/rclone/rclone.conf frameopen_final/config/rclone.conf
   ```

---

## Step 2: Prepare the Digital Photo Frame

1. Power on the frame and connect it to your home Wi-Fi network.
2. Open Android **Settings**:
   - Go to **About Device** (or **About Frame**).
   - Tap **Build Number** 7 times rapidly until a toast appears: *"You are now a developer!"*
3. Go back to **System** -> **Developer Options**:
   - Turn on **USB Debugging**.
4. Plug the frame into your computer with a USB cable.
   - A popup will appear on the frame: *"Allow USB debugging from this computer?"*
   - Check **"Always allow from this computer"** and tap **OK**.

---

## Step 3: Run the 1-Click Installer

From your computer terminal, run:

```bash
cd frameopen_final
./setup_device.sh
```

### What this does automatically:
- Installs the neutral KISS launcher and Aves Gallery Libre.
- Disables the proprietary Frameo application.
- Sets up the persistent boot hook so the kiosk and sync scripts survive restarts.
- Deploys `rclone` and schedules the daily 08:00 background sync.
- Configures Aves Gallery with pure black theme, 10-second transition interval, and muted video playback.
- Starts the slideshow immediately.

---

## Step 4: Optimizing & Syncing Photos (Normal Usage)

Whenever you add new photos or videos to Google Drive (`PhotoFrameRaw`):

1. On your laptop, open a terminal and run:
   ```bash
   cd frameopen_final/process_images
   uv run python optimize.py
   ```
2. **What happens**:
   - The script compares `PhotoFrameRaw` against `PhotoFrame` and only downloads newly uploaded media (skipping files that have already been processed).
   - Vertical photos and videos are fitted to 16:10 with soft blurred backgrounds.
   - 16:9 widescreen landscape photos are extended vertically with blurred backgrounds.
   - High-resolution shots are downscaled to 1920×1200 max.
   - Apple HEIC/HEIF photos are converted to JPEGs.
   - Newly cleaned files are uploaded to `PhotoFrame`.
   - All temporary files are purged from your laptop (0 MB disk space used).
   *(Tip: Pass `--force` if you ever wish to re-process every photo from scratch).*
3. **On the Frame**:
   - The frame will automatically download the new media at 08:00 the next morning, or the next time it boots up.

---

## How to Wipe Media and Re-Download

If you ever want to completely wipe the images on the frame and re-download fresh copies from Google Drive:

Connect the frame via USB and run:

```bash
cd frameopen_final
./wipe_and_resync.sh
```

This clears `/sdcard/Pictures/Slideshow`, pulls all clean media from `PhotoFrame`, updates the Android MediaStore, and resumes the slideshow immediately.

---

## How to Update an Existing Frame

If you already have a device running FrameOpen and wish to apply the latest watchdog fixes and KISS launcher favorites:

Connect the frame via USB and run:

```bash
cd frameopen_final
./update_device.sh
```

This deploys the latest scripts and launcher preferences in ~5 seconds without modifying any photos or reinstalling applications.

---

## Useful Operations & Troubleshooting

### Viewing Sync Logs on the Device
```bash
adb shell cat /sdcard/Pictures/rclone_sync.log
```

### Manually Starting the Slideshow
```bash
adb shell service call dreams 1
```

### Switching to a New Wi-Fi Network
If you give the frame to a friend or family member:
- They can tap **Settings** directly on the KISS launcher home screen (or swipe down from the top edge for Quick Settings) to connect to their Wi-Fi network.
- Once connected, the frame automatically syncs new photos and starts the slideshow after 60s of inactivity. Tapping **Aves Libre** starts the gallery immediately.
