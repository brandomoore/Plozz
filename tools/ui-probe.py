#!/usr/bin/env python3
"""Keep a single native Plozz fixture and XCTest runner alive across UI commands."""

import argparse
import base64
from contextlib import contextmanager
import fcntl
import json
import os
from pathlib import Path
import re
import signal
import socket
import subprocess
import sys
import tempfile
import time
import uuid

ROOT = Path(__file__).resolve().parents[1]
RUNS = ROOT / ".build/ui-probes"
# SDK, probe scheme/target, fixtures (default first)
PLATFORMS = {
    "tv": ("tvos", "PlozzTVProbeTests", ("navigation", "rails", "detail")),
    "iphone": ("ios", "PlozziOSProbeTests", ("settings", "navigation", "detail")),
    "ipad": ("ios", "PlozziOSProbeTests", ("settings", "navigation", "detail")),
    "mac": ("macos", "PlozzMacOffscreenTests", ("settings",)),
}


def destination(platform, simulator):
    if platform == "mac":
        if simulator:
            raise ValueError("Mac does not take a simulator ID")
        return None
    if not simulator:
        raise ValueError("Specify --sim-id with your own booted simulator UUID")
    udid = str(uuid.UUID(simulator)).upper()
    devices = json.loads(subprocess.check_output(
        ["xcrun", "simctl", "list", "devices", "available", "-j"], timeout=30
    ))["devices"]
    family = {"tv": "apple-tv", "iphone": "iphone", "ipad": "ipad"}[platform]
    for runtime, entries in devices.items():
        if not runtime.startswith("com.apple.CoreSimulator.SimRuntime." + ("tvOS-" if platform == "tv" else "iOS-")):
            continue
        for device in entries:
            kind = device["deviceTypeIdentifier"].removeprefix("com.apple.CoreSimulator.SimDeviceType.").lower()
            if device["udid"] == udid and device["state"] == "Booted" and kind.startswith(family):
                return udid
    raise ValueError(f"Not a booted {platform} simulator: {udid}")


def report(**values):
    print(json.dumps(values, ensure_ascii=False), flush=True)


def publish(file, content):
    pending = file.with_suffix(".pending")
    pending.write_text(content, encoding="utf-8")
    pending.replace(file)


