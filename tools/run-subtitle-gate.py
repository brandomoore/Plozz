#!/usr/bin/env python3
"""Replay a private 23.976 fps clip on the dedicated first-generation Apple TV 4K."""

import argparse
import contextlib
import http.server
import ipaddress
import json
import math
import os
from pathlib import Path
import re
import runpy
import socket
import statistics
import subprocess
import tempfile
import threading
import time
from typing import NamedTuple


ROOT = Path(__file__).resolve().parents[1]
PROBE = runpy.run_path(str(ROOT / "tools/subtitle-frame-probe.py"))
LOCK = runpy.run_path(str(ROOT / "tools/lib/physical-device-lock.py"))["physical_device_lock"]
WINDOW = 40
STEP = 1001 / 24000


class Sample(NamedTuple):
    refresh: float
    frame: float
    elapsed: float
    source: float
    pixels: int
    marker: int


class ClipHandler(http.server.BaseHTTPRequestHandler):
    def handle(self):
        with contextlib.suppress(BrokenPipeError, ConnectionResetError):
            super().handle()

    def log_message(self, *args):
        pass

    def do_HEAD(self):
        self.do_GET(head=True)

    def do_GET(self, head=False):
        server = self.server
        if self.client_address[0] != server.tv or self.path not in server.files:
            return self.send_error(404)
        path = server.files[self.path]
        size = path.stat().st_size
        first, last = 0, size - 1
        requested = self.headers.get("Range")
        if requested:
            match = re.fullmatch(r"bytes=(\d*)-(\d*)", requested)
            if not match or not any(match.groups()):
                return self.send_error(416)
            start, end = match.groups()
            if start:
                first = int(start)
                last = min(last, int(end)) if end else last
            else:
                first = max(0, size - int(end))
            if first > last:
                return self.send_error(416)
        if server.shaped:
            time.sleep(0.12)
        self.send_response(206 if requested else 200)
        self.send_header("Accept-Ranges", "bytes")
        self.send_header("Content-Length", str(last - first + 1))
        self.send_header("Content-Type", "application/x-subrip" if self.path.endswith(".srt") else "video/x-matroska")
        if requested:
            self.send_header("Content-Range", f"bytes {first}-{last}/{size}")
        self.end_headers()
        if head:
            return
        with path.open("rb") as stream:
            with server.counts:
                server.requests += 1
            stream.seek(first)
            while stream.tell() <= last:
                chunk = stream.read(min(last + 1 - stream.tell(), 64 * 1024))
                if not chunk:
                    raise OSError("Clip truncated during playback")
                if server.shaped:
                    with server.pacing:
                        deadline = max(server.resume, time.monotonic()) + len(chunk) * 8 / 34_000_000
                        if server.stop.wait(max(0, deadline - time.monotonic())):
                            return
                self.wfile.write(chunk)
                with server.counts:
                    server.sent += len(chunk)


@contextlib.contextmanager
def serve(tv, clip, case, link):
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as route:
        route.connect((tv, 9))
        host = route.getsockname()[0]
    with http.server.ThreadingHTTPServer((host, 0), ClipHandler) as server:
        server.tv = tv
        server.files = {"/clip.mkv": clip}
        if case == "sidecar":
            server.files["/clip.srt"] = clip.with_suffix(".srt")
        server.pacing = threading.Lock()
        server.counts = threading.Lock()
        server.sent = server.requests = 0
        server.stop = threading.Event()
        server.shaped = link != "clean"
        server.resume = 0
        thread = threading.Thread(target=server.serve_forever)
        thread.start()
        try:
            yield server, f"http://{host}:{server.server_port}/clip.mkv"
        finally:
            server.stop.set()
            server.shutdown()
            thread.join()


