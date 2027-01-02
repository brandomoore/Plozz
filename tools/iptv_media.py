"""Clocked MPEG-TS and sliding HLS for the LAN IPTV lab."""

from bisect import bisect_right
from itertools import accumulate, count
from math import ceil, isfinite
from pathlib import Path
import random
import re
import time


PROFILES = ("steady", "backlog", "bursty", "delayed", "latency", "jitter", "outage", "slow", "limited")
PACKET = 188
CLOCK = 90000
WRAP = 1 << 33


def _playlist(path):
    lines = iter(path.read_text(encoding="utf-8-sig").splitlines())
    if next(lines, "") != "#EXTM3U":
        raise ValueError("Expected an HLS playlist")
    source = None
    segments = []
    for line in lines:
        if not line or line.startswith(("#EXT-X-VERSION:", "#EXT-X-TARGETDURATION:",
                                        "#EXT-X-MEDIA-SEQUENCE:", "#EXT-X-PLAYLIST-TYPE:",
                                        "#EXT-X-INDEPENDENT-SEGMENTS", "#EXT-X-ENDLIST")):
            continue
        info = re.fullmatch(r"#EXTINF:([0-9]+(?:\.[0-9]+)?),.*", line)
        span = re.fullmatch(r"#EXT-X-BYTERANGE:([0-9]+)@([0-9]+)", next(lines, ""))
        name = next(lines, "")
        if not info or not span or not name.endswith(".ts") or Path(name).name != name:
            raise ValueError("Expected EXTINF, explicit BYTERANGE and a local .ts filename")
        if source is None:
            source = path.with_name(name)
            if source.is_symlink() or not source.is_file():
                raise ValueError("Expected a regular local TS file")
            size = source.stat().st_size
        length, offset = map(int, span.groups())
        duration = float(info[1])
        if (source.name != name or not length or length % PACKET or offset % PACKET
                or offset + length > size or not isfinite(duration) or not 0 < duration < WRAP / CLOCK):
            raise ValueError("Invalid single-file TS range or duration")
        segments.append((duration, offset, length))
    if not segments:
        raise ValueError("Empty playlist")
    return source, segments


def _packets(data):
    for i in range(0, len(data), PACKET):
        flags = data[i + 3]
        adaptation = data[i + 4] + 1 if flags & 32 else 0
        if data[i] != 71 or not flags & 48 or adaptation > 184:
            raise ValueError("Malformed MPEG-TS packet")
        yield i, flags, adaptation


def _chunks(data, duration):
    """Keep tables with the first PCR and send each PCR group at its media time."""
    first = None
    start = stamp = 0
    for i, _, adaptation in _packets(data):
        if adaptation >= 8 and data[i + 5] & 16:
            pcr = int.from_bytes(data[i + 6:i + 11], "big") >> 7
            if first is None:
                first = pcr
                continue
            yield stamp, start, i
            elapsed = (pcr - first) % WRAP / CLOCK
            if elapsed < stamp or elapsed > duration + 0.1:
                raise ValueError("PCR does not match segment timing")
            start, stamp = i, min(duration, elapsed)
    if first is None:
        raise ValueError("TS segment has no PCR")
    yield stamp, start, len(data)


def _continuous(data, shift, counters):
    """Raw TS has no HLS discontinuity tag. Carry PID counters and clocks over loops."""
    for i, flags, adaptation in _packets(data):
        pid = (data[i + 1] & 31) << 8 | data[i + 2]
        if pid in counters:
            data[i + 3] = flags & 240 | (counters[pid] + bool(flags & 16)) % 16
        counters[pid] = data[i + 3] & 15
        if not shift:
            continue
        if adaptation >= 8 and data[i + 5] & 16:
            pcr = int.from_bytes(data[i + 6:i + 11], "big")
            data[i + 6:i + 11] = ((pcr + (shift << 7)) % (1 << 40)).to_bytes(5, "big")
        pes = i + 4 + adaptation
        if (not flags & 16 or not data[i + 1] & 64 or pes + 9 > i + PACKET
                or data[pes:pes + 3] != b"\0\0\1"):
            continue
        timing = data[pes + 7] >> 6
        for j in range(pes + 9, pes + 9 + 5 * (timing - 1), 5):
            if j + 5 > i + PACKET:
                raise ValueError("Split PES timestamps are not supported")
            a, b, c, d, e = data[j:j + 5]
            pts = ((a & 14) << 29 | b << 22 | (c & 254) << 14 | d << 7 | e >> 1)
            pts = (pts + shift) % WRAP
            data[j:j + 5] = bytes((a & 241 | pts >> 29 & 14, pts >> 22 & 255,
                                   pts >> 14 & 254 | 1, pts >> 7 & 255, (pts & 127) << 1 | 1))


