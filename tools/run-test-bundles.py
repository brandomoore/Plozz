#!/usr/bin/env python3
"""Run compiled package test bundles inside a simulator without Xcode's test launcher.

A bundle passes only when it runs at least one test, reports no failures and exits
cleanly. One that skips every test is reported separately, never as a pass. Logs and results.json are kept in --results.
"""
import argparse
import json
import os
from pathlib import Path
import re
import signal
import subprocess
import sys
import tempfile
import time

XCTEST = re.compile(r"Executed (\d+) tests?, with (?:(\d+) tests? skipped and )?(\d+) failures?")
SWIFT_TESTING = re.compile(r"Test run with (\d+) tests?.* (passed|failed) after")
STARTED = re.compile(r"Test Case '-\[(\S+ \S+)\]' started")
FAILED = re.compile(r"Test Case '-\[(\S+ \S+)\]' failed")
SWIFT_FAILED = re.compile(r"✘ Test (.+?) (?:recorded an issue|failed after)")


def evaluate(log, exit_code):
    """Return the verdict for one bundle's complete output."""
    totals = XCTEST.findall(log)
    tests, skipped, failures = (int(value or 0) for value in totals[-1]) if totals else (0, 0, 0)
    swift = SWIFT_TESTING.findall(log)
    tests += sum(int(count) for count, _ in swift)
    failed = sorted(set(FAILED.findall(log)) | set(SWIFT_FAILED.findall(log)))
    reason = None
    if exit_code is None:
        started = STARTED.findall(log)
        reason = f"no output before the time limit; last test: {started[-1] if started else 'none'}"
    elif failed or failures or any(result == "failed" for _, result in swift):
        reason = f"{max(len(failed), 1)} test(s) failed"
    elif exit_code != 0:
        started = STARTED.findall(log)
        reason = f"exited {exit_code}; last test: {started[-1] if started else 'none'}"
    elif tests == 0:
        reason = "no tests ran"
    all_skipped = reason is None and skipped >= tests
    if all_skipped:
        reason = "every test was skipped"
    return {"passed": reason is None, "all_skipped": all_skipped, "tests": tests, "skipped": skipped, "failed": failed, "reason": reason}


def run_bundle(bundle, simulator, developer, log_path, silence):
    products = bundle.parent
    environment = dict(
        os.environ,
        SIMCTL_CHILD_DYLD_FRAMEWORK_PATH=f"{products}:{products}/PackageFrameworks:{developer}/Library/Frameworks",
        SIMCTL_CHILD_DYLD_LIBRARY_PATH=f"{products}:{developer}/usr/lib",
    )
    command = ["xcrun", "simctl", "spawn", simulator,
               str(developer / "Library/Xcode/Agents/xctest"), "-XCTest", "All", str(bundle)]
    with log_path.open("wb") as log:
        process = subprocess.Popen(command, env=environment, stdin=subprocess.DEVNULL,
                                   stdout=log, stderr=subprocess.STDOUT, start_new_session=True)
        try:
            size, changed = -1, time.monotonic()
            while process.poll() is None:
                time.sleep(0.2)
                current = log_path.stat().st_size
                if current != size:
                    size, changed = current, time.monotonic()
                elif time.monotonic() - changed > silence:
                    return None
            return process.returncode
        finally:
            if process.poll() is None:
                os.killpg(process.pid, signal.SIGTERM)
                try:
                    process.wait(10)
                except subprocess.TimeoutExpired:
                    os.killpg(process.pid, signal.SIGKILL)
                    process.wait()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--products", type=Path, required=True, help="Build/Products/Debug-appletvsimulator")
    parser.add_argument("--simulator", required=True, help="booted tvOS simulator UUID")
    parser.add_argument("--results", type=Path, required=True)
    parser.add_argument("--silence", type=float, default=180, help="seconds without output before a bundle fails")
    parser.add_argument("suites", nargs="+")
    arguments = parser.parse_args()
    products = arguments.products.resolve()
    missing = [suite for suite in arguments.suites if not (products / f"{suite}.xctest").is_dir()]
    if missing:
        parser.error(f"not built: {', '.join(missing)}")
    platform = subprocess.run(["xcrun", "--sdk", "appletvsimulator", "--show-sdk-platform-path"],
                              check=True, capture_output=True, text=True).stdout.strip()
    arguments.results.mkdir(parents=True, exist_ok=True)
    results = {}
    for suite in arguments.suites:
        started = time.monotonic()
        log_path = arguments.results / f"{suite}.log"
        code = run_bundle(products / f"{suite}.xctest", arguments.simulator, Path(platform) / "Developer",
                          log_path, arguments.silence)
        result = evaluate(log_path.read_text(errors="replace"), code)
        result["seconds"] = round(time.monotonic() - started, 1)
        results[suite] = result
        verdict = "PASS" if result["passed"] else "SKIP" if result["all_skipped"] else "FAIL"
        print(f"{verdict} {suite}: {result['tests']} tests, "
              f"{result['skipped']} skipped, {result['seconds']}s", flush=True)
        if not result["passed"]:
            print(f"     {result['reason']}: {log_path}", flush=True)
            for name in result["failed"][:20]:
                print(f"     ✗ {name}", flush=True)
    with tempfile.NamedTemporaryFile("w", dir=arguments.results, delete=False) as output:
        json.dump(results, output, indent=2)
    os.replace(output.name, arguments.results / "results.json")
    skipped = [suite for suite, result in results.items() if result["all_skipped"]]
    failures = [suite for suite, result in results.items() if not result["passed"] and suite not in skipped]
    passed = len(results) - len(failures) - len(skipped)
    total = sum(result["tests"] for result in results.values())
    if skipped:
        print(f"Not checked, every test skipped: {', '.join(skipped)}")
    print(f"{passed}/{len(results)} packages passed, {total} tests. "
          f"Results: {arguments.results / 'results.json'}")
    return 1 if failures or not passed else 0


if __name__ == "__main__":
    sys.exit(main())