def capture(device, server, url, case, link, log, delay):
    env = {k: v for k, v in os.environ.items() if not k.startswith("DEVICECTL_CHILD_PLOZZ_SYNC_")}
    env.update(DEVICECTL_CHILD_PLOZZ_SYNC_STREAM=url, DEVICECTL_CHILD_PLOZZ_SYNC_FRAMES="1",
               DEVICECTL_CHILD_PLOZZ_SYNC_SYSTEM_STYLE="1", DEVICECTL_CHILD_PLOZZ_SYNC_HDR=str(int(case != "animation")),
               DEVICECTL_CHILD_PLOZZ_SYNC_OFF=str(int(case == "off")),
               DEVICECTL_CHILD_PLOZZ_SYNC_SIDECAR=str(int(case == "sidecar")))
    if delay:
        env["DEVICECTL_CHILD_PLOZZ_SYNC_DELAY"] = str(delay)
    command = ["xcrun", "devicectl", "device", "process", "launch", "--device", device,
               "--console", "--timeout", "140", "--terminate-existing",
               "com.thatcube.Plozz.FocusHost", "--stream-sync-probe"]
    with log.open("x") as out, subprocess.Popen(command, env=env, stdout=subprocess.PIPE,
                                               stderr=subprocess.STDOUT, text=True, errors="replace") as proc:
        try:
            for line in proc.stdout:
                if "SYNC " not in line:
                    continue
                out.write(line[line.index("SYNC "):])
                if "SYNC failed" in line or "SYNC capture" in line:
                    break
                match = re.search(r" elapsed=([\d.]+)", line)
                if match:
                    elapsed = float(match[1])
                    if link == "outage" and not server.resume and elapsed >= 5:
                        server.resume = time.monotonic() + 19
                    if elapsed >= WINDOW + 0.5:
                        return
            raise RuntimeError(f"Device capture ended early; see {log}")
        finally:
            if proc.poll() is None:
                proc.terminate()


def witness(url, log, codec):
    env = dict(os.environ, PLOZZ_SYNC_STREAM=url, PLOZZ_SYNC_COUNT="24", PLOZZ_SYNC_FIRST_MS="5000",
               PLOZZ_SYNC_INTERVAL_MS="1300", PLOZZ_SYNC_RATE="1", PLOZZ_SYNC_HDR="0", PLOZZ_PHYSICAL_HOME_LOCKED="1")
    with log.open("x") as output:
        subprocess.run(["bash", "tools/run-physical-home-rows-first.sh", "--capture-subtitles"], cwd=ROOT,
                       env=env, stdout=output, stderr=subprocess.STDOUT, check=True)
    lines = log.read_text().splitlines()
    routes = [line.removeprefix("PLZREMOTE_SUBTITLE route=") for line in lines
              if line.startswith("PLZREMOTE_SUBTITLE route=")]
    if len(routes) != 1 or routes[0] not in ("localHLS", "software"):
        raise ValueError(f"Expected a single verified video route; check the installed probe and runner: {log}")
    coverage = re.findall(r"^PLZREMOTE_SUBTITLE paired (\d+)/(\d+)$", "\n".join(lines), re.M)
    if len(coverage) != 1:
        raise ValueError(f"Missing or conflicting timed-picture evidence: {log}")
    paired, samples = map(int, coverage[0])
    if samples < 24 or paired > samples:
        raise ValueError(f"Incomplete timed-picture evidence: {log}")
    folder = Path(next(line[11:] for line in lines if line.startswith("Artifacts: "))) / "frames"
    if len(list(folder.glob("*.png"))) != 24:
        raise ValueError("Incomplete screen evidence")
    with (log.parent / "screens.txt").open("x") as report, contextlib.redirect_stdout(report):
        failed = PROBE["check_witness"](folder, text=codec in ("subrip", "webvtt"), minimum_positions=8)
    errors = ["screen marker mismatch"] if failed else []
    if paired != (samples if routes[0] == "localHLS" else 0):
        errors.append(f"unexpected timed-picture coverage {paired}/{samples}")
    return {"screens": str(folder), "route": routes[0], "errors": errors}


def witness_runs(url, output, codec):
    runs = []
    for index in range(3):
        folder = output / f"launch-{index + 1}"
        folder.mkdir()
        runs.append(witness(url, folder / "capture.log", codec))
    return {"screens": [run["screens"] for run in runs], "routes": [run["route"] for run in runs],
            "errors": [f"launch {i}: {error}" for i, run in enumerate(runs, 1) for error in run["errors"]]}


def packets(path, stream):
    result = subprocess.check_output(["ffprobe", "-v", "error", "-select_streams", stream,
                                      "-show_entries", "packet=pts_time,duration_time", "-of", "json", path])
    return json.loads(result)["packets"]


