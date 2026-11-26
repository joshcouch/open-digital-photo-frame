# FrameOpen Media Optimizer

An automated media optimization pipeline for your digital picture frame.

## What It Does
1. **Pulls Raw Photos/Videos** from your Google Drive upload folder (`PhotoFrameRaw`) via `rclone`.
2. **Optimizes Photos & Videos**:
   - **Blurred Background Pillarbox**: Detects vertical (portrait) photos and videos, expands them to a seamless 16:10 aspect ratio (`1920×1200`), and places a softly blurred, dimmed crop of the media in the background to fill the screen with zero black bars.
   - **Downscales Oversized Images**: Scales down massive 24–48 MP shots to crisp `1920×1200` using Lanczos resampling.
   - **Converts Apple HEIC / HEIF**: Converts Apple HEIC photos into fast JPEGs so Android loads them instantly.
   - **Preserves EXIF & Timestamps**: Preserves orientation, camera metadata, and capture timestamps for chronological slideshow sorting.
   - **Re-encodes Vertical Videos**: Uses hardware-compatible `H.264/yuv420p` + `faststart` for smooth playback on the frame.
   - **Passes Horizontal Videos Through**: Horizontal landscape videos are preserved without unnecessary re-encoding.
3. **Pushes Clean Media** to the frame's Google Drive folder (`PhotoFrame`) via `rclone`.
4. **Zero Local Storage Footprint**: All temporary downloads and renders are purged from the laptop upon completion.

The digital frame then only ever downloads clean, screen-sized files (~200–350 KB instead of 5 MB), loading them instantly without progressive pixelation, lag, or memory pressure.

---

## Prerequisites
- [uv](https://github.com/astral-sh/uv) (fast Python package manager)
- [rclone](https://rclone.org/) configured with your Google Drive remote (`gdrive_frameo`)

---

## Usage

### Run standard sync and optimize
```bash
uv run python optimize.py
```

### Custom Google Drive Remotes
```bash
uv run python optimize.py --raw-remote "gdrive_frameo:MyRawFolder" --clean-remote "gdrive_frameo:MyCleanFolder"
```

### Advanced Options
| Flag | Description | Default |
|------|-------------|---------|
| `--max-width` | Maximum width in pixels | `1920` |
| `--max-height` | Maximum height in pixels | `1200` |
| `--quality` | JPEG compression quality (1-100) | `88` |
| `--no-blur` | Disable blurred background on vertical media | `false` |
| `--keep-temp` | Keep temporary files in `./temp_media` on laptop | `false` |
