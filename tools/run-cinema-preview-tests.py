#!/usr/bin/env python3
"""Run the opt-in, muted Cinema Preview journeys on an owned simulator."""

import argparse
from contextlib import contextmanager
import fcntl
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import importlib.util
import json
import math
import os
from pathlib import Path
import re
import secrets
import stat
import subprocess
import sys
import threading
import uuid


ROOT = Path(__file__).resolve().parents[1]
TARGETS = {"iOS": "PlozziOSPresentationTests", "tvOS": "PlozzFocusTests"}
BROKER = "PLOZZ_CINEMA_PREVIEW_BROKER"
CASES = {
    "server-plex": "testServerPlex",
    "server-jellyfin": "testServerJellyfin",
    "plozz-plex": "testPlozzPlex",
    "plozz-jellyfin": "testPlozzJellyfin",
    "plozz-emby": "testPlozzEmby",
    "plozz-silo": "testPlozzSilo",
    "plozz-smb": "testPlozzSMB",
    "plozz-nfs": "testPlozzNFS",
    "plozz-webdav": "testPlozzWebDAV",
    "plozz-ftp": "testPlozzFTP",
    "plozz-ftps": "testPlozzFTPS",
    "plozz-sftp": "testPlozzSFTP",
    "mixed": "testMixed",
    "automatic-webdav": "testAutomaticWebDAV",
}


def valid_broker(value):
    match = re.fullmatch(r"http://127\.0\.0\.1:([0-9]{1,5})/[A-Za-z0-9_-]{22,}/?", value)
    return bool(match and 0 < int(match[1]) <= 65535)


def requested_sources(cases):
    names = []
    for case in cases:
        if case == "mixed":
            names.extend(("jellyfin", "sftp"))
        elif case == "automatic-webdav":
            names.extend(("webdav", "plex"))
        else:
            names.append(case.split("-")[1])
    return tuple(dict.fromkeys(names))


@contextmanager
def private_broker(adapter, cases):
    """Use the operator's private registry binding; only the simulator sees its response."""
    if adapter is None:
        yield os.environ[BROKER]
        return
    metadata = adapter.lstat()
    if not stat.S_ISREG(metadata.st_mode) or metadata.st_uid != os.getuid() or stat.S_IMODE(metadata.st_mode) != 0o600:
        raise ValueError("A private mode-600 adapter is required.")
    spec = importlib.util.spec_from_file_location("cinema_accounts", adapter)
    module = importlib.util.module_from_spec(spec)
    previous = sys.dont_write_bytecode
    try:
        sys.dont_write_bytecode = True
        spec.loader.exec_module(module)
    finally:
        sys.dont_write_bytecode = previous
    names = requested_sources(cases)
    prefix = "/" + secrets.token_urlsafe(32)

    class Handler(BaseHTTPRequestHandler):
        timeout = 20

        def log_message(self, *args):
            pass

        def do_GET(self):
            name = self.path.split("/")[-1]
            if (self.headers.get("Host") != f"127.0.0.1:{self.server.server_port}"
                    or name not in names or self.path != f"{prefix}/{name}"):
                self.send_error(404)
                return
            try:
                with callback_lock:
                    result = callbacks[name]()
                    if not isinstance(result, dict):
                        raise ValueError
                    data = json.dumps(result, allow_nan=False).encode()
            except Exception:
                self.send_error(503)
                return
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Cache-Control", "no-store")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)

    callback_lock = threading.Lock()
    with module.sources(names) as callbacks, ThreadingHTTPServer(("127.0.0.1", 0), Handler) as server:
        server.daemon_threads = False  # Finish bounded requests before releasing the adapter's test sessions.
        server.handle_error = lambda *_: None  # Never dump request context or adapter errors.
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            yield f"http://127.0.0.1:{server.server_port}{prefix}"
        finally:
            server.shutdown()
            thread.join(timeout=5)


