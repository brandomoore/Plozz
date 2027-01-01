#!/usr/bin/env python3
"""Compare Home navigation under real catalog writes with a deterministic directory source."""

import argparse
from collections import defaultdict
import json
import math
import os
from pathlib import Path
import subprocess
import tempfile
import time

HOST = "com.thatcube.Plozz.FocusHost"
ROUTE = ["down"] + ["right"] * 4 + ["left"] * 4 + ["down", "up", "up"]


def remote(events):
    directions = ["up", "down", "left", "right"]
    inputs = events["input"]
    if any(len(events[k]) != len(ROUTE) * 5 for k in ("input", "focus", "callback")):
        raise ValueError(f"Incomplete navigation: {[(k, len(v)) for k, v in events.items()]}")
    samples = defaultdict(list)
    for expected, (received, stamp, key), (focus, start, heading), (callback, ref) in zip(
        ROUTE * 5, inputs, events["focus"], events["callback"]
    ):
        if not (received == start == ref and stamp <= received <= focus <= callback
                and key == directions.index(expected) and heading == 1 << int(key)):
            raise ValueError(f"Incorrect or unmatched {expected} at {received}")
        for name, value in (("eventFocus", focus - stamp), ("appFocus", focus - received),
                            ("eventCallback", callback - stamp)):
            samples[name].append(value * 1000)
    return inputs[0][0], inputs[-1][0], samples


def summarize(path, scanning):
    events = defaultdict(list)
    boundaries = []
    for line in path.read_text().splitlines():
        kind, stamp, fields = line.split(maxsplit=2)
        if kind == "boundary":
            boundaries.append((float(stamp), fields))
        elif kind in ("input", "focus", "callback", "load"):
            events[kind].append((float(stamp), *map(float, fields.split())))
        else:
            raise ValueError(f"Unexpected event: {line}")
    if boundaries:
        (start, ready), (end, report) = boundaries
        rows = json.loads(report)
        if ready != "ready" or [r["expanded"] for r in rows] != [0, 1] * 5:
            raise ValueError("Expected five complete Hero round trips")
        samples = {key: [r[key] for r in rows] for key in ("firstFrameMS", "focusedMS", "layoutMS", "focusMS")}
    else:
        start, end, samples = remote(events)
    loads = [(t, n) for t, n in events["load"] if start <= t <= end]
    if len(loads) < 2 or loads[0][0] - start > 1 or end - loads[-1][0] > 1:
        raise ValueError("Missing scan samples")
    if any(not 0 < b - a <= 1 or y < x for (a, x), (b, y) in zip(loads, loads[1:])):
        raise ValueError("Invalid scan progress")
    if scanning:
        last = start
        for (_, count), (b, n) in zip(loads, loads[1:]):
            if b - last > 2:
                raise ValueError("Scan stalled during navigation")
            if n > count:
                last = b
        if last == start or end - last > 2:
            raise ValueError("Scan did not advance during navigation")
    elif loads[-1][1] != 0:
        raise ValueError("Unexpected scan during idle measurement")
    rate = (loads[-1][1] - loads[0][1]) / (loads[-1][0] - loads[0][0])
    result = {"trace": str(path), "listingsPerSecond": round(rate, 2), "samples": len(next(iter(samples.values())))}
    for key, values in samples.items():
        if not all(math.isfinite(v) and v >= 0 for v in values):
            raise ValueError(f"Invalid timing for {key}")
        values.sort()
        result[key] = {f"p{p}": round(values[math.ceil(p * len(values) / 100) - 1], 2) for p in (50, 95, 99)}
    return result


def simctl(*args, **kwargs):
    return subprocess.check_output(["xcrun", "simctl", *args], timeout=90, text=True, **kwargs).strip()


def compare(sim, work):
    base = Path(".build/performance").resolve()
    base.mkdir(parents=True, exist_ok=True)
    root = Path(tempfile.mkdtemp(prefix="scan-", dir=base))
    print(root, flush=True)
    config = root / "Probe.xcconfig"
    config.write_text("SWIFT_OPTIMIZATION_LEVEL = -O\nENABLE_TESTABILITY = YES\n")
    with (root / "build.log").open("w") as log:
        subprocess.run(["tools/xcbuild.sh", "tvos", "-scheme", "PlozzHomeFixtureTests", "build"],
                       env=dict(os.environ, XCODE_XCCONFIG_FILE=str(config)), stdout=log, stderr=subprocess.STDOUT, check=True)
    simctl("install", sim, ".build/xcbuild/tvos-debug/Build/Products/Debug-appletvsimulator/PlozzFocusHost.app")
    cache = Path(simctl("get_app_container", sim, HOST, "data")) / "Library/Caches"
    for index, arm in enumerate(("idle", "scan", "scan", "idle")):
        trace = cache / f"navigation-{arm}.txt"
        trace.unlink(missing_ok=True)
        simctl("launch", sim, HOST, "--production-home-fixture", "--pinned-home", "--hero-showcase-home",
               "--cached-home-hero", "--home-performance-fixture", "--held-home-artwork",
               "--hero-showcase-latency-probe", "-PlozzHardwareTier", "legacy",
               env=dict(os.environ, SIMCTL_CHILD_PLOZZ_SCAN_ARM=arm, SIMCTL_CHILD_PLOZZ_SCAN_WORK_MS=str(work)))
        try:
            deadline = time.monotonic() + 45
            while time.monotonic() < deadline:
                if trace.exists() and trace.read_text().count("boundary ") >= 2:
                    break
                time.sleep(.25)
            else:
                raise TimeoutError(f"No complete {arm} report")
            output = root / f"{arm}-{index}.txt"
            output.write_bytes(trace.read_bytes())
            print(json.dumps(summarize(output, arm == "scan")), flush=True)
        finally:
            simctl("terminate", sim, HOST)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--work-ms", type=float, default=4, help="simulator parser work per listing (0 disables)")
    parser.add_argument("--scanning", action="store_true", help="require scan progress in saved traces")
    parser.add_argument("traces", nargs="*", type=Path)
    args = parser.parse_args()
    if args.traces:
        for trace in args.traces:
            print(json.dumps(summarize(trace, args.scanning)))
    else:
        if not os.environ.get("PLOZZ_SIM_POOL_NAME") or not os.environ.get("PLOZZ_SIM_ID"):
            parser.error("Run under tools/with-sim.py tvos -- python3 tools/scan-navigation.py")
        if not 0 <= args.work_ms <= 20:
            parser.error("Expected 0 to 20 ms per directory")
        compare(os.environ["PLOZZ_SIM_ID"], args.work_ms)
