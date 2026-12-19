#!/usr/bin/env python3
"""Keep a single native Plozz fixture and XCTest runner alive across UI commands."""

import argparse
import base64
from contextlib import contextmanager
import fcntl
import json
import os
from pathlib import Path
import plistlib
import re
import select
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
TV_HOST = "com.thatcube.Plozz.FocusHost"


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
    if (run / "control.sock").is_socket():
        # Use a relative path to stay within Darwin's sockaddr_un limit.
        with socket.socket(socket.AF_UNIX) as client:
            client.settimeout(35)
            client.connect(os.path.relpath(run / "control.sock"))
            with client.makefile("rb") as stream:
                for command in commands:
                    client.sendall(command.encode() + b"\n")
                    status = stream.read(1)
                    reply = receive(stream)
                    report(**reply)
                    if status != b"+":
                        raise ValueError(reply["error"])
        return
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


def use_direct_tv(args, env):
    if args.platform != "tv":
        return False
    native = any(c in ("jpeg", "tile") or re.match(r"(up|down|left|right) until ", c) for c in args.commands)
    # Choose once before launch. Never replay a command on another backend.
    if args.xctest or any(c.split()[0] in ("read", "wait", "tree", "shot") for c in args.commands if c.strip()):
        if native:
            raise ValueError("Cannot mix direct TV captures or guarded moves with XCTest commands")
        return False
    jpeg = Path(env.get("PLOZZ_JPEG_PREFIX", "/opt/homebrew/opt/jpeg-turbo"))
    if not all((jpeg / f).is_file() for f in ("include/turbojpeg.h", "lib/libturbojpeg.a")):
        if native:
            raise ValueError("Direct TV capture and guards require jpeg-turbo (see docs/agent-device-debugging.md)")
        print("ui-probe: jpeg-turbo unavailable; using XCTest", file=sys.stderr)
        return False
    return True


@contextmanager
def simulator_accessibility(device):
    # XCTest can leave app AX off; the simulator can also materialize previously
    # absent defaults on first use. Preserve both presence and plist type.
    defaults = ["xcrun", "simctl", "spawn", device, "defaults"]
    domain, app_key = "com.apple.Accessibility", "ApplicationAccessibilityEnabled"

    def current():
        data = subprocess.check_output([*defaults, "export", domain, "-"], timeout=15)
        values = plistlib.loads(data)
        return {key: values.get(key) for key in (app_key, "AccessibilityEnabled")}

    previous = current()
    if any(v is not None and (type(v) not in (int, bool) or v not in (0, 1)) for v in previous.values()):
        raise ValueError("Unexpected simulator app accessibility preference")
    try:
        if previous[app_key] != 1:
            subprocess.run([*defaults, "write", domain, app_key, "-bool", "YES"], check=True, timeout=15)
            if current()[app_key] != 1:
                raise ValueError("Simulator did not enable app accessibility")
        yield
    finally:
        after = current()
        for key, original in previous.items():
            if original == 1 or after[key] != 1:
                continue
            if original is None:
                restore = ["delete", domain, key]
            else:
                value = ["-int", "0"] if type(original) is int else ["-bool", "NO"]
                restore = ["write", domain, key, *value]
            subprocess.run([*defaults, *restore], check=True, timeout=15)
            restored = current()[key]
            if type(restored) is not type(original) or restored != original:
                raise ValueError(f"Could not restore simulator {key}")


def direct_session(run, device, fixture, args, env, log):
    if not env.get("DEVELOPER_DIR"):
        env["DEVELOPER_DIR"] = subprocess.check_output(["xcode-select", "-p"], text=True, timeout=10).strip()
    build = ["tools/xcbuild.sh", "tvos", "-scheme", "PlozzTVProbeTests", "--tv-probe", run.name]
    if args.regen:
        build.append("--regen")
    started = time.monotonic()
    subprocess.run(build, env=env, stdout=log, stderr=subprocess.STDOUT, check=True)
    with simulator_accessibility(device):
        run_tv_host(run, device, fixture, args.commands, env, log, started)