def valid_segments(case, segments):
    if not isinstance(segments, list) or len(segments) < 2:
        return False
    feature = "jellyfin" if case == "mixed" else case.split("-")[1]
    if case == "automatic-webdav":
        previews = ["webdav", "plex"]
    elif case.startswith("server-"):
        previews = [feature] * (len(segments) - 1)
    else:
        previews = ["sftp" if case == "mixed" else feature]
    if len(segments) != len(previews) + 1:
        return False
    for index, segment in enumerate(segments):
        final = index == len(segments) - 1
        if not isinstance(segment, dict) or set(segment) != {
            "role", "source", "frameProof", "progress", "firstFrameMilliseconds"
        }:
            return False
        if (segment["role"] != ("feature" if final else "preview")
                or segment["source"] != (feature if final else previews[index])
                or segment["frameProof"] not in ("pixelBuffers", "softwareRender")):
            return False
        for key in ("progress", "firstFrameMilliseconds"):
            value = segment[key]
            if type(value) not in (float, int) or not math.isfinite(value) or value < 0:
                return False
        if segment["progress"] < (1.5 if final else 0.5):
            return False
    return True


def verdict(cases, target, summary, tests, reports, driver_status):
    methods = {f"LiveCinemaPreviewTests/{CASES[case]}()": case for case in cases}
    results = {case: {"status": "missing"} for case in cases}
    bundles = []
    executions = []

    def visit(node):
        if node.get("nodeType", "").lower().endswith("test bundle"):
            bundles.append(node["name"])
        if node.get("nodeType") == "Test Case":
            executions.append(node.get("nodeIdentifier"))
            case = methods.get(node.get("nodeIdentifier"))
            if case:
                results[case]["status"] = {"Passed": "missing-evidence", "Skipped": "skipped"}.get(
                    node.get("result"), "failed"
                )
        for child in node.get("children", []):
            visit(child)

    for node in tests.get("testNodes", []):
        visit(node)
    if bundles != [target]:
        return False, {case: {"status": "wrong-bundle"} for case in cases}
    for method, case in methods.items():
        matches = [report for report in reports if report.get("scenario") == case]
        if executions.count(method) > 1 or len(matches) > 1:
            results[case]["status"] = "duplicate"
        elif results[case]["status"] == "missing-evidence" and matches:
            segments = matches[0].get("segments")
            if set(matches[0]) == {"scenario", "segments"} and valid_segments(case, segments):
                results[case] = {"status": "passed", "segments": segments}
            else:
                results[case]["status"] = "invalid-evidence"
    counts = dict(totalTestCount=len(cases), passedTests=len(cases), failedTests=0, skippedTests=0, expectedFailures=0)
    passed = (driver_status == 0 and summary.get("result") == "Passed" and summary.get("testFailures") == []
              and all(type(summary.get(key)) is int and summary[key] == value for key, value in counts.items())
              and len(executions) == len(reports) == len(cases)
              and all(entry["status"] == "passed" for entry in results.values()))
    return passed, results


