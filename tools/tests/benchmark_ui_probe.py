"""Opt-in fixture benchmark. Measure one-shot clients or a persistent automation pipe."""

import argparse
import json
import math
from pathlib import Path
import select
import statistics
import subprocess
import time

ROOT = Path(__file__).resolve().parents[2]
TV_LIMITS = {
    "attach": 299.5, "focus": 47.7, "right": 248.9, "right until Row 0 Item 2": 132.1,
    "left until Row 0 Item 0": 263.9, "jpeg": 49.6, "tile": 15.7,
}
CONTROL_LIMITS = {"attach": 299.5, "read": 47.7, "toggle": 132.1, "jpeg": 49.6, "tile": 15.7}


def validate_image(capture, expected):
    path = Path(capture["jpeg"])
    data = path.read_bytes()
    if not data.startswith(b"\xff\xd8") or not data.endswith(b"\xff\xd9"):
        raise RuntimeError(f"Invalid JPEG: {capture}")
    dimensions = subprocess.check_output(
        ["sips", "-g", "pixelWidth", "-g", "pixelHeight", path], text=True, timeout=10)
    if f"pixelWidth: {expected[0]}\n" not in dimensions or f"pixelHeight: {expected[1]}\n" not in dimensions:
        raise RuntimeError(f"Expected {expected}: {dimensions}")


def exercise_tv(send):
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
        validate_image(send("jpeg"), (3840, 2160))
        validate_image(send("tile"), tile)
    if send("left until Row 0 Item 0", measure=False)["presses"] != 0:
        raise RuntimeError("Already-focused target received input")


def exercise_controls(send, platform):
    mac = platform == "mac"
    name = "gradient-backgrounds" if mac else "Gradient Backgrounds"
    initial = send("attach")
    if mac:
        if initial.get("identifier") != name:
            raise RuntimeError(f"Unexpected offscreen control: {initial}")
    else:
        if initial.get("found") != "settings-category-appearance":
            raise RuntimeError(f"Unexpected initial page: {initial}")
        send("tap settings-category-appearance")
        send("wait appearance-cards")
    previous = send(f"read {name}", measure=False)["value"]
    for _ in range(5):
        change = send(f"toggle {name}", metric="toggle")
        observed = send(f"read {name}", metric="read")
        if (change["previous"] != previous or observed["value"] != change["value"]
                or {previous, observed["value"]} != {"0", "1"}):
            raise RuntimeError(f"Unverified control change: {change} {observed}")
        previous = observed["value"]
        full = send("jpeg")
        tile = send(f"tile {name}", metric="tile")
        if not (0 < tile["width"] <= full["width"] and 0 < tile["height"] < full["height"]):
            raise RuntimeError("Control capture must be smaller than the full image")
        for image in (full, tile):
            validate_image(image, (image["width"], image["height"]))


def trial(platform, device, limits, stream):
    command = ["tools/ui-probe.py", "start"]
    if device:
        command.extend(["--sim-id", device])
    if platform == "tv":
        command.extend(["--fixture", "rails"])
    owner = subprocess.Popen([*command, platform], cwd=ROOT, stdout=subprocess.PIPE, text=True)
    client = None
    pipe = None
    samples = {key: [] for key in limits}

    def send(command, *, measure=True, metric=None):
        nonlocal pipe
        started = time.perf_counter_ns()
        if stream:
            if pipe is None:
                pipe = subprocess.Popen([client, "--stream"], stdin=subprocess.PIPE, stdout=subprocess.PIPE)
            pipe.stdin.write(command.encode() + b"\n")
            pipe.stdin.flush()
            if not select.select([pipe.stdout], [], [], 40)[0]:
                raise RuntimeError("No response; do not replay input")
            raw = pipe.stdout.readline()
        else:
            raw = subprocess.check_output([client, command], timeout=40)
        elapsed = (time.perf_counter_ns() - started) / 1_000_000
        result = json.loads(raw)
        if "error" in result:
            raise RuntimeError(f"{command}: {result['error']}")
        if result.get("command") != command:
            raise RuntimeError(f"Unexpected reply: {result}")
        if measure and (metric or command) in samples:
            samples[metric or command].append(elapsed)
        return result

    try:
        print(owner.stdout.readline().strip(), flush=True)
        ready = json.loads(owner.stdout.readline())
        if ready.get("backend") != ("offscreen" if platform == "mac" else "direct"):
            raise RuntimeError("The benchmark requires the fast client (simulators require jpeg-turbo)")
        client = ready["client"]
        if platform == "tv":
            exercise_tv(send)
        else:
            exercise_controls(send, platform)
    finally:
        if pipe:
            pipe.stdin.close()
            pipe.wait(timeout=40)
        if client and owner.poll() is None and (Path(client).parent / "control.sock").is_socket():
            subprocess.run([client, "quit"], stdout=subprocess.DEVNULL, timeout=40, check=False)
        elif not client and owner.poll() is None:
            owner.terminate()
        tail, _ = owner.communicate(timeout=60)
    if owner.returncode or not json.loads(tail.splitlines()[-1])["passed"]:
        raise RuntimeError("Incomplete session")
    print(json.dumps({"preparation_ms": ready["preparation_ms"], "samples_ms": samples}), flush=True)
    return samples


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("platform", nargs="?", default="tv", choices=("tv", "iphone", "ipad", "mac"))
    parser.add_argument("--sim-id")
    parser.add_argument("--stream", action="store_true", help="Keep one client per session, including startup in attach")
    args = parser.parse_args()
    if bool(args.sim_id) == (args.platform == "mac"):
        parser.error("--sim-id is required except on Mac")
    limits = TV_LIMITS if args.platform == "tv" else CONTROL_LIMITS
    trials = [trial(args.platform, args.sim_id, limits, args.stream) for _ in range(5)]
    medians = {key: statistics.median(x for t in trials for x in t[key]) for key in limits}
    print(json.dumps({"platform": args.platform, "stream": args.stream, "median_ms": medians, "limits_ms": limits}))
    if any(medians[k] > limit for k, limit in limits.items()):
        raise SystemExit("UI probe exceeded a reference median")


if __name__ == "__main__":
    main()
