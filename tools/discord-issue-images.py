#!/usr/bin/env python3
"""Download original mirrored Discord images and videos from a Plozz issue and its replies."""

import argparse
import json
import math
from pathlib import Path
import re
import runpy
import subprocess
import sys
import tempfile
from urllib.parse import urlsplit


BRIDGE = runpy.run_path(str(Path(__file__).with_name("discord-bridge.py")))
VIDEO_FORMATS = {".mp4": "mov", ".mov": "mov", ".m4v": "mov", ".webm": "matroska", ".mkv": "matroska"}
ATTACHMENT = re.compile(
    r"^- \[[^\]\n]*\]\(<(https://(?:cdn\.discordapp\.com|media\.discordapp\.net)"
    r"/attachments/[0-9]+/([0-9]+)/[^\s/<>\"\\?]+?\.(?:jpe?g|png|gif|webp|mp4|mov|m4v|webm|mkv)"
    r"(?:\?[^\s<>\"\\]*)?)>\)\r?$", re.MULTILINE | re.IGNORECASE
)


def images(record):
    body = record.get("body") or ""
    if (record.get("user") or {}).get("login") != BRIDGE["GITHUB_BOT"]:
        return {}
    meta = BRIDGE["metadata"](body)
    if not meta or meta["kind"] not in ("report", "reply"):
        return {}
    _, start, rest = body.partition(BRIDGE["START"])
    region, end, _ = rest.partition(BRIDGE["END"])
    if not start or not end:
        return {}
    return {identifier: url for url, identifier in ATTACHMENT.findall(region)}


def download(url):
    # Keep signed URLs off the command line and out of diagnostics. No redirects.
    suffix = Path(urlsplit(url).path).suffix.lower()
    video = suffix in VIDEO_FORMATS
    limit = (100 if video else 10) * 1024 * 1024
    seconds = 90 if video else 20
    result = subprocess.run(
        ["curl", "-q", "--silent", "--fail", "--globoff", "--max-time", str(seconds),
         "--max-filesize", str(limit), "--config", "-"],
        input=f'url = "{url}"\n'.encode(), capture_output=True, timeout=seconds + 5
    )
    data = result.stdout
    if result.returncode or len(data) > limit:
        return None
    if video:
        if VIDEO_FORMATS[suffix] == "mov":
            if data[4:8] not in (b"ftyp", b"moov", b"mdat", b"wide", b"free"):
                return None
        elif not data.startswith(b"\x1a\x45\xdf\xa3"):
            return None
        return suffix[1:], data
    for signature, suffix in [(b"\xff\xd8\xff", "jpg"), (b"\x89PNG\r\n\x1a\n", "png"),
                              (b"GIF87a", "gif"), (b"GIF89a", "gif")]:
        if data.startswith(signature):
            return suffix, data
    if data.startswith(b"RIFF") and data[8:12] == b"WEBP":
        return "webp", data
    return None


def sample_video(path):
    source = ["-v", "error", "-protocol_whitelist", "file", "-f", VIDEO_FORMATS[path.suffix], "-i", str(path)]
    probe = subprocess.run(
        ["ffprobe", *source, "-select_streams", "V:0", "-show_entries",
         "format=duration:stream=codec_name,width,height,duration", "-of", "json"],
        capture_output=True, timeout=15, check=True
    )
    metadata = json.loads(probe.stdout)
    if not metadata.get("streams"):
        raise ValueError("No video stream")
    stream = metadata["streams"][0]
    duration = float(stream.get("duration") or metadata.get("format", {}).get("duration", 0))
    if not math.isfinite(duration) or duration <= 0:
        raise ValueError("Unknown duration")
    sheet = path.with_suffix(".preview.jpg")
    filters = (f"setpts=PTS-STARTPTS,fps=12/{duration}:round=up,"
               "scale=360:300:force_original_aspect_ratio=decrease,setsar=1,"
               "pad=360:300:(ow-iw)/2:(oh-ih)/2,tile=4x3")
    subprocess.run(
        ["ffmpeg", "-nostdin", "-threads", "2", *source, "-map", "0:V:0", "-an", "-sn", "-dn",
         "-vf", filters, "-frames:v", "1", "-q:v", "2", "-map_metadata", "-1", str(sheet)],
        capture_output=True, timeout=90, check=True
    )
    if not sheet.is_file() or not sheet.stat().st_size:
        raise ValueError("No frames decoded")
    print(f"{sheet} ({duration:.2f}s, {stream['width']}x{stream['height']}, {stream['codec_name']})")
    print("Sample targets in seconds, left to right by row:",
          " ".join(f"{i * duration / 12:.2f}" for i in range(12)))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("issue", type=int)
    parser.add_argument("--preview", action="store_true", help="Also generate silent video contact sheets with FFmpeg")
    args = parser.parse_args()
    number = args.issue
    if number < 1:
        parser.error("Expected a positive issue number")
    path = f"repos/{BRIDGE['REPO']}/issues/{number}"
    links = images(json.loads(subprocess.check_output(["gh", "api", path], timeout=30)))
    pages = subprocess.check_output(["gh", "api", "--paginate", "--slurp", path + "/comments"], timeout=60)
    for page in json.loads(pages):
        for comment in page:
            links.update(images(comment))
    if not links:
        sys.exit("No supported mirrored images or videos found.")
    directory = Path(tempfile.mkdtemp(prefix=f"plozz-{number}-"))
    failed = False
    for identifier, url in links.items():
        try:
            attachment = download(url)
        except subprocess.TimeoutExpired:
            attachment = None
        if not attachment:
            print(f"Attachment {identifier} unavailable, unsupported or over limit. Check Discord or retry after sync.", file=sys.stderr)
            failed = True
            continue
        suffix, data = attachment
        destination = directory / f"{identifier}.{suffix}"
        destination.write_bytes(data)
        print(destination)
        if args.preview and destination.suffix in VIDEO_FORMATS:
            try:
                sample_video(destination)
            except FileNotFoundError:
                print("Video preview requires ffmpeg and ffprobe on PATH.", file=sys.stderr)
                failed = True
            except (subprocess.SubprocessError, ValueError, KeyError):
                print(f"Could not sample video {identifier}; inspect the original locally.", file=sys.stderr)
                failed = True
    return int(failed)


if __name__ == "__main__":
    sys.exit(main())
