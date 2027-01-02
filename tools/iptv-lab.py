#!/usr/bin/env python3
"""Opt-in IPTV test provider. No upstream traffic: public playlists point directly at broadcasters."""

import argparse
import hashlib
import ipaddress
import json
from datetime import datetime, timedelta, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import tempfile
import threading
import time
from urllib.parse import parse_qs, urlsplit

from iptv_media import Media, PROFILES


ROOT = Path(__file__).resolve().parents[1]
FIXTURE = ROOT / "Tests/SubtitlePresentationSupport/Fixtures/live-continuity-ts.m3u8"
PUBLIC = (
    ("ABC News Live", "https://abcnews-livestreams.akamaized.net/out/v1/42a9b78d0a1f4b6599bbdfb1ae512bc4/abcn-live-01-cmaf-manifest/abcn-live-01-index.m3u8"),
    ("Arirang TV Korea", "https://amdlive-ch04-ctnd-com.akamaized.net/arirang_4ch/smil:arirang_4ch.smil/playlist.m3u8"),
    ("France 24 English", "https://france24.lls.pbs.org/index.m3u8"),
)


def local_address(value):
    address = ipaddress.IPv4Address(value)
    if not any(address in ipaddress.ip_network(net) for net in
               ("127.0.0.0/8", "10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16")):
        raise argparse.ArgumentTypeError("Use loopback or a specific private LAN IPv4 address")
    return str(address)


def category(i):
    return (i - 1) // 100 + 1


def playlist(base, channels, logos):
    yield f'#EXTM3U x-tvg-url="{base}/guide.xml"\n'
    for i in channels:
        logo = f' tvg-logo="{base}/logo/{i}.png"' if logos else ""
        yield (f'#EXTINF:-1 tvg-id="lab-{i}" tvg-chno="{i}" group-title="Lab {category(i):02}"'
               f'{logo},Lab {i:05}\n')
        yield f"{base}/raw/{i}.ts\n" if i % 2 else f"{base}/hls/{i}/index.m3u8\n"


def guide(channels, days, start):
    yield '<?xml version="1.0" encoding="UTF-8"?>\n<tv>\n'
    for i in channels:
        yield f'<channel id="lab-{i}"><display-name>Lab {i:05}</display-name></channel>\n'
    times = [(start + timedelta(hours=h)).strftime("%Y%m%d%H%M%S +0000") for h in range(0, days * 24 + 1, 2)]
    for i in channels:
        if i % 10 == 0:
            continue
        for slot, (begin, end) in enumerate(zip(times, times[1:])):
            yield (f'<programme start="{begin}" stop="{end}" channel="lab-{i}">'
                   f'<title>Lab {i:05} / {slot}</title></programme>\n')
    yield "</tv>\n"


class Lab(ThreadingHTTPServer):
    quiet = False

    def __init__(self, address, media, profile, count, days, logo=None):
        super().__init__(address, Handler)
        self.base = "http://%s:%d" % self.server_address
        self.media = media
        self.profile = profile
        self.channels = range(1, count + 1)
        self.days = days
        self.logo = logo
        self.start = datetime.now(timezone.utc).replace(minute=0, second=0, microsecond=0)
        self.lock = threading.Lock()
        self.streaming = False
        self.raw_active = False
        self.hls_channel = None
        self.hls_until = 0

    def admit(self, channel, raw):
        with self.lock:
            now = time.monotonic()
            if not self.streaming:
                self.media.started = now
                self.streaming = True
            if self.profile != "limited":
                return True
            if self.raw_active or (now < self.hls_until and (raw or self.hls_channel != channel)):
                return False
            if raw:
                self.raw_active = True
            else:
                # Segment GETs are parallel requests for one channel, not separate viewers.
                self.hls_channel = channel
                self.hls_until = now + 8
            return True


