#!/usr/bin/env python3
"""Add a per-picture ASS marker to a private clip or compare it to a TV capture."""

import argparse
import bisect
import json
from pathlib import Path
import re
import subprocess


def timestamps(movie):
    result = subprocess.check_output([
        "ffprobe", "-v", "error", "-select_streams", "v:0", "-show_packets",
        "-show_entries", "packet=pts_time", "-of", "json", movie,
    ])
    times = sorted(float(packet["pts_time"]) for packet in json.loads(result)["packets"])
    if not times or abs(times[0]) > 0.001 or times[-1] > 75:
        raise ValueError("Use a zero-based clip of at most 75 seconds")
    if any(b - a < 0.01 for a, b in zip(times, times[1:])):
        raise ValueError("Each video picture must have a distinct ASS centisecond")
    return times


def marker(index):
    return 8 + 8 * (index % 28)


def witness_filter():
    boxes = ["drawbox=x=0:y=202:w=1920:h=60:color=black:t=fill"]
    for i in range(28):
        boxes.append(f"drawbox=x={marker(i) * 8}:y=208:w=48:h=48:color=white:t=fill:enable='eq(mod(n,28),{i})'")
    return ",".join(boxes)


def stamp(seconds):
    minutes, cs = divmod(round(seconds * 100), 6000)
    return f"0:{minutes:02}:{cs // 100:02}.{cs % 100:02}"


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
    edges = [0] + [(a + b) / 2 for a, b in zip(times, times[1:])] + [times[-1] + 0.04]
    for index, (start, end) in enumerate(zip(edges, edges[1:])):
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


def screens(movie, times, folder):
    """Match the picture independently of the marker, ignoring the top and bottom subtitle bands."""
    import numpy as np
    from PIL import Image

    def normalize(pixels):
        axes = (-1, -2)
        return (pixels - pixels.mean(axis=axes, keepdims=True)) / pixels.std(axis=axes, keepdims=True).clip(min=0.001)

    raw = subprocess.check_output([
        "ffmpeg", "-v", "error", "-i", movie, "-map", "0:v:0", "-fps_mode", "passthrough",
        "-vf", "scale=128:72,format=gray", "-f", "rawvideo", "-",
    ])
    pictures = np.frombuffer(raw, dtype=np.uint8).reshape((-1, 72, 128))
    if len(pictures) != len(times):
        raise ValueError("Decoded picture count differs from source PTS count")
    reference = normalize(pictures[:, 12:60].astype(np.float32))
    files = sorted(folder.glob("*.png"))
    if not files:
        raise ValueError("No screenshot attachments")
    failed = False
    for path in files:
        with Image.open(path) as image:
            picture = normalize(np.asarray(image.convert("L").resize((128, 72)))[12:60])
            strip = np.asarray(image.convert("RGB").resize((1920, 1080)))[20:52]
        error = ((reference - picture) ** 2).mean(axis=(1, 2))
        first, second = error.argsort()[:2]
        green = (strip[:, :, 1] > 210) & (strip[:, :, 0] < 50) & (strip[:, :, 2] < 50)
        columns = np.flatnonzero(green.sum(axis=0) >= 28)
        actual = round(int(columns[0]) / 8) if len(columns) in range(44, 51) else -1
        unambiguous = error[first] < 0.05 and error[second] > error[first] + 1e-5
        status = "ambiguous" if not unambiguous else "match" if actual == marker(first) else "mismatch"
        print(f"{path.name} frame={first} pts={times[first]} expected={marker(first)} observed={actual} {status}")
        failed |= status != "match"
    return int(failed)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("movie", type=Path)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--mark", type=Path, metavar="ASS")
    mode.add_argument("--compare", type=Path, metavar="LOG")
    mode.add_argument("--screens", type=Path, metavar="FRAMES")
    mode.add_argument("--witness-filter", action="store_true", help="Print a 1080p SDR video-side reference filter")
    parser.add_argument("--item-shift", type=float, default=0)
    args = parser.parse_args()
    frames = timestamps(args.movie)
    if args.witness_filter:
        print(witness_filter())
    elif args.mark:
        mark(frames, args.mark)
    elif args.screens:
        raise SystemExit(screens(args.movie, frames, args.screens))
    else:
        raise SystemExit(compare(frames, args.compare, args.item_shift))
