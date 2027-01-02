#!/usr/bin/env python3
"""Add a per-picture ASS marker to a private clip or compare it to a TV capture."""

import argparse
import bisect
import itertools
import json
from pathlib import Path
import re
import struct
import subprocess
import sys


def timestamps(movie, *, allow_preroll=False):
    result = subprocess.check_output([
        "ffprobe", "-v", "error", "-select_streams", "v:0", "-show_packets",
        "-show_entries", "packet=pts_time", "-of", "json", movie,
    ])
    times = sorted(float(packet["pts_time"]) for packet in json.loads(result)["packets"])
    if not times or not -0.001 <= times[0] <= (0.2 if allow_preroll else 0.001) or times[-1] > 75:
        raise ValueError("Use a zero-based clip of at most 75 seconds")
    if any(b - a < 0.01 for a, b in zip(times, times[1:])):
        raise ValueError("Each video picture must have a distinct ASS centisecond")
    return times


def marker(index):
    return 8 + 8 * (index % 28)


def witness_filter(text=False):
    bands = (202,) if text else (202, 682)
    boxes = [f"drawbox=x=0:y={y}:w=1920:h=60:color=black:t=fill" for y in bands]
    if text:
        boxes.append("drawbox=x=0:y=840:w=1920:h=240:color=black:t=fill")
    for i in range(28):
        for y in bands:
            boxes.append(f"drawbox=x={marker(i) * 8}:y={y + 6}:w=48:h=48:color=white:t=fill:enable='eq(mod(n,28),{i})'")
    return ",".join(boxes)


def box_index(columns):
    # Ignore isolated highlights in the original video. Never guess between two boxes.
    runs = []
    for x in columns:
        if not runs or x != runs[-1][1] + 1:
            runs.append([x, x])
        else:
            runs[-1][1] = x
    boxes = [round(a / 64) for a, b in runs if 43 <= b - a + 1 <= 51 and abs(a - round(a / 64) * 64) <= 2]
    return boxes[0] if len(boxes) == 1 and 1 <= boxes[0] <= 28 else None


def read_box(rgb, *, video):
    # Authored masks can cover part of the video bar. Require independent, agreeing scanlines.
    def lit(pixel):
        r, g, b = pixel
        return min(pixel) > 210 if video else g > 210 and r < 50 and b < 50

    rows = range(212, 256, 8) if video else range(20, 56, 8)
    indices = [box_index(x for x in range(1920) if lit(rgb.getpixel((x, y)))) for y in rows]
    if video:
        for y in range(692, 736, 8):
            pixels = [rgb.getpixel((x, y)) for x in range(1920)]
            if sum(max(pixel) < 32 for pixel in pixels) >= 1600:
                indices.append(box_index(x for x, pixel in enumerate(pixels) if lit(pixel)))
    visible = [i for i in indices if i is not None]
    return visible[0] if len(visible) >= 2 and len(set(visible)) == 1 else None


def check_witness(folder, text=False, *, minimum_positions=2):
    from PIL import Image

    positions = set()
    total = failed = 0
    for path in sorted(folder.glob("*.png")):
        with Image.open(path) as image:
            rgb = image.convert("RGB").resize((1920, 1080))
        video = read_box(rgb, video=True)
        if text:
            # Default TV text at the bottom: a narrow or wide glyph run on alternating pictures.
            ink = rgb.crop((0, 890, 1920, 1060)).convert("L").point(lambda y: 255 if y > 160 else 0).getbbox()
            width = ink[2] - ink[0] if ink else 0
            subtitle = 1 if 0 < width < 50 else 0 if 150 < width < 520 else None
            expected = video % 2 if video is not None else None
        else:
            subtitle = read_box(rgb, video=False)
            expected = video
        total += 1
        if video is not None:
            positions.add(video)
        if video is None or subtitle is None or expected != subtitle:
            failed += 1
            print(f"{path.name} video={video} expected={expected} subtitle={subtitle}")
    if len(positions) < minimum_positions or (text and len({x % 2 for x in positions}) != 2):
        raise ValueError("Insufficient advancing video markers in screenshots")
    print(f"screens={total} matches={total - failed} mismatches={failed}")
    return int(failed != 0)