class Media:
    def __init__(self, path: Path, profile: str):
        if profile not in PROFILES:
            raise ValueError(f"Unknown delivery profile: {profile}")
        self.profile = profile
        self.source, self.segments = _playlist(path)
        self.ends = list(accumulate(s[0] for s in self.segments))
        self.period = self.ends[-1]
        # EXTINF follows video. Allow for AAC encoder priming and trailing padding.
        self.raw_period = self.period + 0.05
        self.target = ceil(max(s[0] for s in self.segments))
        self.window = 12 if profile == "backlog" else 6
        cycles, remainder = divmod(self.window, len(self.segments))
        self.prefill = cycles * self.period + (self.ends[remainder - 1] if remainder else 0)
        with self.source.open("rb") as stream:
            self.groups = []
            for duration, offset, length in self.segments:
                stream.seek(offset)
                self.groups.append(list(_chunks(stream.read(length), duration)))
        self.started = time.monotonic()

    def _index(self):
        elapsed = time.monotonic() - self.started
        cycles, phase = divmod(self.prefill + elapsed + 1e-9, self.period)
        n = len(self.segments)
        first = int(cycles) * n + bisect_right(self.ends, phase) - self.window
        lines = ["#EXTM3U", "#EXT-X-VERSION:3", f"#EXT-X-TARGETDURATION:{self.target}",
                 f"#EXT-X-MEDIA-SEQUENCE:{first}", f"#EXT-X-DISCONTINUITY-SEQUENCE:{first // n}"]
        for seq in range(first, first + self.window):
            if seq != first and seq % n == 0:
                lines.append("#EXT-X-DISCONTINUITY")
            lines.extend((f"#EXTINF:{self.segments[seq % n][0]:.6f},", f"{seq}.ts"))
        return ("\n".join(lines) + "\n").encode()

    def _wait(self, origin, stamp, rng):
        if self.profile in ("bursty", "delayed"):
            stamp = 2 * (stamp // 2) + (2 if self.profile == "delayed" else 0)
        elif self.profile == "backlog":
            stamp -= 6
        elif self.profile == "slow":
            stamp /= 0.7
        elif self.profile == "jitter":
            stamp += rng.uniform(0, 0.4)
        delay = origin + stamp - time.monotonic()
        if delay > 0:
            time.sleep(delay)
        if self.profile == "outage":
            phase = (time.monotonic() - self.started) % 30
            if phase >= 20:
                time.sleep(30 - phase)

    def serve(self, handler, path: str):
        raw = re.fullmatch(r"/raw/[0-9]+\.ts", path)
        hls = re.fullmatch(r"/hls/[0-9]+/(index\.m3u8|([0-9]{1,18})\.ts)", path)
        if not raw and not hls:
            handler.send_error(404)
            return
        if self.profile == "latency":
            time.sleep(1.5)
        index = hls and hls[1] == "index.m3u8"
        seq = int(hls[2]) if hls and not index else 0
        n = len(self.segments)
        handler.send_response(200)
        handler.send_header("Cache-Control", "no-store")
        if index:
            body = self._index()
            handler.send_header("Content-Type", "application/vnd.apple.mpegurl")
            handler.send_header("Content-Length", str(len(body)))
            handler.end_headers()
            handler.wfile.write(body)
            return
        handler.send_header("Content-Type", "video/mp2t")
        if raw:
            handler.close_connection = True
            handler.send_header("Connection", "close")
        else:
            handler.send_header("Content-Length", str(self.segments[seq % n][2]))
        handler.end_headers()
        origin = time.monotonic()
        rng = random.Random(seq)
        counters = {}
        with self.source.open("rb") as stream:
            for number in count() if raw else (seq,):
                cycle, i = divmod(number, n)
                duration, offset, length = self.segments[i]
                stream.seek(offset)
                data = bytearray(stream.read(length))
                if len(data) != length:
                    raise OSError("TS file truncated during delivery")
                if raw:
                    _continuous(data, round(cycle * self.raw_period * CLOCK), counters)
                    base = cycle * self.raw_period + (self.ends[i - 1] if i else 0)
                elif self.profile != "slow":
                    if self.profile == "bursty":
                        time.sleep(2 - (origin - self.started) % 2)
                    else:
                        self._wait(origin, 0, rng)
                    handler.wfile.write(data)
                    return
                else:
                    base = 0
                for stamp, start, end in self.groups[i]:
                    if not raw and end == length:
                        stamp = duration
                    self._wait(origin, base + stamp, rng)
                    handler.wfile.write(memoryview(data)[start:end])