class Handler(BaseHTTPRequestHandler):
    def log_request(self, code="-", size="-"):
        if not self.server.quiet or str(code) != "200":
            self.log_message("%s %s", self.path.partition("?")[0], code)

    def reply(self, mime, data):
        self.send_response(200)
        self.send_header("Content-Type", mime)
        self.send_header("Cache-Control", "no-store")
        if isinstance(data, bytes):
            self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        if isinstance(data, bytes):
            self.wfile.write(data)
        else:
            chunk = bytearray()
            for line in data:
                chunk.extend(line.encode())
                if len(chunk) >= 65536:
                    self.wfile.write(chunk)
                    chunk.clear()
            self.wfile.write(chunk)

    def api(self, action):
        lab = self.server
        if not action:
            result = {"user_info": {"auth": 1, "status": "Active", "allowed_output_formats": ["ts", "m3u8"]},
                      "server_info": {"timezone": "UTC"}}
        elif action == "get_live_categories":
            result = [{"category_id": str(i), "category_name": f"Lab {i:02}"}
                      for i in range(1, category(len(lab.channels)) + 1)]
        elif action == "get_live_streams":
            result = [{"stream_id": i, "num": i, "name": f"Lab {i:05}", "stream_type": "live",
                       "epg_channel_id": f"lab-{i}", "category_id": str(category(i)),
                       "stream_icon": f"{lab.base}/logo/{i}.png" if lab.logo else ""}
                      for i in lab.channels]
        elif action in ("get_vod_categories", "get_series_categories", "get_vod_streams", "get_series"):
            result = []
        else:
            return self.send_error(404)
        self.reply("application/json", json.dumps(result).encode())

    def do_GET(self):
        try:
            self.route()
        except (BrokenPipeError, ConnectionResetError):
            # Channel changes cancel in-flight responses.
            self.close_connection = True

    def route(self):
        lab = self.server
        url = urlsplit(self.path)
        path = url.path
        if lab.media is None:
            if path != "/public.m3u":
                return self.send_error(404)
            entries = "".join(f"#EXTINF:-1 tvg-chno=\"{i}\",{name}\n{link}\n"
                              for i, (name, link) in enumerate(PUBLIC, 1))
            return self.reply("audio/x-mpegurl", ("#EXTM3U\n" + entries).encode())
        if path == "/playlist.m3u":
            return self.reply("audio/x-mpegurl", playlist(lab.base, lab.channels, lab.logo))
        if path in ("/player_api.php", "/xmltv.php"):
            query = parse_qs(url.query)
            if query.get("username") != ["lab"] or query.get("password") != ["lab"]:
                return self.send_error(401)
            if path == "/player_api.php":
                return self.api(query.get("action", [""])[0])
        if path in ("/guide.xml", "/xmltv.php"):
            return self.reply("application/xml", guide(lab.channels, lab.days, lab.start))
        logo = re.fullmatch(r"/logo/([0-9]{1,5})\.png", path)
        if logo and lab.logo and int(logo[1]) in lab.channels:
            return self.reply("image/png", lab.logo)
        live = re.fullmatch(r"/live/lab/lab/([0-9]{1,5})\.(ts|m3u8)", path)
        if live and int(live[1]) in lab.channels:
            if live[2] == "m3u8":
                self.send_response(302)
                self.send_header("Location", f"{lab.base}/hls/{live[1]}/index.m3u8")
                self.end_headers()
                return
            path = f"/raw/{live[1]}.ts"
        stream = re.fullmatch(r"/(?:raw/([0-9]{1,5})\.ts|hls/([0-9]{1,5})/[^/]+)", path)
        if not stream or int(stream[1] or stream[2]) not in lab.channels:
            return self.send_error(404)
        raw = bool(stream[1])
        if not lab.admit(int(stream[1] or stream[2]), raw):
            return self.send_error(429, "Channel limit reached")
        try:
            lab.media.serve(self, path)
        finally:
            if raw and lab.profile == "limited":
                with lab.lock:
                    lab.raw_active = False


def fingerprint(lab):
    digest = hashlib.sha256()
    if lab.media is None:
        digest.update(json.dumps(PUBLIC).encode())
    else:
        digest.update(json.dumps(lab.media.segments).encode())
        with lab.media.source.open("rb") as source:
            for chunk in iter(lambda: source.read(1024 * 1024), b""):
                digest.update(chunk)
        if lab.logo:
            digest.update(lab.logo)
    return digest.hexdigest()


def benchmark(lab, args, log):
    with args.xctestrun.open("rb") as source:
        plan = plistlib.load(source)
    env = plan["PlozzFocusTests"].setdefault("EnvironmentVariables", {})
    env.update(PLOZZ_IPTV_LAB_URL=lab.base, PLOZZ_IPTV_LAB_PUBLIC=str(int(args.public)),
               PLOZZ_TUNE_PAIRS=str(args.pairs), PLOZZ_TUNE_PREVIEWS=str(int(args.preview)),
               PLOZZ_IPTV_LAB_SECONDS=str(args.seconds), PLOZZ_IPTV_LAB_CHANNELS=str(args.channels))
    # __TESTROOT__ in the plan is relative to the xctestrun file.
    with tempfile.NamedTemporaryFile(dir=args.xctestrun.parent, suffix=".xctestrun") as run:
        plistlib.dump(plan, run)
        run.flush()
        worker = threading.Thread(target=lab.serve_forever)
        worker.start()
        try:
            command = ["python3", str(ROOT / "tools/lib/physical-device-lock.py"), args.device, "--",
                       "xcodebuild", "test-without-building", "-xctestrun", run.name,
                       "-destination", f"platform=tvOS,id={args.device}", "-parallel-testing-enabled", "NO",
                       "-only-testing:PlozzFocusTests/LiveTuneTimingHostedTests/testIPTVLab",
                       "-collect-test-diagnostics", "never"]
            device = hashlib.sha256(args.device.encode()).hexdigest()[:16]
            print(f"IPTV_LAB profile={'public' if args.public else args.profile} pairs={args.pairs} "
                  f"seconds={args.seconds} preview={int(args.preview)} channels={3 if args.public else args.channels} "
                  f"days={0 if args.public else args.days} source={fingerprint(lab)} device={device}", file=log, flush=True)
            seen = 0
            guide_passed = False
            with subprocess.Popen(command, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                  text=True, errors="replace") as process:
                for line in process.stdout:
                    if line.startswith("LIVE_TUNE "):
                        seen += 1
                    if line.strip() == "GUIDE_TRAVEL PASS":
                        guide_passed = True
                    print(line, end="", file=log, flush=True)
                    if log is not sys.stdout and line.startswith(("LIVE_TUNE ", "GUIDE_TRAVEL FAIL", "IPTV_GUIDE ", "GUIDE_TRAVEL PASS")):
                        print(line, end="", flush=True)
                if process.wait():
                    raise SystemExit(process.returncode)
            if seen != args.pairs * (3 if args.public else 2) or not guide_passed:
                raise SystemExit(f"Incomplete IPTV run: {seen} tune records, guide passed={guide_passed}")
        finally:
            lab.shutdown()
            worker.join()