def validate_clip(clip, case):
    info = json.loads(subprocess.check_output([
        "ffprobe", "-v", "error", "-show_entries",
        "stream=codec_type,codec_name,width,height,color_transfer:stream_disposition=forced", "-of", "json", clip,
    ]))["streams"]
    video = next(stream for stream in info if stream["codec_type"] == "video")
    tracks = [stream for stream in info if stream["codec_type"] == "subtitle"]
    if len(tracks) != 1 or tracks[0]["disposition"]["forced"]:
        raise ValueError("Use a single non-forced subtitle track")
    codec = tracks[0]["codec_name"]
    if case in ("animation", "witness"):
        allowed = ("ass",) if case == "animation" else ("ass", "hdmv_pgs_subtitle", "subrip", "webvtt")
        if (video["width"], video["height"]) != (1920, 1080) or codec not in allowed:
            raise ValueError(f"Use a 1080p fixture with one of: {', '.join(allowed)}")
    elif video["width"] < 3800 or video.get("color_transfer") != "smpte2084":
        raise ValueError("Use a UHD PQ source for the film and bitmap controls")
    pts = sorted(float(row["pts_time"]) for row in packets(clip, "v:0"))
    if (not pts or not 0 <= pts[0] <= 0.2 or not 42 <= pts[-1] <= 75
            or any(abs(b - a - STEP) > 0.002 for a, b in zip(pts, pts[1:]) if b >= 1 and a <= WINDOW)):
        raise ValueError("Use a 42–75 second 23.976 fps clip")
    if case in ("off", "animation", "witness"):
        return codec, []
    subs = packets(clip.with_suffix(".srt") if case == "sidecar" else clip, "s:0")
    return codec, [(float(row["pts_time"]), float(row["pts_time"]) + float(row["duration_time"])) for row in subs]


