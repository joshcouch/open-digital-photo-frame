#!/usr/bin/env python3
"""
FrameOpen Media Optimizer
=========================
Syncs raw photos and videos from Google Drive (PhotoFrameRaw),
optimizes media for digital frame display:
  - Downscales oversized images to max 1920x1200
  - Converts Apple HEIC / HEIF to fast JPEG
  - Preserves EXIF orientation (vertical shots stay upright)
  - Adds a gorgeous blurred background to non-16:10 photos & videos to fill the screen
  - Passes horizontal videos through without re-encoding
  - Incrementally processes ONLY newly uploaded media (in raw, but not yet in clean)
  - Syncs the clean files to Google Drive (PhotoFrame)
  - Automatically cleans up all temporary local files from the laptop
"""

import argparse
import os
import re
import shutil
import subprocess
import sys
import time
from pathlib import Path

# Register HEIF opener for Pillow (Apple .heic / .heif support)
try:
    import pillow_heif
    pillow_heif.register_heif_opener()
except ImportError:
    print("[ERROR] pillow-heif is not installed. Run: uv pip install pillow-heif")
    sys.exit(1)

try:
    from imageio_ffmpeg import get_ffmpeg_exe
    FFMPEG_BIN = get_ffmpeg_exe()
except ImportError:
    FFMPEG_BIN = "ffmpeg"

from PIL import Image, ImageOps, ImageFilter, ImageEnhance

# Default remote configurations
DEFAULT_RAW_REMOTE = "gdrive_frameo:PhotoFrameRaw"
DEFAULT_CLEAN_REMOTE = "gdrive_frameo:PhotoFrame"
DEFAULT_WIDE_REMOTE = "gdrive_frameo:PhotoFrameWide"

# Target display bounds:
# - Standard 10.1" Frameo (SDPFHD10B25): 1280x800 (16:10) -> 1920x1200
# - Widescreen 15.6" Frameo (SDPF15B25): 1920x1080 (16:9) -> 1920x1080
DEFAULT_MAX_WIDTH = 1920
DEFAULT_MAX_HEIGHT = 1200
DEFAULT_WIDE_WIDTH = 1920
DEFAULT_WIDE_HEIGHT = 1080
DEFAULT_JPEG_QUALITY = 88
DEFAULT_MAX_CROP = 0.30  # Crop up to 30% toward target aspect ratio before adding blurred edges

# Extensions
IMAGE_EXTENSIONS = {".jpg", ".jpeg", ".png", ".heic", ".heif", ".webp", ".bmp", ".tiff"}
VIDEO_EXTENSIONS = {".mp4", ".mov", ".m4v", ".webm", ".mkv", ".avi"}


def run_command(cmd: list[str], desc: str) -> bool:
    """Run an external command (e.g. rclone) with clean status output."""
    print(f"\n[RUNNING] {desc}...")
    try:
        result = subprocess.run(cmd, check=True)
        return result.returncode == 0
    except subprocess.CalledProcessError as e:
        print(f"[ERROR] Failed {desc} (exit code: {e.returncode})")
        return False
    except FileNotFoundError:
        print(f"[ERROR] Executable '{cmd[0]}' not found in PATH.")
        return False