def recording_markers(path):
    import numpy as np

    def position(mask):
        columns = mask.sum(axis=0) >= 6
        lit = np.flatnonzero(columns.reshape(28, 16).sum(axis=1) >= 9)
        return int(lit[0]) + 1 if len(lit) == 1 else None

    command = ["ffmpeg", "-v", "error", "-i", path, "-vf",
               "scale=480:270:flags=area,crop=480:192:0:0,settb=1/60,setpts=N",
               "-fps_mode", "passthrough", "-enc_time_base", "filter",
               "-pix_fmt", "rgb24", "-f", "rawvideo", "-"]
    with subprocess.Popen(command, stdout=subprocess.PIPE) as process:
        while data := process.stdout.read(480 * 192 * 3):
            rgb = np.frombuffer(data, dtype=np.uint8).reshape(192, 480, 3)
            white = {position(rgb[y:y + 8, 16:464].min(axis=2) > 200) for y in (54, 174)} - {None}
            ink = rgb[5:13, 16:464]
            green = position((ink[:, :, 1] > 180) & (ink[:, :, 0] < 75) & (ink[:, :, 2] < 75))
            yield white.pop() if len(white) == 1 else None, green
        if process.wait():
            raise subprocess.CalledProcessError(process.returncode, command)


def check_recording(rows):
    rows = list(rows)
    marked = [i for i, row in enumerate(rows) if row != (None, None)]
    if not marked:
        raise ValueError("No witness markers in recording")
    first, last = marked[0], marked[-1]
    previous = None
    mismatches = unreadable = jumps = pictures = 0
    for i in range(first, last + 1):
        video, subtitle = rows[i]
        if video is None or subtitle is None:
            unreadable += 1
        elif video != subtitle:
            mismatches += 1
        if video != subtitle or video is None:
            print(f"refresh={i} video={video} subtitle={subtitle}")
        if video is not None and video != previous:
            if previous is not None and video != previous % 28 + 1:
                jumps += 1
                print(f"refresh={i} video jump={previous}->{video}")
            pictures += 1
            previous = video
    if pictures < 28:
        raise ValueError("Record at least one full marker cycle")
    print(f"refreshes={last - first + 1} pictures={pictures} mismatches={mismatches} "
          f"unreadable={unreadable} jumps={jumps}")
    return int(bool(mismatches or unreadable or jumps))


def stamp(seconds):
    minutes, cs = divmod(round(seconds * 100), 6000)
    return f"0:{minutes:02}:{cs // 100:02}.{cs % 100:02}"


def edges(times, *, on_picture=False):
    if on_picture:
        if any(t != round(t, 3) for t in times):
            raise ValueError("Exact Matroska cue boundaries require millisecond picture timestamps")
        return [*times, times[-1] + 0.04]
    return [0] + [(a + b) / 2 for a, b in zip(times, times[1:])] + [times[-1] + 0.04]


def mark_text(times, *, on_picture=False):
    def timestamp(t):
        m, ms = divmod(round(t * 1000), 60000)
        return f"00:{m:02}:{ms // 1000:02},{ms % 1000:03}"

    boundaries = edges(times, on_picture=on_picture)
    for i, (start, end) in enumerate(zip(boundaries, boundaries[1:])):
        print(i + 1, f"{timestamp(start)} --> {timestamp(end)}", "MMMMMMMM" if i % 2 else "I", "", sep="\n")


def bitmap_markers(times, *, on_picture=False):
    """Independent 1080p PGS display sets using a one-color, run-length encoded rectangle."""
    pixels = struct.pack(">HH", 48, 40) + bytes([0, 0x80 | 48, 1, 0, 0]) * 40
    for i, start in enumerate(edges(times, on_picture=on_picture)[:-1]):
        pts = round(start * 90_000)
        x = marker(i) * 8
        composition = struct.pack(">HHBHBBBBHBBHH", 1920, 1080, 0x10, i, 0x80, 0, 0, 1, 0, 0, 0, x, 16)
        window = struct.pack(">BBHHHH", 1, 0, x, 16, 48, 40)
        palette = bytes([0, 0, 1, 145, 34, 54, 255])
        bitmap = bytes([0, 0, 0, 0xc0]) + len(pixels).to_bytes(3, "big") + pixels
        for kind, data in [(0x16, composition), (0x17, window), (0x14, palette), (0x15, bitmap), (0x80, b"")]:
            yield b"PG" + struct.pack(">IIBH", pts, pts, kind, len(data)) + data


