#!/usr/bin/env python3
"""Capture a feature across isolated Plozz hosts, or reuse active probe sessions."""

import argparse
from concurrent.futures import ThreadPoolExecutor, wait
from contextlib import ExitStack, contextmanager
import fcntl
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
from lib.feature_video import record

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
                or any(not isinstance(s, str) or not s.strip() or s != s.strip() or len(s.encode()) > 4096
                       or any(c in s for c in "\n\r\0") for s in steps)
                or not probe.supported_fixture(platform, steps[0])
                or not steps[-1].startswith(("focus ", "wait ") if platform == "tv" else "wait ")
                or "quit" in steps):
            raise ValueError(f"{platform} requires a supported fixture and a final named readiness check")
        result[platform] = steps
    return result


def resolve_routes(feature, recipes, selected, inline, view):
    if inline:
        recipe = {"title": feature}
        for platform, *steps in inline:
            if platform not in (*PLATFORMS, "mobile") or platform in recipe:
                raise ValueError(f"Expected a unique platform or mobile, got {platform!r}")
            recipe[platform] = steps
    elif view:
        fixture = f"view.{feature}"
        recipe = {"title": feature, **dict.fromkeys(("tv", "mobile", "mac"), [fixture, f"wait {fixture}"])}
    elif feature in recipes:
        recipe = recipes[feature]
    else:
        raise ValueError(f"Choose {', '.join(recipes)}, --view or --route")
    available = [p for p in PLATFORMS if p in recipe or (p in ("iphone", "ipad", "duo") and "mobile" in recipe)]
    if not available:
        raise ValueError("No capture routes")
    return recipe["title"], routes(recipe, selected or available)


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


def _use_sim_pool():
    setting = os.environ.get("PLOZZ_SIM_POOL")
    if setting == "0":
        return False
    if not setting and (os.environ.get("CI") == "true" or os.environ.get("GITHUB_ACTIONS") == "true"):
        return False
    return True