def read_reports(folder):
    reports = []
    for test in json.loads((folder / "manifest.json").read_bytes()):
        for attachment in test["attachments"]:
            if not attachment.get("suggestedHumanReadableName", "").startswith("cinema-preview-"):
                continue
            path = (folder / attachment["exportedFileName"]).resolve()
            if path.parent != folder.resolve():
                raise ValueError("Invalid evidence path")
            reports.append(json.loads(path.read_bytes()))
    return reports


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--platform", required=True, choices=TARGETS)
    parser.add_argument("--sim-id", required=True, type=uuid.UUID)
    parser.add_argument("--cases", default=",".join(CASES), help="Comma-separated cases; default: %(default)s")
    parser.add_argument("--broker-adapter", type=Path, help="Trusted private mode-600 registry adapter (.py)")
    parser.add_argument("--timeout", type=int, default=2400, help="Xcode deadline in seconds")
    args = parser.parse_args()
    simulator = str(args.sim_id).upper()
    cases = args.cases.split(",")
    if not set(cases).issubset(CASES) or len(set(cases)) != len(cases):
        parser.error("Select distinct supported cases: " + ", ".join(CASES))
    if not 60 <= args.timeout <= 7200:
        parser.error("--timeout must be between 60 and 7200 seconds.")
    if args.broker_adapter and BROKER in os.environ:
        parser.error(f"Choose a private --broker-adapter or {BROKER}, not both.")
    if not args.broker_adapter and not valid_broker(os.environ.get(BROKER, "")):
        parser.error(f"Supply --broker-adapter or set {BROKER} to a private, run-specific loopback broker URL.")
    project = ROOT / "Plozz.xcodeproj"
    if not (project / "project.pbxproj").is_file():
        parser.error("Generate the hosted project with tools/generate-project.sh first.")
    os.environ.setdefault("GIT_CONFIG_PARAMETERS", "'safe.bareRepository=all'")
    if not os.environ.get("APPLE_BUILD_LEASE_PROTOCOL"):
        os.execv("/bin/bash", ["/bin/bash", str(ROOT / "tools/with-apple-build-lease.sh"),
                              "plozz/cinema-preview-tests", "--", sys.executable, *sys.argv])
    spec = importlib.util.spec_from_file_location("bounded", ROOT / "tools/run-bounded.py")
    bounded = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(bounded)
    lease_fds = bounded.inherited_lease_fds()
    if not lease_fds:
        parser.error("Authenticated build lease required.")

    target = TARGETS[args.platform]
    output = ROOT / ".build/cinema-preview-tests" / str(uuid.uuid4())
    output.mkdir(parents=True, mode=0o700)
    lock = (output.parent / "runner.lock").open("a")
    fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    bundle = output / "Test.xcresult"
    report = {
        "kind": "live-cinema-previews", "platform": args.platform, "status": "failed",
        "cases": {case: {"status": "missing"} for case in cases},
        "deferred": {"server-emby": "Emby Premiere unavailable; requires TestFlight verification"},
    }

    def run(name, timeout, command, *, broker=None):
        env = os.environ.copy()
        env.pop(BROKER, None)
        env.pop("TEST_RUNNER_" + BROKER, None)
        if broker:
            env["TEST_RUNNER_" + BROKER] = broker
        with (output / name).open("w") as log, (output / "stderr.log").open("a") as errors:
            status = subprocess.run(
                [sys.executable, "tools/run-bounded.py", str(timeout), name, "--", *command],
                env=env, cwd=ROOT, pass_fds=lease_fds, stdout=log, stderr=errors,
            ).returncode
        if status and not broker:
            raise RuntimeError(name)
        return status

    try:
        run("simulator.log", 180, ["xcrun", "simctl", "bootstatus", simulator, "-b"])
        command = [
            "/bin/bash", "-ec", 'source tools/lib/swift-package-storage.sh; '
            'configure_plozz_package_resolution "$PWD/.build/package-workspaces/cinema-preview-tests"; '
            'exec xcodebuild test "${PACKAGE_RESOLUTION_ARGS[@]}" "$@"', "cinema",
            "-project", str(project), "-scheme", target,
            "-destination", f"platform={args.platform} Simulator,id={simulator}",
            "-parallel-testing-enabled", "NO", "-collect-test-diagnostics", "never",
            "-test-timeouts-enabled", "YES", "-default-test-execution-time-allowance", "360",
            "-maximum-test-execution-time-allowance", "360",
            "-derivedDataPath", str(ROOT / ".build/cinema-preview-derived-data"),
            "-resultBundlePath", str(bundle), "CODE_SIGNING_ALLOWED=NO",
            *(f"-only-testing:{target}/LiveCinemaPreviewTests/{CASES[case]}" for case in cases),
        ]
        with private_broker(args.broker_adapter, cases) as broker:
            status = run("xcodebuild.log", args.timeout, command, broker=broker)
        for name in ("summary", "tests"):
            run(name + ".json", 90, ["xcrun", "xcresulttool", "get", "test-results", name, "--path", str(bundle)])
        summary = json.loads((output / "summary.json").read_bytes())
        tests = json.loads((output / "tests.json").read_bytes())
        _, report["cases"] = verdict(cases, target, summary, tests, [], status)
        folder = output / "attachments"
        run("export.log", 90, ["xcrun", "xcresulttool", "export", "attachments",
                               "--path", str(bundle), "--output-path", str(folder)])
        passed, report["cases"] = verdict(cases, target, summary, tests, read_reports(folder), status)
        report["status"] = "passed" if passed else "failed"
        return 0 if passed else 1
    finally:
        (output / "result.json").write_text(json.dumps(report, indent=2, allow_nan=False))
        for case, entry in report["cases"].items():
            print(f"{case}: {entry['status']}")
        print("server-emby: " + report["deferred"]["server-emby"])
        print(f"Cinema previews: {report['status']}. Private evidence: {output}")
        lock.close()


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except Exception:
        print("Cinema preview tests did not complete. Check the lease, simulator and private evidence.", file=sys.stderr)
        raise SystemExit(2)
