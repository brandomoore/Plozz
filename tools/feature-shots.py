#!/usr/bin/env python3
"""Capture a feature across isolated Plozz hosts, or reuse active probe sessions."""

import argparse
from concurrent.futures import ThreadPoolExecutor
from contextlib import ExitStack, contextmanager
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import uuid

from PIL import Image, ImageChops, ImageStat

from lib.feature_sheet import render_sheet

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location("probe", ROOT / "tools/ui-probe.py")
probe = importlib.util.module_from_spec(spec)
spec.loader.exec_module(probe)
DEVICES = {
    "tv": "Apple-TV-4K-3rd-generation-4K",
    "iphone": "iPhone-17",
    "ipad": "iPad-Pro-11-inch-M5-12GB",
    "duo": "iPhone-Duo",
}
PLATFORMS = (*DEVICES, "mac")


def routes(recipe, selected):
    result = {}
    for platform in selected:
        steps = recipe.get(platform, recipe.get("mobile") if platform in ("iphone", "ipad", "duo") else None)
        if (not isinstance(steps, list) or not 2 <= len(steps) <= 100
                or any(not isinstance(s, str) or not s.strip() or "\n" in s or "\r" in s for s in steps)
                or steps[0] not in probe.PLATFORMS[platform][2]
                or not steps[-1].startswith("focus " if platform == "tv" else "wait ")
                or "quit" in steps):
            raise ValueError(f"{platform} requires a supported fixture and a final named readiness check")
        result[platform] = steps
    return result


def bindings(items, valid):
    result = {}
    for entry in items:
        platform, _, value = entry.partition("=")
        if platform not in valid or not value or platform in result or value in result.values():
            raise ValueError(f"Expected a unique selected platform=identifier, got {entry!r}")
        result[platform] = value
    return result


def simctl(*args, timeout=60):
    return subprocess.check_output(["xcrun", "simctl", *args], text=True, timeout=timeout).strip()


def runtime_for(platform, runtimes):
    kind = "com.apple.CoreSimulator.SimDeviceType." + DEVICES[platform]
    matches = [r for r in runtimes if r["isAvailable"] and
               any(d["identifier"] == kind for d in r.get("supportedDeviceTypes", []))]
    if not matches:
        raise ValueError(f"No installed runtime supports {DEVICES[platform]}; supply an owned --device")
    runtime = max(matches, key=lambda r: tuple(map(int, r["version"].split("."))))
    return kind, runtime["identifier"]


@contextmanager
def owned(platform, runtimes, pool):
    kind, runtime = runtime_for(platform, runtimes)
    name = f"Plozz feature {platform} {uuid.uuid4().hex[:8]}"
    device = str(uuid.UUID(simctl("create", name, kind, runtime))).upper()
    probe.report(created=device, name=name)
    try:
        boot = pool.submit(simctl, "bootstatus", device, "-b", timeout=240)
        try:
            yield device, boot
        finally:
            if not boot.cancel():
                boot.result()
    finally:
        try:
            devices = json.loads(simctl("list", "devices", "-j"))["devices"]
            if any(d["udid"] == device and d["state"] != "Shutdown" for d in devices.get(runtime, [])):
                simctl("shutdown", device)
        finally:
            simctl("delete", device)


def sample(path):
    with Image.open(path, formats=["JPEG"]) as image:
        dimensions = image.size
        image.draft("L", (128, 128))
        preview = image.convert("L").resize((128, 128), Image.Resampling.BILINEAR)
    if ImageStat.Stat(preview).stddev[0] < 2:
        raise ValueError("Blank fixture capture")
    return dimensions, preview


def capture(directory, platform, steps, execute):
    started = time.monotonic()
    for command in steps:
        result = execute(command)
        if "error" in result:
            raise ValueError(result["error"])
    expected = steps[-1].split(" ", 1)[1]
    if expected not in (result.get("found"), result.get("focus"), result.get("label")):
        raise ValueError(f"{platform}: did not confirm {expected}")
    # Never publish a transient or an idle, wrong page. Require a semantic
    # check above and two matching frames, not a fixed navigation delay.
    previous = None
    for _ in range(12):
        result = execute("jpeg")
        path = Path(result["jpeg"])
        size, preview = sample(path)
        if size != (result["width"], result["height"]):
            raise ValueError(f"{platform}: inconsistent capture dimensions")
        if previous is not None:
            diff = ImageChops.difference(previous, preview)
            if ImageStat.Stat(diff).mean[0] < 0.5:
                output = directory / f"{platform}.jpg"
                shutil.copyfile(path, output)
                return {"file": output.name, "pixels": size,
                        "sha256": hashlib.sha256(output.read_bytes()).hexdigest(),
                        "capture_ms": round((time.monotonic() - started) * 1000, 1)}
        previous = preview
        time.sleep(1 / 60)
    raise ValueError(f"{platform}: frames did not settle")


def live_capture(directory, platform, steps, session, source):
    if not re.fullmatch(r"run-[a-z0-9_]+", session):
        raise ValueError("Invalid session ID")
    run = probe.RUNS / session
    if run.resolve() != run or not (run / "control.sock").is_socket() or (run / "finished").exists():
        raise ValueError(f"{platform}: no live fast session {session}")
    info = json.loads((run / "session.json").read_text())
    if (info["platform"], info["fixture"]) != (platform, steps[0]):
        raise ValueError(f"{session} does not match {platform} / {steps[0]}")
    if json.loads((run / "source.json").read_text()) != source:
        raise ValueError(f"{session} predates a source change; rebuild the fixture")

    def execute(command):
        replies = []
        probe.send(run, [command], emit=lambda **reply: replies.append(reply), live_only=True)
        if command == "jpeg" and Path(replies[0]["jpeg"]).resolve().parent != run:
            raise ValueError(f"{platform}: capture does not belong to the selected session")
        return replies[0]

    # Do not replay setup actions in a session already positioned by its owner.
    return capture(directory, platform, steps[-1:], execute)


