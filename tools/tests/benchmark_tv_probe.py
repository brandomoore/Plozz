"""Opt-in 4K simulator benchmark. Each sample starts a new external client."""

import argparse
import json
import math
from pathlib import Path
import statistics
import subprocess
import time

ROOT = Path(__file__).resolve().parents[2]
LIMITS_MS = {
    "attach": 299.5, "focus": 47.7, "right": 248.9, "right until Row 0 Item 2": 132.1,
    "left until Row 0 Item 0": 263.9, "jpeg": 49.6, "tile": 15.7,
}


def trial(device):
    owner = subprocess.Popen(
        ["tools/ui-probe.py", "start", "--sim-id", device, "--fixture", "rails", "tv"],
        cwd=ROOT, stdout=subprocess.PIPE, text=True,
    )
    client = None
    samples = {key: [] for key in LIMITS_MS}

    def send(command, *, measure=True):
        started = time.perf_counter_ns()
        raw = subprocess.check_output([client, command], timeout=40)
        elapsed = (time.perf_counter_ns() - started) / 1_000_000
        result = json.loads(raw)
        if result["command"] != command:
            raise RuntimeError(f"Unexpected reply: {result}")
        if measure and command in samples:
            samples[command].append(elapsed)
        return result

    try:
        print(owner.stdout.readline().strip(), flush=True)
        ready = json.loads(owner.stdout.readline())
        if ready.get("backend") != "direct":
            raise RuntimeError("The TV benchmark requires the direct backend and jpeg-turbo")
        client = ready["client"]
        if send("attach")["focus"] != "navigation-hero":
            raise RuntimeError("Missing initial hero focus")
        send("down")
        send("focus Row 0 Item 0")
        for _ in range(5):
            for command, previous, index, presses in (
                ("focus", None, 0, 0), ("right", 0, 1, 1),
                ("right until Row 0 Item 2", 1, 2, 1), ("left until Row 0 Item 0", 2, 0, 2),
            ):
                row = send(command)
                if (row["label"] != f"Row 0 Item {index}" or row.get("presses", 0) != presses
                        or (previous is not None and row["previous"]["label"] != f"Row 0 Item {previous}")):
                    raise RuntimeError(f"Wrong focus delta: {row}")
            x, y, width, height = row["frame"]
            tile = (math.ceil(2 * (x + width)) - math.floor(2 * x),
                    math.ceil(2 * (y + height)) - math.floor(2 * y))
            for command, expected in (("jpeg", (3840, 2160)), ("tile", tile)):
                capture = send(command)
                path = Path(capture["jpeg"])
                data = path.read_bytes()
                if not data.startswith(b"\xff\xd8") or not data.endswith(b"\xff\xd9"):
                    raise RuntimeError(f"Invalid {command} capture: {capture}")
                dimensions = subprocess.check_output(
                    ["sips", "-g", "pixelWidth", "-g", "pixelHeight", path], text=True, timeout=10)
                if f"pixelWidth: {expected[0]}\n" not in dimensions or f"pixelHeight: {expected[1]}\n" not in dimensions:
                    raise RuntimeError(f"Expected {expected} for {command}: {dimensions}")
        if send("left until Row 0 Item 0", measure=False)["presses"] != 0:
            raise RuntimeError("Already-focused target received input")
    finally:
        if client and owner.poll() is None:
            subprocess.run([client, "quit"], stdout=subprocess.DEVNULL, timeout=40, check=False)
        elif not client and owner.poll() is None:
            owner.terminate()
        tail, _ = owner.communicate(timeout=60)
    if owner.returncode or not json.loads(tail.splitlines()[-1])["passed"]:
        raise RuntimeError("Incomplete session")
    print(json.dumps({"preparation_ms": ready["preparation_ms"], "samples_ms": samples}), flush=True)
    return samples


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--sim-id", required=True)
    args = parser.parse_args()
    trials = [trial(args.sim_id) for _ in range(5)]
    medians = {key: statistics.median(x for t in trials for x in t[key]) for key in LIMITS_MS}
    print(json.dumps({"median_ms": medians, "limits_ms": LIMITS_MS}))
    if any(medians[k] > limit for k, limit in LIMITS_MS.items()):
        raise SystemExit("Direct TV probe exceeded a reference median")