def list_remote_files(remote: str) -> list[str]:
    """Lists files in an rclone remote or local directory using rclone lsf."""
    p = Path(remote)
    if p.exists() and p.is_dir():
        return [f.name for f in p.iterdir() if f.is_file() and not f.name.startswith(".")]
    try:
        proc = subprocess.run(
            ["rclone", "lsf", remote, "--files-only"],
            capture_output=True,
            text=True,
            check=True
        )
        return [line.strip() for line in proc.stdout.splitlines() if line.strip() and not line.strip().startswith(".")]
    except subprocess.CalledProcessError as e:
        stderr = (e.stderr or "").strip()
        print(f"\n[ERROR] Could not list contents of '{remote}' (exit code {e.returncode}).")
        if stderr:
            print(f"  rclone output: {stderr}")
        if "directory not found" in stderr.lower():
            folder_name = remote.split(":", 1)[1] if ":" in remote else remote
            print(f"\n[WARNING] Remote folder '{folder_name}' not found on Google Drive!")
            print(f"  Please create the folder '{folder_name}' in Google Drive (and share it with Editor access")
            print("  if using a shared_with_me account), then re-run optimize.py.")
        elif "invalid_grant" in stderr or "couldn't fetch token" in stderr or "token" in stderr.lower():
            remote_name = remote.split(":")[0] + ":" if ":" in remote else "gdrive_frameo:"
            print("\n[WARNING] Google Drive OAuth Token Expired (7-Day Testing Limit)!")
            print("  Google Cloud OAuth apps in 'Testing' mode automatically expire refresh tokens every 7 days.")
            print(f"  1. Re-authenticate now by running:\n       rclone config reconnect {remote_name}")
            print("  2. To prevent this 7-day expiration permanently, open Google Cloud Console ->")
            print("     APIs & Services -> OAuth consent screen, and click 'PUBLISH APP' ('In production').")
            print("  3. If updating a connected photo frame, push the refreshed config via:")
            print("       adb push ~/.config/rclone/rclone.conf /data/local/tmp/.config/rclone/rclone.conf")
        sys.exit(1)
    except Exception as e:
        print(f"[ERROR] Could not list contents of '{remote}': {e}")
        sys.exit(1)


def get_target_filename(source_filename: str) -> str:
    """
    Map source filename to optimized filename.
    Converts .heic / .heif to .jpg so Android loads it natively.
    Converts .mov / other video containers to .mp4 if processed.
    """
    path = Path(source_filename)
    suffix = path.suffix.lower()

    if suffix in {".heic", ".heif"}:
        return path.with_suffix(".jpg").name
    elif suffix in {".mov", ".m4v", ".webm", ".mkv", ".avi"}:
        return path.with_suffix(".mp4").name
    return path.name