def simulator_group(directory, targets, devices, regen, pool):
    env = os.environ.copy()
    probe.RUNS.mkdir(parents=True, exist_ok=True)
    prepared = Path(tempfile.mkdtemp(dir=probe.RUNS, prefix="run-"))
    with (prepared / "build.log").open("w") as log:
        probe.report(build=list(devices), log=str(log.name))
        probe.prepare_simulator(prepared, next(iter(devices)), list(devices.values()), regen, env, log)

    def take(key):
        fixture, *steps = targets[key]
        run = Path(tempfile.mkdtemp(dir=probe.RUNS, prefix="run-"))
        (run / "fixture").write_text(fixture)
        os.link(prepared / "bridge", run / "bridge")
        shot = {}

        def collect(execute):
            shot.update(capture(directory, key, steps, execute))

        try:
            with probe.simulator_accessibility(devices[key]), (run / "build.log").open("w") as log:
                probe.run_simulator_host(run, devices[key], key, fixture, collect, env, log, time.monotonic())
        finally:
            (run / "finished").touch()
        return key, shot

    return dict(pool.map(take, devices))


def fresh(directory, targets, supplied, regen):
    results = {}
    pending = {}
    # Boot simulators alongside Mac preparation, but never overlap project
    # writers. Join all workers before releasing a lock or retiring a device.
    with ExitStack() as stack, ThreadPoolExecutor(max_workers=2) as pool:
        if targets.keys() - supplied.keys() - {"mac"}:
            runtimes = json.loads(simctl("list", "runtimes", "available", "-j"))["runtimes"]
            for key in DEVICES:
                if key in targets and key not in supplied:
                    pending[key] = stack.enter_context(owned(key, runtimes, pool))
        if "mac" in targets:
            fixture, *steps = targets["mac"]
            shot = {}

            def collect(execute):
                shot.update(capture(directory, "mac", steps, execute))

            probe.start(argparse.Namespace(platform="mac", sim_id=None, fixture=fixture, commands=collect,
                                           xctest=False, regen=regen))
            results["mac"] = shot
            regen = False
        for cohort in (("tv",), ("iphone", "ipad", "duo")):
            devices = {}
            for key in cohort:
                if key not in targets:
                    continue
                if key in pending:
                    device, boot = pending[key]
                    boot.result()
                else:
                    device = supplied[key]
                devices[key] = probe.destination(key, device)
                stack.enter_context(probe.reserve(devices[key]))
            if devices:
                results.update(simulator_group(directory, targets, devices, regen, pool))
                regen = False
    return results


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("feature", help="Recipe key in tools/feature-shots.json")
    parser.add_argument("--only", nargs="+", choices=PLATFORMS, default=PLATFORMS)
    parser.add_argument("--regen", action="store_true")
    group = parser.add_mutually_exclusive_group()
    group.add_argument("--device", action="append", default=[], help="Use an owned, booted platform=UUID")
    group.add_argument("--live", action="append", default=[], help="Reuse a running platform=run-ID (all targets)")
    args = parser.parse_args()
    os.chdir(ROOT)
    signal.signal(signal.SIGTERM, signal.default_int_handler)
    signal.signal(signal.SIGHUP, signal.default_int_handler)
    recipes = json.loads((ROOT / "tools/feature-shots.json").read_text())
    if args.feature not in recipes:
        parser.error(f"Unknown feature. Choose: {', '.join(recipes)}")
    recipe = recipes[args.feature]
    targets = routes(recipe, args.only)
    live = bindings(args.live, targets)
    devices = bindings(args.device, targets.keys() - {"mac"})
    if live and (set(live) != set(targets) or args.regen):
        parser.error("--live requires a matching session for each selected target, without --regen")
    output = ROOT / ".build/feature-shots"
    if output.resolve() != output or probe.RUNS.resolve() != probe.RUNS:
        raise ValueError("Refusing redirected comparison storage")
    output.mkdir(parents=True, exist_ok=True)
    started = time.monotonic()
    source = probe.source_identity()
    directory = Path(tempfile.mkdtemp(dir=output, prefix="review-"))
    if live:
        with ThreadPoolExecutor(max_workers=3) as pool:
            results = dict(zip(targets, pool.map(
                lambda key: live_capture(directory, key, targets[key], live[key], source), targets)))
    else:
        results = fresh(directory, targets, devices, args.regen)
    if set(results) != set(targets) or not all(results.values()):
        raise ValueError("Not all requested captures completed")
    if probe.source_identity() != source:
        raise ValueError("Source changed during capture; not publishing a mixed comparison")
    images = {key: directory / result["file"] for key, result in results.items()}
    sheet = render_sheet(directory, recipe["title"], [("Platform comparison", images)])
    record = {"feature": args.feature, "mode": "live" if live else "fresh",
              "source": source,
              "routes": targets, "images": results, "sessions": live,
              "elapsed_seconds": round(time.monotonic() - started, 3)}
    probe.publish(directory / "manifest.json", json.dumps(record, indent=2))
    probe.report(comparison=str(sheet), seconds=record["elapsed_seconds"], images=results)


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, subprocess.SubprocessError) as error:
        sys.exit(f"feature-shots: {error}")