def mark(times, track):
    script = track.read_text(encoding="utf-8-sig")
    if not all(re.search(rf"^{key}:\s*{value}\s*$", script, re.M)
               for key, value in (("PlayResX", 1920), ("PlayResY", 1080))):
        raise ValueError("Use a 1920x1080 ASS script")
    events = script.split("[Events]", 1)[1]
    style = re.search(r"^Dialogue: [^,]*,[^,]*,[^,]*,([^,]+),", events, re.M)[1]
    print(script[:script.index("[Events]") + len("[Events]")])
    print(next(line for line in events.splitlines() if line.startswith("Format:")))
    lines = [line for line in events.splitlines() if line.startswith("Dialogue:")]
    boundaries = edges(times)
    for index, (start, end) in enumerate(zip(boundaries, boundaries[1:])):
        lines.append(f"Dialogue: 999,{stamp(start)},{stamp(end)},{style},,0,0,0,,"
                     rf"{{\an7\pos({marker(index) * 8},16)\bord0\shad0\fscx100\fscy100\alpha&H00&\1c&H00FF00&\p1}}"
                     "m 0 0 l 48 0 48 40 0 40")
    print("\n".join(sorted(lines, key=lambda line: line.split(",")[1])))


def compare(times, log, shift):
    seen = set()
    errors = []
    for line in log.read_text().splitlines():
        match = re.search(r" frame=([0-9.]+) .* marker=(-?\d+)", line)
        if not match:
            continue
        pts = float(match[1]) - shift
        index = bisect.bisect_right(times, pts + 0.001) - 1
        if index < 0 or abs(times[index] - pts) > 0.001:
            raise ValueError(f"No source frame at {pts:.6f}; check the item clock shift")
        seen.add(index)
        actual = int(match[2])
        if abs(actual - marker(index)) > 1:
            errors.append((index, times[index], marker(index), actual))
    if not seen:
        raise ValueError("No native video frames captured")
    missing = max(seen) - min(seen) + 1 - len(seen)
    print(f"frames={len(seen)} range={min(seen)}..{max(seen)} missing={missing} mismatches={len(errors)}")
    for error in errors[:20]:
        print("frame=%d pts=%.6f expected=%d observed=%d" % error)
    return int(bool(missing or errors))


def continuity(log):
    """Flag short interior clears. Readbacks can lead the compositor; inspect the scene before assigning cause."""
    samples = []
    for line in log.read_text().splitlines():
        if "SYNC failed" in line:
            raise ValueError("Playback probe failed")
        if "SYNC refresh=" in line:
            row = dict(re.findall(r"(\w+)=(\S+)", line))
            samples.append((float(row["refresh"]), float(row["frame"]), int(row["pixels"]), int(row.get("peakAlpha", -1))))
    frames = [row[1] for row in samples if row[1] >= 0]
    if len(frames) < 2 or frames[-1] <= frames[0] or not any(row[2] for row in samples):
        raise ValueError("Need advancing native video and visible subtitle samples")
    if any(b[0] <= a[0] for a, b in zip(samples, samples[1:])):
        raise ValueError("Use one continuous capture")
    gaps = short = 0
    groups = [list(run) for _, run in itertools.groupby(samples, key=lambda s: s[2] == 0)]
    for i, run in enumerate(groups[1:-1], 1):
        if run[0][2]:
            continue
        gaps += 1
        pictures = [row[1] for row in run if row[1] >= 0]
        if len(pictures) <= 1:
            short += 1
            duration = groups[i + 1][0][0] - run[0][0]
            alpha = min(row[3] for row in run)
            print(f"refresh={run[0][0]:.6f} low_ink_ms={duration * 1000:.1f} min_peak_alpha={alpha} new_frames={pictures}")
    print(f"frames={len(frames)} range={frames[0]:.3f}..{frames[-1]:.3f} gaps={gaps} short={short}")
    return int(short > 0)