def optimize_image(
    src_path: Path,
    dst_path: Path,
    max_w: int,
    max_h: int,
    quality: int,
    blur_background: bool = True,
    max_crop: float = DEFAULT_MAX_CROP,
) -> tuple[int, int, float]:
    """
    Optimizes a single image:
    1. Transposes EXIF orientation.
    2. Center-crops the image by up to `max_crop` (default 30%) toward the target
       aspect ratio (max_w / max_h) so images closer to the display ratio fill more
       (or all) of the screen before adding blurred edges.
    3. If the cropped image aspect ratio still differs from target (e.g. vertical
       portrait photos), adds a blurred background to fill the canvas with zero
       black bars and zero distortion.
    4. If the crop brought the image to the target aspect ratio, scales to fit
       (max_w, max_h) edge-to-edge with no blurred borders.
    5. Preserves EXIF metadata and file timestamps for chronological sorting.
    6. Saves as optimized JPEG.
    """
    t0 = time.time()
    orig_bytes = src_path.stat().st_size
    target_aspect = max_w / max_h

    with Image.open(src_path) as img:
        # 1. Correct orientation based on EXIF tag FIRST
        img = ImageOps.exif_transpose(img)

        # 2. Extract EXIF for preservation, removing orientation tag
        # so output JPEG does not double-rotate in viewers
        exif = img.getexif()
        if 0x0112 in exif:
            del exif[0x0112]

        # 3. Ensure RGB mode upfront
        if img.mode != "RGB":
            img = img.convert("RGB")

        # 4. Crop by up to max_crop (30%) toward target aspect ratio before adding fuzzy edges
        aspect = img.width / img.height
        if max_crop > 0 and abs(aspect - target_aspect) > 0.01:
            if aspect < target_aspect:
                # Taller/narrower than target (e.g. 4:3, 3:2, or portrait): crop top & bottom
                desired_h = img.width / target_aspect
                min_allowed_h = img.height * (1.0 - max_crop)
                cropped_h = max(1, round(max(desired_h, min_allowed_h)))
                if cropped_h < img.height:
                    top = (img.height - cropped_h) // 2
                    img = img.crop((0, top, img.width, top + cropped_h))
            else:
                # Wider than target (e.g. 16:9 on 16:10 or panorama): crop left & right
                desired_w = img.height * target_aspect
                min_allowed_w = img.width * (1.0 - max_crop)
                cropped_w = max(1, round(max(desired_w, min_allowed_w)))
                if cropped_w < img.width:
                    left = (img.width - cropped_w) // 2
                    img = img.crop((left, 0, left + cropped_w, img.height))

        # 5. Check if aspect ratio still differs from target canvas after cropping
        aspect = img.width / img.height
        needs_blur = blur_background and (abs(aspect - target_aspect) > 0.02)

        if needs_blur:
            # 1. Create blurred background covering the canvas
            bg = ImageOps.fit(img, (max_w, max_h), method=Image.Resampling.LANCZOS)
            bg = bg.filter(ImageFilter.GaussianBlur(radius=35))
            bg = ImageEnhance.Brightness(bg).enhance(0.75)  # Dim background slightly for contrast

            # 2. Scale cropped sharp image so it touches the canvas boundaries on at least one axis
            scale = min(max_w / img.width, max_h / img.height)
            new_w = round(img.width * scale)
            new_h = round(img.height * scale)
            fg = img.resize((new_w, new_h), Image.Resampling.LANCZOS)

            # 3. Paste centered (touches either left/right or top/bottom, never blurred on both axes)
            x = (max_w - new_w) // 2
            y = (max_h - new_h) // 2
            bg.paste(fg, (x, y))
            final_img = bg
        else:
            # Standard downscale for images that now match canvas aspect ratio
            if img.width > max_w or img.height > max_h:
                img.thumbnail((max_w, max_h), Image.Resampling.LANCZOS)
            final_img = img

        dst_path.parent.mkdir(parents=True, exist_ok=True)
        final_img.save(dst_path, "JPEG", quality=quality, optimize=True, exif=exif)

    # Preserve file timestamps for Aves sorting
    src_stat = src_path.stat()
    os.utime(dst_path, (src_stat.st_atime, src_stat.st_mtime))

    opt_bytes = dst_path.stat().st_size
    elapsed = time.time() - t0
    return orig_bytes, opt_bytes, elapsed


def get_video_dimensions(path: Path) -> tuple[int | None, int | None]:
    """Inspects video stream dimensions taking EXIF/metadata rotation into account."""
    try:
        proc = subprocess.run([FFMPEG_BIN, "-i", str(path)], stderr=subprocess.PIPE, stdout=subprocess.DEVNULL, text=True)
        match = re.search(r"Stream #.*Video:.*, (\d+)x(\d+)", proc.stderr)
        if match:
            w, h = int(match.group(1)), int(match.group(2))
            rot_match = re.search(r"(?:rotate\s*:\s*|rotation of\s*)(-?\d+)", proc.stderr)
            rot = int(rot_match.group(1)) if rot_match else 0
            if abs(rot) in (90, 270):
                w, h = h, w
            return w, h
    except Exception:
        pass
    return None, None