def run_tv_host(run, device, fixture, commands, env, log, started):
    control = run / "control.sock"
    pid = None
    bridge = subprocess.Popen([run / "bridge", device, fixture], cwd=run, env=env,
                              stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=log)
    try:
        launch = bridge_response(bridge, 60)
        pid = str(int(launch["pid"]))
        if bridge_response(bridge, 25) != {"prepared": True}:
            raise ValueError("TV fixture failed to prepare")
        with socket.socket(socket.AF_UNIX) as server:
            server.bind(os.path.relpath(control))
            server.listen(1)
            report(session=run.name, client=str(run / "tv"), backend="direct",
                   preparation_ms=round((time.monotonic() - started) * 1000))
            serve_tv(server, run, bridge, commands)
            if bridge.wait(timeout=5):
                raise ValueError("TV bridge failed during shutdown")
    finally:
        control.unlink(missing_ok=True)
        bridge.stdin.close()
        bridge.stdout.close()
        try:
            bridge.wait(timeout=3)
        except subprocess.TimeoutExpired:
            bridge.kill()
            bridge.wait()
        if pid:
            path = subprocess.run(["ps", "-p", pid, "-o", "comm="], capture_output=True, text=True,
                                  timeout=5).stdout.strip()
            if f"/Devices/{device}/" in path and path.endswith("/PlozzFocusHost.app/FocusHost"):
                subprocess.run(["xcrun", "simctl", "terminate", device, TV_HOST], env=env, check=True, timeout=30)


def bridge_response(bridge, timeout):
    if not select.select([bridge.stdout], [], [], timeout)[0]:
        raise ValueError("TV bridge timed out; do not replay input")
    result = receive(bridge.stdout)
    if "error" in result:
        raise ValueError(result["error"])
    return result


def serve_tv(server, run, bridge, commands):
    # The launcher's existing device connection is reused. HID, AX, the
    # framebuffer and first focus are acquired on the first client request.
    deadline = time.monotonic() + 600
    index = 0

    def exchange(command):
        nonlocal index
        index += 1
        if index > 500 or time.monotonic() >= deadline:
            raise ValueError("Probe session expired")
        if not command or len(command) > 4096 or b"\n" in command or b"\0" in command or b"\r" in command:
            raise ValueError("Invalid command")
        start = time.monotonic()
        if index == 1:
            bridge.stdin.write(b"attach\n")
            bridge.stdin.flush()
            initial = bridge_response(bridge, 25)
            report(session=run.name, ready=initial, attach_ms=round((time.monotonic() - start) * 1000, 2))
        if index == 1 and command in (b"attach", b"focus"):
            result = initial
        else:
            if command == b"attach":
                raise ValueError("Already attached; use focus")
            bridge.stdin.write(command + b"\n")
            bridge.stdin.flush()
            result = bridge_response(bridge, 8)
        result.update(command=command.decode(), elapsed_ms=round((time.monotonic() - start) * 1000, 2))
        publish(run / f"{index}.json", json.dumps(result))
        return result

    if commands:
        for command in [*commands, "quit"]:
            report(**exchange(command.encode()))
        return
    while True:
        server.settimeout(max(0.01, min(120, deadline - time.monotonic())))
        client, _ = server.accept()
        with client, client.makefile("rb") as stream:
            client.settimeout(10)
            while line := stream.readline(4098):
                try:
                    if not line.endswith(b"\n"):
                        raise ValueError("Incomplete command")
                    result = exchange(line[:-1])
                except (OSError, ValueError) as error:
                    client.sendall(b"-" + json.dumps({"error": str(error)}).encode() + b"\n")
                    raise
                client.sendall(b"+" + json.dumps(result).encode() + b"\n")
                if result.get("closed"):
                    return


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
        if use_direct_tv(args, env):
            try:
                with (run / "build.log").open("w") as log:
                    direct_session(run, device, fixture, args, env, log)
                report(session=run.name, passed=True)
            finally:
                (run / "finished").touch()
            return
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
    launch.add_argument("--xctest", action="store_true", help="Use XCTest instead of direct TV focus and capture")
    launch.add_argument("--regen", action="store_true", help="Regenerate the project on first use after source changes")
    launch.add_argument("platform", choices=PLATFORMS)
    launch.add_argument("commands", nargs="*")
    client = actions.add_parser("send", help="Send one or more commands to a ready session")
    client.add_argument("session")
    client.add_argument("commands", nargs="+")
    args = parser.parse_args()
    os.chdir(ROOT)
    if len(args.commands) > (499 if args.action == "start" else 500):
        parser.error("A session allows 500 commands including quit")
    if any(not 0 < len(command.encode()) <= 4096 or "\n" in command or "\r" in command for command in args.commands):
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
    except (OSError, ValueError, plistlib.InvalidFileException, subprocess.SubprocessError) as error:
        sys.exit(f"ui-probe: {error}")


if __name__ == "__main__":
    main()