def picture_matches(pictures, captures):
    """HDR tone mapping changes brightness. Require both edge directions to identify the same frame."""
    import numpy as np

    def edges(batch, axis):
        diff = np.diff(batch.astype(np.float32), axis=axis).reshape(len(batch), -1)
        return diff / np.linalg.norm(diff, axis=1, keepdims=True).clip(min=0.001)

    if len(pictures) < 2 or not len(captures):
        raise ValueError("Need reference pictures and screenshot attachments")
    winners = []
    for axis in (1, 2):
        query = edges(captures, axis).T
        scores = np.concatenate([edges(pictures[i:i + 32], axis) @ query for i in range(0, len(pictures), 32)])
        best = scores.argmax(axis=0)
        second, first = np.partition(scores, -2, axis=0)[-2:]
        winners.append((best, (first > 0.9) & (first - second > 0.001)))
    (vertical, clear_y), (horizontal, clear_x) = winners
    return zip(horizontal, clear_y & clear_x & (horizontal == vertical))


def screens(movie, times, folder):
    """Match the picture independently of the marker, ignoring the top and bottom subtitle bands."""
    import numpy as np
    from PIL import Image

    raw = subprocess.check_output([
        "ffmpeg", "-v", "error", "-i", movie, "-map", "0:v:0", "-fps_mode", "passthrough",
        "-vf", "scale=320:180:flags=area,format=gray", "-f", "rawvideo", "-",
    ])
    pictures = np.frombuffer(raw, dtype=np.uint8).reshape((-1, 180, 320))
    if len(pictures) != len(times):
        raise ValueError("Decoded picture count differs from source PTS count")
    files = sorted(folder.glob("*.png"))
    captures, markers = [], []
    for path in files:
        with Image.open(path) as image:
            captures.append(np.asarray(image.convert("L").resize((320, 180)))[25:155])
            rgb = image.convert("RGB").resize((1920, 1080))
            markers.append((read_box(rgb, video=False) or 0) * 8)
    failed = False
    matches = picture_matches(pictures[:, 25:155], np.asarray(captures))
    for path, actual, (first, unambiguous) in zip(files, markers, matches, strict=True):
        status = "ambiguous" if not unambiguous else "match" if actual == marker(first) else "mismatch"
        print(f"{path.name} frame={first} pts={times[first]} expected={marker(first)} observed={actual} {status}")
        failed |= status != "match"
    return int(failed)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("input", type=Path, help="Video clip, --continuity log or --witness-screens directory")
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--mark", type=Path, metavar="ASS")
    mode.add_argument("--compare", type=Path, metavar="LOG")
    mode.add_argument("--continuity", action="store_true", help="Flag interior clears spanning at most one new picture")
    mode.add_argument("--screens", type=Path, metavar="FRAMES")
    mode.add_argument("--witness-filter", action="store_true", help="Print a 1080p SDR video-side reference filter")
    mode.add_argument("--witness-screens", action="store_true", help="Compare the white and green boxes in a screenshot directory")
    mode.add_argument("--witness-recording", action="store_true", help="Check every captured refresh of a 16:9 ASS or PGS witness")
    mode.add_argument("--mark-text", action="store_true", help="Write alternating one-picture SubRip cues")
    mode.add_argument("--mark-pgs", action="store_true", help="Write a binary 1080p PGS marker stream")
    parser.add_argument("--on-picture", action="store_true", help="Start each text or PGS cue at the picture PTS instead of halfway between pictures")
    parser.add_argument("--text", action="store_true", help="Use the text variant of the witness filter or screenshot check")
    parser.add_argument("--item-shift", type=float, default=0)
    args = parser.parse_args()
    if args.text and not (args.witness_filter or args.witness_screens):
        parser.error("--text requires --witness-filter or --witness-screens")
    if args.on_picture and not (args.mark_pgs or args.mark_text):
        parser.error("--on-picture requires --mark-pgs or --mark-text")
    if args.witness_screens:
        raise SystemExit(check_witness(args.input, args.text))
    if args.witness_recording:
        raise SystemExit(check_recording(recording_markers(args.input)))
    if args.continuity:
        raise SystemExit(continuity(args.input))
    frames = timestamps(args.input, allow_preroll=args.mark_pgs or args.screens is not None)
    if args.witness_filter:
        print(witness_filter(args.text))
    elif args.mark_pgs:
        if sys.stdout.isatty():
            parser.error("Redirect PGS output to a .sup file")
        sys.stdout.buffer.writelines(bitmap_markers(frames, on_picture=args.on_picture))
    elif args.mark_text:
        mark_text(frames, on_picture=args.on_picture)
    elif args.mark:
        mark(frames, args.mark)
    elif args.screens:
        raise SystemExit(screens(args.input, frames, args.screens))
    else:
        raise SystemExit(compare(frames, args.compare, args.item_shift))