@contextmanager
def reserve(device):
    if not device:  # In-process Mac fixtures have no shared destination.
        yield
        return
    with (Path(tempfile.gettempdir()) / f"plozz-probe-{device}.lock").open("a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError as error:
            raise ValueError(f"A probe already owns simulator {device}") from error
        yield


def send(run, commands):
    with (run / "fixture").open() as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        if not (run / "ready.json").exists() or (run / "finished").exists():
            raise ValueError("Session not ready or already finished")
        last = max((int(path.stem) for path in run.glob("[0-9]*.txt")), default=0)
        if last:
            previous = run / f"{last}.json"
            if not previous.exists():
                raise ValueError("An earlier command is pending; do not replay it")
            result = json.loads(previous.read_text())
            if "error" in result or "closed" in result:
                raise ValueError("Session has ended")
        for index, command in enumerate(commands, start=last + 1):
            if index > 500 or (index == 500 and command != "quit"):
                raise ValueError("Session limit reached; reserve the last command for quit")
            start = time.monotonic()
            publish(run / f"{index}.txt", command)
            response = run / f"{index}.json"
            while not response.exists():
                if (run / "finished").exists() or time.monotonic() - start > 35:
                    raise ValueError(f"No reply for {command}; inspect {run}/build.log before retrying")
                time.sleep(0.01)
            result = json.loads(response.read_text())
            report(**result, client_ms=round((time.monotonic() - start) * 1000))
            if "error" in result:
                raise ValueError(result["error"])


def receive(stream):
    line = stream.readline(64 * 1024 * 1024)
    if not line.endswith(b"\n"):
        raise ValueError("Incomplete runner reply; do not replay the command")
    return json.loads(line)


def drive(run, connection, stream, commands):
    deadline = time.monotonic() + 600
    connection.settimeout(30)
    for index in range(1, 501):
        request = run / f"{index}.txt"
        if commands:
            publish(request, commands[index - 1])
        idle = min(deadline, time.monotonic() + 120)
        while not request.exists():
            if time.monotonic() >= idle:
                raise ValueError("Probe session timed out")
            time.sleep(0.02)
        if time.monotonic() >= deadline:
            raise ValueError("Probe session expired")
        data = request.read_bytes()
        if not 0 < len(data) <= 4096:
            raise ValueError("Expected a command of 1–4096 bytes")
        start = time.monotonic()
        connection.sendall(len(data).to_bytes(2, "big") + data)
        result = receive(stream)
        if "image" in result:
            image = run / f"{index}.png"
            image.write_bytes(base64.b64decode(result.pop("image"), validate=True))
            result["png"] = str(image)
        result.update(command=data.decode(), elapsed_ms=round((time.monotonic() - start) * 1000))
        publish(run / f"{index}.json", json.dumps(result))
        if commands:
            report(**result)
        if "error" in result:
            raise ValueError(result["error"])
        if result.get("closed") and data == b"quit":
            return
    raise ValueError("Session command limit exceeded")


def start(args):
    platform, scheme, fixtures = PLATFORMS[args.platform]
    fixture = args.fixture or fixtures[0]
    if fixture not in fixtures:
        raise ValueError(f"Choose a {args.platform} fixture: {', '.join(fixtures)}")
    device = destination(args.platform, args.sim_id)
    if RUNS.is_symlink() or RUNS.parent.is_symlink():
        raise ValueError("Refusing redirected probe storage")
    with reserve(device):
        RUNS.mkdir(parents=True, exist_ok=True)
        run = Path(tempfile.mkdtemp(dir=RUNS, prefix="run-"))
        (run / "fixture").write_text(fixture)
        report(session=run.name, log=str(run / "build.log"))
        env = os.environ.copy()
        env.setdefault("PLOZZ_BUILD_TIMEOUT", "1800")
        if platform != "macos":
            env["PLOZZ_SIM_ID"] = device
        command = ["tools/xcbuild.sh", platform, "-scheme", scheme, "test",
                   f"-only-testing:{scheme}/UIProbeTests/testSession"]
        if args.regen:
            command.append("--regen")
        started = time.monotonic()
        with (run / "build.log").open("w") as log, socket.create_server(("127.0.0.1", 0)) as server:
            nonce = uuid.uuid4().hex
            env["TEST_RUNNER_PLOZZ_UI_PROBE"] = f"{server.getsockname()[1]}:{nonce}:{fixture}"
            server.settimeout(0.25)
            # Let the bounded build wrapper retain its lease and reap Xcode
            # even when the controlling terminal is interrupted.
            process = subprocess.Popen(command, cwd=ROOT, env=env, stdout=log, stderr=subprocess.STDOUT,
                                       start_new_session=True)
            try:
                while True:
                    if process.poll() is not None:
                        raise ValueError(f"Fixture did not start; see {log.name}")
                    try:
                        connection, _ = server.accept()
                        break
                    except socket.timeout:
                        continue
                server.close()
                with connection, connection.makefile("rb") as stream:
                    connection.settimeout(5)
                    if receive(stream) != {"session": nonce}:
                        raise ValueError("Unexpected test runner")
                    connection.settimeout(60)
                    try:
                        ready = receive(stream)
                    except (OSError, ValueError) as error:
                        raise ValueError(f"Fixture did not become ready; see {log.name}") from error
                    if not ready.get("ready"):
                        raise ValueError(f"Fixture did not start; see {log.name}")
                    publish(run / "ready.json" if not args.commands else run / "batch.json", json.dumps(ready))
                    report(session=run.name, startup_ms=round((time.monotonic() - started) * 1000), **ready)
                    drive(run, connection, stream, [*args.commands, "quit"] if args.commands else [])
                if process.wait() != 0:
                    raise ValueError(f"Session did not pass; see {log.name}")
                report(session=run.name, passed=True)
            finally:
                (run / "finished").touch()
                process.wait()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    actions = parser.add_subparsers(dest="action", required=True)
    launch = actions.add_parser("start", help="Run a sequence, or listen for send if no commands are supplied")
    launch.add_argument("--sim-id", help="Owned, booted simulator UUID (required except on Mac)")
    launch.add_argument("--fixture")
    launch.add_argument("--regen", action="store_true", help="Regenerate the project on first use after source changes")
    launch.add_argument("platform", choices=PLATFORMS)
    launch.add_argument("commands", nargs="*")
    client = actions.add_parser("send", help="Send one or more commands to a ready session")
    client.add_argument("session")
    client.add_argument("commands", nargs="+")
    args = parser.parse_args()
    if len(args.commands) > (499 if args.action == "start" else 500):
        parser.error("A session allows 500 commands including quit")
    if any(not 0 < len(command.encode()) <= 4096 for command in args.commands):
        parser.error("Expected commands of 1–4096 bytes")
    if "quit" in args.commands and (args.action == "start" or args.commands.index("quit") != len(args.commands) - 1):
        parser.error("quit is automatic for a batch and must be last for send")
    try:
        if args.action == "send":
            if not re.fullmatch(r"run-[a-z0-9_]+", args.session) or (RUNS / args.session).is_symlink():
                raise ValueError("Invalid session name")
            send(RUNS / args.session, args.commands)
        else:
            signal.signal(signal.SIGTERM, signal.default_int_handler)
            signal.signal(signal.SIGHUP, signal.default_int_handler)
            start(args)
    except KeyboardInterrupt:
        sys.exit("ui-probe: interrupted")
    except (OSError, ValueError, subprocess.SubprocessError) as error:
        sys.exit(f"ui-probe: {error}")


if __name__ == "__main__":
    main()