def optimize_vertical_video(src_path: Path, dst_path: Path, max_w: int, max_h: int) -> bool:
    """Creates a blurred background pillarbox for vertical videos."""
    filter_complex = (
        f"[0:v]split=2[fg][bg];"
        f"[bg]scale={max_w}:{max_h}:force_original_aspect_ratio=increase,crop={max_w}:{max_h},boxblur=25:5,eq=brightness=-0.15[bg_blur];"
        f"[fg]scale={max_w}:{max_h}:force_original_aspect_ratio=decrease[fg_scaled];"
        f"[bg_blur][fg_scaled]overlay=(W-w)/2:(H-h)/2[v]"
    )
    cmd = [
        FFMPEG_BIN, "-y", "-i", str(src_path),
        "-filter_complex", filter_complex,
        "-map", "[v]",
        "-map", "0:a?",
        "-c:v", "libx264", "-preset", "fast", "-crf", "22",
        "-pix_fmt", "yuv420p",
        "-c:a", "copy",
        "-movflags", "+faststart",
        "-metadata:s:v:0", "rotate=0",
        str(dst_path)
    ]
    try:
        subprocess.run(cmd, check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        src_stat = src_path.stat()
        os.utime(dst_path, (src_stat.st_atime, src_stat.st_mtime))
        return True
    except subprocess.CalledProcessError:
        cmd_fallback = [
            FFMPEG_BIN, "-y", "-i", str(src_path),
            "-filter_complex", filter_complex,
            "-map", "[v]",
            "-map", "0:a?",
            "-c:v", "libx264", "-preset", "fast", "-crf", "22",
            "-pix_fmt", "yuv420p",
            "-c:a", "aac", "-b:a", "128k",
            "-movflags", "+faststart",
            "-metadata:s:v:0", "rotate=0",
            str(dst_path)
        ]
        try:
            subprocess.run(cmd_fallback, check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            src_stat = src_path.stat()
            os.utime(dst_path, (src_stat.st_atime, src_stat.st_mtime))
            return True
        except subprocess.CalledProcessError:
            return False


def process_local_media(
    raw_dir: Path,
    opt_dir: Path,
    max_w: int,
    max_h: int,
    quality: int,
    blur_background: bool = True,
    max_crop: float = DEFAULT_MAX_CROP,
    only_files: set[str] | None = None,
    label: str = "",
):
    """Processes downloaded media and writes optimized files to opt_dir."""
    opt_dir.mkdir(parents=True, exist_ok=True)
    raw_files = [
        f for f in raw_dir.iterdir()
        if f.is_file() and not f.name.startswith(".") and (only_files is None or f.name in only_files)
    ]

    processed_photos = 0
    processed_videos = 0
    total_saved_bytes = 0

    tag = f" [{label}]" if label else ""
    print(f"\n[OPTIMIZING{tag}] Processing {len(raw_files)} media files ({max_w}x{max_h}, max_crop={max_crop*100:.0f}%)...")

    for src_file in sorted(raw_files):
        suffix = src_file.suffix.lower()

        # Handle photos
        if suffix in IMAGE_EXTENSIONS:
            dst_filename = get_target_filename(src_file.name)
            dst_file = opt_dir / dst_filename
            try:
                orig_b, opt_b, secs = optimize_image(
                    src_file, dst_file, max_w, max_h, quality,
                    blur_background=blur_background, max_crop=max_crop,
                )
                saved_b = orig_b - opt_b
                total_saved_bytes += max(0, saved_b)
                saved_pct = (saved_b / orig_b * 100) if orig_b > 0 else 0

                print(f"  [IMAGE] {src_file.name} -> {dst_filename} "
                      f"({orig_b/1024:.0f}KB -> {opt_b/1024:.0f}KB, -{saved_pct:.0f}%, {secs:.2f}s)")
                processed_photos += 1
            except Exception as e:
                print(f"  [ERROR] Failed to process image {src_file.name}: {e}")

        # Handle videos
        elif suffix in VIDEO_EXTENSIONS:
            dst_filename = get_target_filename(src_file.name)
            dst_file = opt_dir / dst_filename

            w, h = get_video_dimensions(src_file)
            if blur_background and w and h and h > w:
                print(f"  [VIDEO] Vertical video detected ({w}x{h}). Adding blurred background...")
                t0 = time.time()
                success = optimize_vertical_video(src_file, dst_file, max_w, max_h)
                if success:
                    print(f"  [VIDEO] Rendered blurred background for {src_file.name} ({time.time() - t0:.1f}s)")
                    processed_videos += 1
                else:
                    print(f"  [WARN] Failed to blur video. Copying original as fallback.")
                    try:
                        os.link(src_file, dst_file)
                    except OSError:
                        shutil.copy2(src_file, dst_file)
            else:
                # Horizontal video: pass through without re-encoding, link to save disk space
                try:
                    os.link(src_file, dst_file)
                except OSError:
                    shutil.copy2(src_file, dst_file)
                print(f"  [VIDEO] Horizontal video passed through: {src_file.name}")
                processed_videos += 1

    print(f"\n--- Optimization Summary{tag} ({max_w}x{max_h}) ---")
    print(f"Photos:  {processed_photos} processed")
    print(f"Videos:  {processed_videos} processed")
    if total_saved_bytes > 0:
        print(f"Storage: Saved {total_saved_bytes / (1024 * 1024):.2f} MB on photos")


def cleanup_directory(directory: Path):
    """Safely removes a local directory and all its contents."""
    if directory.exists():
        print(f"[CLEANUP] Removing '{directory}' to free laptop disk space...")
        shutil.rmtree(directory, ignore_errors=True)


def remove_orphaned_remote_files(remote: str, orphaned_files: list[str], raw_remote: str, temp_dir: Path):
    """Deletes files from a clean remote that are no longer present in raw_remote."""
    if not orphaned_files:
        return
    print(f"\n[CLEANUP REMOTE] Found {len(orphaned_files)} file(s) in '{remote}' no longer present in '{raw_remote}':")
    for name in orphaned_files:
        print(f"  - {name}")
    local_path = Path(remote)
    if local_path.exists() and local_path.is_dir():
        for name in orphaned_files:
            (local_path / name).unlink(missing_ok=True)
    else:
        temp_dir.mkdir(parents=True, exist_ok=True)
        orphan_list_file = temp_dir / f"orphaned_{ re.sub(r'[^a-zA-Z0-9]', '_', remote) }.txt"
        orphan_list_file.write_text("\n".join(orphaned_files) + "\n")
        run_command(
            ["rclone", "delete", remote, "--files-from", str(orphan_list_file)],
            f"Removing {len(orphaned_files)} deleted media file(s) from '{remote}'"
        )


def main():
    parser = argparse.ArgumentParser(description="FrameOpen Google Drive Media Optimizer (16:10 + 16:9)")
    parser.add_argument("--raw-remote", default=DEFAULT_RAW_REMOTE,
                        help=f"Source rclone remote path (default: {DEFAULT_RAW_REMOTE})")
    parser.add_argument("--clean-remote", default=DEFAULT_CLEAN_REMOTE,
                        help=f"Target 16:10 (1920x1200) rclone remote path (default: {DEFAULT_CLEAN_REMOTE})")
    parser.add_argument("--wide-remote", default=DEFAULT_WIDE_REMOTE,
                        help=f"Target 16:9 (1920x1080) rclone remote path (default: {DEFAULT_WIDE_REMOTE})")
    parser.add_argument("--temp-dir", type=Path, default=Path("./temp_media"),
                        help="Temporary directory on laptop for processing (default: ./temp_media)")
    parser.add_argument("--max-width", type=int, default=DEFAULT_MAX_WIDTH,
                        help=f"16:10 max image width in pixels (default: {DEFAULT_MAX_WIDTH})")
    parser.add_argument("--max-height", type=int, default=DEFAULT_MAX_HEIGHT,
                        help=f"16:10 max image height in pixels (default: {DEFAULT_MAX_HEIGHT})")
    parser.add_argument("--wide-width", type=int, default=DEFAULT_WIDE_WIDTH,
                        help=f"16:9 widescreen max image width in pixels (default: {DEFAULT_WIDE_WIDTH})")
    parser.add_argument("--wide-height", type=int, default=DEFAULT_WIDE_HEIGHT,
                        help=f"16:9 widescreen max image height in pixels (default: {DEFAULT_WIDE_HEIGHT})")
    parser.add_argument("--quality", type=int, default=DEFAULT_JPEG_QUALITY,
                        help=f"JPEG output quality (default: {DEFAULT_JPEG_QUALITY})")
    parser.add_argument("--max-crop", type=float, default=DEFAULT_MAX_CROP,
                        help=f"Maximum fraction (0.0 to 1.0) to center-crop images toward display aspect ratio before adding blurred edges (default: {DEFAULT_MAX_CROP})")
    parser.add_argument("--no-blur", action="store_true",
                        help="Disable blurred background on non-matching aspect ratio photos/videos")
    parser.add_argument("--keep-temp", action="store_true",
                        help="Keep temporary media files on laptop instead of deleting them")
    parser.add_argument("--force", action="store_true",
                        help="Force re-processing of all raw media even if already present in target directories")

    args = parser.parse_args()

    blur_background = not args.no_blur
    raw_dir = args.temp_dir / "raw"
    clean_dir_16x10 = args.temp_dir / "clean_16x10"
    clean_dir_16x9 = args.temp_dir / "clean_16x9"

    # Step 1: Detect media to process across both 16:10 and 16:9 targets
    if not args.force:
        print(f"\n[INSPECTION] Checking for newly uploaded media...")
        print(f"  - Listing raw media in '{args.raw_remote}'...")
        all_raw = list_remote_files(args.raw_remote)
        print(f"  - Listing 16:10 clean media in '{args.clean_remote}'...")
        existing_16x10 = set(list_remote_files(args.clean_remote))
        print(f"  - Listing 16:9 wide media in '{args.wide_remote}'...")
        existing_16x9 = set(list_remote_files(args.wide_remote))

        supported_extensions = IMAGE_EXTENSIONS | VIDEO_EXTENSIONS
        expected_clean = set()
        pending_16x10 = []
        pending_16x9 = []

        for raw_name in all_raw:
            suffix = Path(raw_name).suffix.lower()
            if suffix not in supported_extensions:
                continue
            target_name = get_target_filename(raw_name)
            expected_clean.add(target_name)
            if target_name not in existing_16x10:
                pending_16x10.append(raw_name)
            if target_name not in existing_16x9:
                pending_16x9.append(raw_name)

        # Remove orphaned files from both clean_remote and wide_remote
        orphaned_16x10 = sorted(existing_16x10 - expected_clean)
        orphaned_16x9 = sorted(existing_16x9 - expected_clean)
        remove_orphaned_remote_files(args.clean_remote, orphaned_16x10, args.raw_remote, args.temp_dir)
        remove_orphaned_remote_files(args.wide_remote, orphaned_16x9, args.raw_remote, args.temp_dir)
        existing_16x10 -= set(orphaned_16x10)
        existing_16x9 -= set(orphaned_16x9)

        pending_union = sorted(set(pending_16x10) | set(pending_16x9))
        if not pending_union:
            if not args.keep_temp:
                cleanup_directory(args.temp_dir)
            print(f"\n[INFO] All media in '{args.raw_remote}' is up to date in both:")
            print(f"       - '{args.clean_remote}' (16:10, {len(existing_16x10)} items)")
            print(f"       - '{args.wide_remote}' (16:9,  {len(existing_16x9)} items)")
            print("       Nothing new to process! Use --force to re-process all media.")
            return

        print(f"\n[INFO] Pending media to process:")
        print(f"  - 16:10 ('{args.clean_remote}'): {len(pending_16x10)} new file(s)")
        print(f"  - 16:9  ('{args.wide_remote}'): {len(pending_16x9)} new file(s)")
    else:
        pending_union = None
        pending_16x10 = None
        pending_16x9 = None
        print(f"\n[FORCE MODE] Re-processing all media from '{args.raw_remote}' for both 16:10 and 16:9...")

    try:
        raw_dir.mkdir(parents=True, exist_ok=True)

        if pending_union is not None:
            print(f"\n[STEP 1/3] Downloading {len(pending_union)} raw media file(s) to temporary folder...")
            list_file = args.temp_dir / "pending_files.txt"
            list_file.write_text("\n".join(pending_union) + "\n")

            success = run_command(
                ["rclone", "copy", args.raw_remote, str(raw_dir), "--files-from", str(list_file), "--progress"],
                f"Downloading {len(pending_union)} raw media file(s)"
            )
            if not success:
                print("[ERROR] Failed to download media from remote.")
                return
        else:
            print(f"\n[STEP 1/3] Syncing all raw media from '{args.raw_remote}' to temporary folder...")
            success = run_command(
                ["rclone", "sync", args.raw_remote, str(raw_dir), "--progress"],
                f"Downloading media from '{args.raw_remote}'"
            )
            if not success:
                print("[ERROR] Failed to download media from remote.")
                return

        # Step 2: Optimize media locally for 16:10 (1920x1200) and 16:9 (1920x1080)
        print(f"\n[STEP 2/3] Optimizing media (blur_background={blur_background}, max_crop={args.max_crop*100:.0f}%)...")
        if pending_16x10 is None or len(pending_16x10) > 0:
            process_local_media(
                raw_dir=raw_dir,
                opt_dir=clean_dir_16x10,
                max_w=args.max_width,
                max_h=args.max_height,
                quality=args.quality,
                blur_background=blur_background,
                max_crop=args.max_crop,
                only_files=set(pending_16x10) if pending_16x10 is not None else None,
                label="16:10 Standard",
            )

        if pending_16x9 is None or len(pending_16x9) > 0:
            process_local_media(
                raw_dir=raw_dir,
                opt_dir=clean_dir_16x9,
                max_w=args.wide_width,
                max_h=args.wide_height,
                quality=args.quality,
                blur_background=blur_background,
                max_crop=args.max_crop,
                only_files=set(pending_16x9) if pending_16x9 is not None else None,
                label="16:9 Widescreen",
            )

        # Step 3: Upload optimized media to respective remotes
        print(f"\n[STEP 3/3] Uploading optimized media to Google Drive...")
        if pending_16x10 is None:
            run_command(
                ["rclone", "sync", str(clean_dir_16x10), args.clean_remote, "--progress"],
                f"Syncing 16:10 media to '{args.clean_remote}'"
            )
        elif len(pending_16x10) > 0:
            run_command(
                ["rclone", "copy", str(clean_dir_16x10), args.clean_remote, "--progress"],
                f"Uploading {len(pending_16x10)} new 16:10 media file(s) to '{args.clean_remote}'"
            )

        if pending_16x9 is None:
            run_command(
                ["rclone", "sync", str(clean_dir_16x9), args.wide_remote, "--progress"],
                f"Syncing 16:9 widescreen media to '{args.wide_remote}'"
            )
        elif len(pending_16x9) > 0:
            run_command(
                ["rclone", "copy", str(clean_dir_16x9), args.wide_remote, "--progress"],
                f"Uploading {len(pending_16x9)} new 16:9 widescreen media file(s) to '{args.wide_remote}'"
            )

        print("\n[SUCCESS] Media optimization completed successfully for both 16:10 and 16:9!")

    finally:
        # Always clean up temporary files unless explicitly requested to keep them
        if not args.keep_temp:
            print("\n[CLEANUP] Cleaning up temporary files from laptop...")
            cleanup_directory(args.temp_dir)
            print("[CLEANUP] Complete — 0 MB remaining on laptop.")


if __name__ == "__main__":
    main()