def main(argv=None, benchmark_only=False):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bind", type=local_address, required=benchmark_only, default="127.0.0.1")
    parser.add_argument("--port", type=int, default=0 if benchmark_only else 8684)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--public", action="store_true", help="Only serve the external broadcaster playlist")
    mode.add_argument("--media", type=Path, help="Local single-file MPEG-TS HLS playlist")
    parser.add_argument("--profile", choices=PROFILES, default="steady")
    parser.add_argument("--channels", type=int, default=500)
    parser.add_argument("--days", type=int, choices=range(1, 8), default=7)
    parser.add_argument("--logo", type=Path, help="Local PNG served at distinct channel URLs")
    parser.add_argument("--xctestrun", type=Path, help="Run the PlozzFocusTests device plan, then exit")
    parser.add_argument("--device", required=benchmark_only, help="Apple TV hardware UDID for the device plan")
    parser.add_argument("--pairs", type=int, default=5 if benchmark_only else 1)
    parser.add_argument("--seconds", type=int, default=12)
    parser.add_argument("--preview", action="store_true")
    if benchmark_only:
        parser.add_argument("--baseline", type=Path, help="Compare against this completed IPTV log")
    args = parser.parse_args(argv)
    if args.device and (args.bind.startswith("127.") or not re.fullmatch(r"[0-9a-fA-F]{40}|[0-9a-fA-F]{8}-[0-9a-fA-F]{16}", args.device)):
        parser.error("Device runs require a hardware UDID and --bind LAN_IP")
    if not benchmark_only and bool(args.device) != bool(args.xctestrun):
        parser.error("Supply a device plan and device together")
    if not 1 <= args.pairs <= 30 or not 12 <= args.seconds <= 3600:
        parser.error("Expected 1–30 pairs and 12–3600 seconds per channel")
    if not args.device and (args.preview or args.pairs != 1 or args.seconds != 12):
        parser.error("Tune controls require a device run")
    if not 2 <= args.channels <= 20000 or not 0 <= args.port <= 65535:
        parser.error("Expected 2–20000 channels and port 0–65535")
    if args.public and (args.profile != "steady" or args.logo or args.channels != 500 or args.days != 7):
        parser.error("Public channels cannot be shaped or used for synthetic guide load")
    logo = args.logo.read_bytes() if args.logo else None
    if logo is not None and (not logo.startswith(b"\x89PNG\r\n\x1a\n") or len(logo) > 1024 * 1024):
        parser.error("Expected a PNG up to 1 MiB")
    media = None if args.public else Media(args.media or FIXTURE, args.profile)
    if benchmark_only and not args.xctestrun:
        build = subprocess.run([ROOT / "tools/xcbuild.sh", "tvos", "--iptv-lab"])
        if build.returncode:
            return build.returncode
        products = ROOT / ".build/xcbuild/tvos-iptv-debug/Build/Products"
        plans = list(products.glob("PlozzFocusTests_appletvos[0-9]*.xctestrun"))
        if len(plans) != 1:
            parser.error("Expected one physical PlozzFocusTests plan; specify --xctestrun")
        args.xctestrun = plans[0]
    with Lab((args.bind, args.port), media, args.profile, args.channels, args.days, logo) as lab:
        if benchmark_only:
            lab.quiet = True
            folder = ROOT / ".build/performance/iptv"
            folder.mkdir(parents=True, exist_ok=True)
            with tempfile.NamedTemporaryFile(mode="w", dir=folder, suffix=".log", delete=False) as log:
                print(f"IPTV evidence: {log.name}", flush=True)
                benchmark(lab, args, log)
            if args.baseline:
                return subprocess.call([sys.executable, ROOT / "tools/iptv-compare.py", args.baseline, log.name])
            return 0
        print(lab.base + ("/public.m3u" if args.public else "/playlist.m3u"), flush=True)
        if args.device:
            return benchmark(lab, args, sys.stdout)
        try:
            lab.serve_forever()
        except KeyboardInterrupt:
            pass


if __name__ == "__main__":
    sys.exit(main())
