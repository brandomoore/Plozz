#!/usr/bin/env python3
"""Run a command with an exclusive lock on a warm pooled Simulator (Plozz-Pool-*).

Reuses the same ~/.local/state/plozz-sim-pool/ locks and Plozz-Pool-<platform>-0
simulators as tools/feature-shots.py so concurrent agents serialize cleanly and
stop creating/booting disposable simulators per session.

Usage:
    tools/with-sim.py tvos -- tools/run-tests.sh CoreModelsTests
    tools/with-sim.py ios -- tools/xcbuild.sh ios -scheme PlozziOSInteractionTests test-without-building -only-testing:...
    tools/with-sim.py ipad -- tools/xcbuild.sh ios -scheme PlozziOSPresentationTests test -only-testing:...
"""

from __future__ import annotations

import argparse
import fcntl
import json
import os
from pathlib import Path
import runpy
import signal
import subprocess
import sys
import uuid


ROOT = Path(__file__).resolve().parents[1]

ALIASES = {
    "tv": "tv",
    "tvos": "tv",
    "iphone": "iphone",
    "ios": "iphone",
    "ipad": "ipad",
    "duo": "duo",
}

DEVICE_TYPES = {
    "tv": "Apple-TV-4K-3rd-generation-4K",
    "iphone": "iPhone-17",
    "ipad": "iPad-Pro-11-inch-M5-12GB",
    "duo": "iPhone-Duo",
}


def simctl(*args: str, timeout: float = 120.0) -> str:
    return subprocess.check_output(["xcrun", "simctl", *args], text=True, timeout=timeout).strip()


def resolve_runtime(platform: str, runtimes: list[dict]) -> tuple[str, str]:
    kind = "com.apple.CoreSimulator.SimDeviceType." + DEVICE_TYPES[platform]
    matches = [
        r
        for r in runtimes
        if r.get("isAvailable")
        and any(d.get("identifier") == kind for d in r.get("supportedDeviceTypes", []))
    ]
    if not matches:
        raise ValueError(f"No installed Simulator runtime supports {DEVICE_TYPES[platform]}")
    runtime = max(matches, key=lambda r: tuple(int(x) for x in str(r["version"]).split(".")))
    return kind, runtime["identifier"]


def _collect_pass_fds() -> tuple[int, ...]:
    fds: list[int] = []
    try:
        lease_fds = runpy.run_path(str(ROOT / "tools/run-bounded.py"))["inherited_lease_fds"]()
        for fd in lease_fds:
            if fd not in fds:
                fds.append(fd)
    except Exception:
        pass
    return tuple(fds)


def acquire_warm_simulator(platform: str, slot: int = 0) -> tuple[str, str]:
    runtimes = json.loads(simctl("list", "runtimes", "-j"))["runtimes"]
    kind, runtime = resolve_runtime(platform, runtimes)
    pool_name = f"Plozz-Pool-{platform}-{slot}"
    devices = json.loads(simctl("list", "devices", "-j"))["devices"]
    existing = next(
        (
            d["udid"]
            for d in devices.get(runtime, [])
            if d.get("isAvailable")
            and d.get("name") == pool_name
            and d.get("deviceTypeIdentifier") == kind
        ),
        None,
    )
    if existing:
        udid = str(uuid.UUID(existing)).upper()
    else:
        udid = str(uuid.UUID(simctl("create", pool_name, kind, runtime))).upper()
    simctl("bootstatus", udid, "-b", timeout=240.0)
    return udid, pool_name


def main(argv: list[str] | None = None) -> int:
    args_list = list(sys.argv[1:] if argv is None else argv)
    if "--" not in args_list:
        print("usage: with-sim.py <tvos|tv|ios|iphone|ipad|duo> [--slot N] -- <command...>", file=sys.stderr)
        return 2
    sep = args_list.index("--")
    head, cmd = args_list[:sep], args_list[sep + 1 :]
    if not cmd:
        print("with-sim.py: missing command after --", file=sys.stderr)
        return 2

    parser = argparse.ArgumentParser(add_help=False)
    parser.add_argument("platform")
    parser.add_argument("--slot", type=int, default=0)
    parsed = parser.parse_args(head)

    key = ALIASES.get(parsed.platform.lower())
    if not key or parsed.slot < 0:
        print(f"with-sim.py: unsupported platform/slot: {parsed.platform} / {parsed.slot}", file=sys.stderr)
        return 2

    pool_dir = Path(os.environ.get("PLOZZ_SIM_POOL_DIR") or (Path.home() / ".local/state/plozz-sim-pool"))
    if pool_dir.is_symlink():
        print(f"with-sim.py: refusing redirected simulator pool directory: {pool_dir}", file=sys.stderr)
        return 75
    pool_dir.mkdir(parents=True, exist_ok=True)

    lock_path = pool_dir / f"{key}-{parsed.slot}.lock"
    if lock_path.is_symlink():
        print(f"with-sim.py: refusing redirected simulator pool lock: {lock_path}", file=sys.stderr)
        return 75

    with lock_path.open("a") as lock_fh:
        try:
            fcntl.flock(lock_fh.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            print(f"Waiting for warm {key} simulator pool lock (slot {parsed.slot})...", file=sys.stderr, flush=True)
            fcntl.flock(lock_fh.fileno(), fcntl.LOCK_EX)

        override_udid = os.environ.get("PLOZZ_WITH_SIM_TEST_UDID")
        if override_udid:
            udid, pool_name = override_udid, f"Plozz-Pool-{key}-{parsed.slot}"
        else:
            udid, pool_name = acquire_warm_simulator(key, parsed.slot)

        env = os.environ.copy()
        env["PLOZZ_SIM_ID"] = udid
        if key in ("iphone", "ipad", "duo"):
            env["PLOZZ_IOS_SIM_ID"] = udid
        env["PLOZZ_SIM_POOL_NAME"] = pool_name

        proc = subprocess.Popen(cmd, env=env, pass_fds=_collect_pass_fds())

        def _forward(signum, _frame):
            if proc.poll() is None:
                try:
                    proc.send_signal(signum)
                except OSError:
                    pass

        for sig in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
            signal.signal(sig, _forward)
        return proc.wait()


if __name__ == "__main__":
    raise SystemExit(main())