def evaluate(log, case, link, cues, *, bytes_sent, clip_bytes, delay=0):
    text = log.read_text()
    expected = {"dialogue": "codec=srt", "sidecar": "sidecar cues=", "animation": "codec=ass",
                "bitmap": "codec=dvdsub", "off": "off"}
    if "SYNC failed" in text or f"SYNC selected {expected[case]}" not in text or "Route.localHLS" not in text:
        raise ValueError("Expected native playback route and subtitle selection not confirmed")
    rows = []
    for line in text.splitlines():
        if line.startswith("SYNC refresh="):
            row = dict(re.findall(r"(\w+)=(\S+)", line))
            rows.append(Sample(float(row["refresh"]), float(row["frame"]), float(row["elapsed"]),
                               float(row["source"]), int(row["pixels"]), int(row["marker"])))
    if not rows or rows[0].elapsed > 1 or rows[-1].elapsed < WINDOW:
        raise ValueError("Incomplete playback window")
    if any(not all(map(math.isfinite, row)) for row in rows) or any(
            b.refresh <= a.refresh or b.elapsed < a.elapsed for a, b in zip(rows, rows[1:])):
        raise ValueError("Invalid capture timestamps")
    samples = [row for row in rows if 1 <= row.elapsed <= WINDOW]
    video = [row for row in samples if row.frame >= 0]
    if len(video) < 3 or video[0].elapsed > 1.3 or video[-1].elapsed < WINDOW - 0.3:
        raise ValueError("Missing native picture evidence")
    intervals = [b.refresh - a.refresh for a, b in zip(video, video[1:])]
    p95 = statistics.quantiles(intervals, n=100)[94]
    holds = [i for i, delta in enumerate(intervals) if delta > 0.1]
    misses = sum(abs(b.frame - a.frame - STEP) > 0.002 for a, b in zip(video, video[1:]))
    errors = []
    if case == "dialogue" and delay >= 0 and bytes_sent > clip_bytes * 1.25:
        errors.append("excess subtitle network reads")
    if len(video) < 920 or p95 > 0.051 or misses:
        errors.append("video cadence")
    if max(b.refresh - a.refresh for a, b in zip(samples, samples[1:])) > 0.1:
        errors.append("missing display samples")
    if link == "outage":
        if len(holds) != 1 or not 1 <= intervals[holds[0]] <= 30 or video[holds[0]].elapsed < 5:
            errors.append("expected one actual stall and recovery")
    elif holds:
        errors.append("unexpected stall")
    for i in holds:
        if intervals[i] < 0.5:
            continue
        held = [r for r in samples if video[i].refresh + 0.25 < r.refresh < video[i + 1].refresh - 0.1]
        if len({(r.pixels, r.marker) for r in held}) != 1:
            errors.append("subtitle changed over frozen video")
    if case == "off":
        if any(row.pixels for row in samples):
            errors.append("visible subtitle while off")
    elif case == "animation":
        if sum(row.pixels > 40 for row in video) < 24:
            errors.append("insufficient artwork beyond the marker")
        positions = [round(row.marker / 8) for row in samples]
        changes = [(a, b) for a, b in zip(positions, positions[1:]) if a != b]
        if (any(not 1 <= p <= 28 or abs(r.marker - p * 8) > 1 for p, r in zip(positions, samples))
                or abs(len(changes) + 1 - len(video)) > 2
                or any(b != a % 28 + 1 for a, b in changes)):
            errors.append("missing or out-of-order ASS pictures")
    else:
        timed = [(r.elapsed if case == "sidecar" else r.source, r.pixels) for r in samples]
        windows = [(start, end) for start, end in cues if start >= 1 and end <= WINDOW and end - start > 0.4]
        if len(windows) < 5:
            raise ValueError("Need at least five complete dialogue cues")
        for start, end in windows:
            interior = [ink for t, ink in timed if start + 0.15 < t < end - 0.15]
            if not interior or not all(interior):
                errors.append(f"missing ink at {start:.3f}")
        pauses = [(end, start) for (_, end), (start, _) in zip(cues, cues[1:])
                  if 1 < end < start - 0.4 and start < WINDOW]
        if not pauses:
            raise ValueError("Need a real pause between dialogue lines")
        for end, start in pauses:
            gap = [ink for t, ink in timed if end + 0.15 < t < start - 0.15]
            if not gap or any(gap):
                errors.append(f"missed clear at {end:.3f}")
        if PROBE["continuity"](log):
            errors.append("brief clear")
    return {"pictures": len(video), "p95_ms": round(p95 * 1000, 2),
            "discontinuities": misses, "stalls": len(holds), "longest_hold_ms": round(max(intervals) * 1000, 2),
            "errors": errors}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("clip", type=Path)
    parser.add_argument("--case", required=True, choices=("off", "dialogue", "sidecar", "bitmap", "animation", "witness"))
    parser.add_argument("--link", required=True, choices=("clean", "remote", "outage"))
    parser.add_argument("--delay", type=float, default=0, help="Embedded SRT offset in seconds")
    parser.add_argument("--tv", required=True, help="LAN IPv4 of the dedicated TV")
    args = parser.parse_args()
    if args.case == "witness" and args.link == "outage":
        parser.error("Use continuous playback for the compositor check")
    if args.delay and (args.case != "dialogue" or not -10 <= args.delay <= 10):
        parser.error("Use --delay only with dialogue, from -10 to 10 seconds")
    tv = ipaddress.IPv4Address(args.tv)
    if not tv.is_private or tv.is_loopback:
        parser.error("Use the private address of the target TV")
    device = os.environ["PLOZZ_HOME_DEVICE_ID"]
    clip = args.clip.resolve(strict=True)
    codec, cues = validate_clip(clip, args.case)
    folder = ROOT / ".build/subtitle-runs"
    folder.mkdir(parents=True, exist_ok=True)
    output = Path(tempfile.mkdtemp(dir=folder))
    print("Evidence:", output, flush=True)
    log = output / "capture.log"
    with LOCK(device, owner="subtitle-gate"):
        with tempfile.TemporaryDirectory() as tmp:
            details = Path(tmp) / "details.json"
            subprocess.run(["xcrun", "devicectl", "device", "info", "details", "--device", device,
                            "--json-output", details], stdout=subprocess.DEVNULL, check=True)
            info = json.loads(details.read_text())["result"]
        hw = info["hardwareProperties"]
        if hw["productType"] != "AppleTV6,2" or hw["reality"] != "physical":
            parser.error("Requires physical AppleTV6,2")
        with serve(str(tv), clip, args.case, args.link) as (server, url):
            if args.case == "witness":
                result = witness_runs(url, output, codec)
            else:
                capture(device, server, url, args.case, args.link, log, args.delay)
                if args.delay:
                    if f"SYNC delay={args.delay}\n" not in log.read_text():
                        raise ValueError("Subtitle offset not applied")
                    cues = [(start + args.delay, end + args.delay) for start, end in cues]
                result = evaluate(log, args.case, args.link, cues, bytes_sent=server.sent,
                                  clip_bytes=clip.stat().st_size, delay=args.delay)
    result.update(case=args.case, embedded_codec=codec, link=args.link, model=hw["productType"], os=info["deviceProperties"]["osVersionNumber"],
                  delay=args.delay, requests=server.requests, bytes_sent=server.sent, clip_bytes=clip.stat().st_size)
    print(json.dumps(result))
    (output / "result.json").write_text(json.dumps(result, indent=2) + "\n")
    return int(bool(result["errors"]))


if __name__ == "__main__":
    raise SystemExit(main())