@contextmanager
def owned(platform, runtimes, pool):
    kind, runtime = runtime_for(platform, runtimes)
    if not _use_sim_pool():
        name = f"Plozz feature {platform} {uuid.uuid4().hex[:8]}"
        device = str(uuid.UUID(simctl("create", name, kind, runtime))).upper()
        probe.report(created=device, name=name)
        try:
            boot = pool.submit(simctl, "bootstatus", device, "-b", timeout=240)
            try:
                yield device, boot
            finally:
                if not boot.cancel():
                    # The consumer checks the result. Don't mask an earlier capture
                    # error with a secondary boot failure during teardown.
                    wait([boot])
        finally:
            try:
                devices = json.loads(simctl("list", "devices", "-j"))["devices"]
                if any(d["udid"] == device and d["state"] != "Shutdown" for d in devices.get(runtime, [])):
                    simctl("shutdown", device)
            finally:
                simctl("delete", device)
        return

    pool_dir = Path(os.environ.get("PLOZZ_SIM_POOL_DIR") or (Path.home() / ".local/state/plozz-sim-pool"))
    if pool_dir.is_symlink():
        raise ValueError("Refusing redirected simulator pool")
    pool_dir.mkdir(parents=True, exist_ok=True)
    lock_path = pool_dir / f"{platform}-0.lock"
    if lock_path.is_symlink():
        raise ValueError("Refusing redirected simulator pool lock")
    pool_name = f"Plozz-Pool-{platform}-0"
    host_bundle = probe.TV_HOST if platform == "tv" else probe.MOBILE_HOST
    with lock_path.open("a") as lock_fh:
        try:
            fcntl.flock(lock_fh.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            print(f"Waiting for warm {platform} simulator pool lock...", file=sys.stderr, flush=True)
            fcntl.flock(lock_fh.fileno(), fcntl.LOCK_EX)
        devices = json.loads(simctl("list", "devices", "-j"))["devices"]
        existing = next(
            (
                d["udid"]
                for d in devices.get(runtime, [])
                if d.get("isAvailable") and d.get("name") == pool_name and d.get("deviceTypeIdentifier") == kind
            ),
            None,
        )
        if existing:
            device = str(uuid.UUID(existing)).upper()
            probe.report(reused=device, name=pool_name)
        else:
            device = str(uuid.UUID(simctl("create", pool_name, kind, runtime))).upper()
            probe.report(created=device, name=pool_name)
        boot = pool.submit(simctl, "bootstatus", device, "-b", timeout=240)
        try:
            yield device, boot
        finally:
            if not boot.cancel():
                wait([boot])
            subprocess.run(
                ["xcrun", "simctl", "terminate", device, host_bundle],
                capture_output=True,
                timeout=15,
                check=False,
            )


def sample(path):
    with Image.open(path, formats=["JPEG"]) as image:
        dimensions = image.size
        image.draft("L", (128, 128))
        reduced = image.convert("L")
        low, high = reduced.getextrema()
        if high - low < 8:
            raise ValueError("Blank fixture capture")
        preview = reduced.resize((128, 128), Image.Resampling.BILINEAR)
    return dimensions, preview


def capture(directory, platform, steps, execute, video_run=None):
    started = time.monotonic()

    def checked(command):
        result = execute(command)
        if "error" in result:
            raise ValueError(result["error"])
        return result

    clip = {}
    if video_run is not None:
        clip["video"] = record(directory / f"{platform}.mp4", checked, steps, video_run)
        steps = steps[-1:]
    for command in steps:
        result = checked(command)
    expected = steps[-1].split(" ", 1)[1]
    if expected not in (result.get("found"), result.get("focus"), result.get("label")):
        raise ValueError(f"{platform}: did not confirm {expected}")
    # Never publish a transient or an idle, wrong page. Require a semantic
    # check above and two matching frames, not a fixed navigation delay.
    previous = None
    for _ in range(12):
        result = checked("jpeg")
        path = Path(result["jpeg"])
        size, preview = sample(path)
        if size != (result["width"], result["height"]):
            raise ValueError(f"{platform}: inconsistent capture dimensions")
        if previous is not None:
            diff = ImageChops.difference(previous, preview)
            if ImageStat.Stat(diff).mean[0] < 0.5 and diff.getextrema()[1] < 16:
                output = directory / f"{platform}.jpg"
                shutil.copyfile(path, output)
                return {"file": output.name, "pixels": size, **clip,
                        "sha256": hashlib.sha256(output.read_bytes()).hexdigest(),
                        "capture_ms": round((time.monotonic() - started) * 1000, 1)}
        previous = preview
        time.sleep(1 / 60)
    raise ValueError(f"{platform}: frames did not settle")


def live_capture(directory, platform, steps, session, source, video=False):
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
    return capture(directory, platform, steps[-1:], execute, run if video else None)


def simulator_group(directory, targets, devices, regen, pool, video):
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

        def collect(execute, session):
            shot.update(capture(directory, key, steps, execute, session if video else None))

        try:
            with probe.simulator_accessibility(devices[key]), (run / "build.log").open("w") as log:
                probe.run_simulator_host(run, devices[key], key, fixture, collect, env, log, time.monotonic())
        finally:
            (run / "finished").touch()
        return key, shot

    jobs = [pool.submit(take, key) for key in devices]
    wait(jobs)
    return dict(job.result() for job in jobs)


def needs_xctest(platform, steps):
    # The legacy simulator digitizer can target the inactive Duo panel.
    return platform in ("iphone", "ipad", "duo") and any(
        s.startswith("swipe ") or (platform == "duo" and s.startswith(("tap ", "toggle "))) for s in steps)


def fresh(directory, targets, supplied, regen, video):
    results = {}
    runtimes = []
    if targets.keys() - supplied.keys() - {"mac"}:
        runtimes = json.loads(simctl("list", "runtimes", "available", "-j"))["runtimes"]

    def test_host(key, device):
        fixture, *steps = targets[key]
        shot = {}

        def collect(execute, session):
            shot.update(capture(directory, key, steps, execute, session if video else None))

        probe.start(argparse.Namespace(platform=key, sim_id=device, fixture=fixture, commands=collect,
                                       xctest=key != "mac", regen=regen))
        results[key] = shot

    # Each XCTest run owns a build lane. Retire its simulator before the next
    # build, but keep direct mobile targets together for a single shared build.
    separate = [key for key in targets if needs_xctest(key, targets[key])]
    mobile = [key for key in DEVICES if key != "tv" and key in targets and key not in separate]
    cohorts = ([["tv"]] if "tv" in targets else []) + [[key] for key in separate] + [mobile]
    for cohort in cohorts:
        with ExitStack() as stack, ThreadPoolExecutor(max_workers=2) as pool:
            devices = {}
            for key in cohort:
                if key not in supplied:
                    # Simultaneous first boots can starve CoreSimulator on a busy
                    # host. Overlap the first with Mac, not another first boot.
                    device, boot = stack.enter_context(owned(key, runtimes, pool))
                    if "mac" in targets and "mac" not in results:
                        test_host("mac", None)
                        regen = False
                    boot.result()
                else:
                    device = supplied[key]
                if key in separate:
                    test_host(key, device)
                    regen = False
                    continue
                devices[key] = probe.destination(key, device)
                stack.enter_context(probe.reserve(devices[key]))
            if "mac" in targets and "mac" not in results:
                test_host("mac", None)
                regen = False
            if devices:
                results.update(simulator_group(directory, targets, devices, regen, pool, video))
                regen = False
    return results


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("feature", help="Recipe key, standalone view name or ad hoc capture title")
    parser.add_argument("--only", nargs="+", choices=PLATFORMS, help="Default: all targets in the recipe or routes")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--route", action="append", nargs="+", metavar="STEP",
                      help="PLATFORM FIXTURE [COMMAND ...] 'wait NAME' (or TV 'focus NAME'); repeat for other targets")
    mode.add_argument("--view", action="store_true", help="Mount a standalone view from FeatureShot.swift")
    parser.add_argument("--video", action="store_true", help="Also record a short, silent MP4 per target (requires FFmpeg)")
    parser.add_argument("--regen", action="store_true")
    group = parser.add_mutually_exclusive_group()
    group.add_argument("--device", action="append", default=[], help="Use an owned, booted platform=UUID")
    group.add_argument("--live", action="append", default=[], help="Reuse a running platform=run-ID (all targets)")
    args = parser.parse_args()
    os.chdir(ROOT)
    signal.signal(signal.SIGTERM, signal.default_int_handler)
    signal.signal(signal.SIGHUP, signal.default_int_handler)
    recipes = json.loads((ROOT / "tools/feature-shots.json").read_text())
    title, targets = resolve_routes(args.feature, recipes, args.only, args.route, args.view)
    live = bindings(args.live, targets)
    devices = bindings(args.device, targets.keys() - {"mac"})
    if live and (set(live) != set(targets) or args.regen):
        parser.error("--live requires a matching session for each selected target, without --regen")
    if args.video and not shutil.which("ffmpeg"):
        parser.error("--video requires FFmpeg with libx264")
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
                lambda key: live_capture(directory, key, targets[key], live[key], source, args.video), targets)))
    else:
        results = fresh(directory, targets, devices, args.regen, args.video)
    if set(results) != set(targets) or not all(results.values()):
        raise ValueError("Not all requested captures completed")
    if probe.source_identity() != source:
        raise ValueError("Source changed during capture; not publishing a mixed comparison")
    images = {key: directory / result["file"] for key, result in results.items()}
    sheet = render_sheet(directory, title, [("Platform comparison" if len(images) > 1 else "Single view", images)])
    executed = {key: [steps[0], steps[-1]] for key, steps in targets.items()} if live else targets
    record = {"feature": args.feature, "mode": "live" if live else "fresh",
              "source": source,
              "routes": executed, "images": results, "sessions": live,
              "elapsed_seconds": round(time.monotonic() - started, 3)}
    probe.publish(directory / "manifest.json", json.dumps(record, indent=2))
    probe.report(comparison=str(sheet), seconds=record["elapsed_seconds"], images=results)


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, subprocess.SubprocessError) as error:
        sys.exit(f"feature-shots: {error}")
