#!/usr/bin/env python3
"""Run compiled package test bundles inside a simulator without Xcode's test launcher.

A bundle passes only when it runs at least one test, reports no failures and exits
cleanly. One that skips every test is reported separately, never as a pass. Logs and results.json are kept in --results.
"""
import argparse
from concurrent.futures import ThreadPoolExecutor, as_completed
import json
import os
from pathlib import Path
import re
import signal
import subprocess
import sys
import tempfile
import threading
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


def run_bundle(bundle, simulator, developer, log_path, silence, platform="tvos"):
    products = bundle.parent
    if platform == "macos":
        environment = dict(
            os.environ,
            DYLD_FRAMEWORK_PATH=f"{products}:{products}/PackageFrameworks",
            DYLD_LIBRARY_PATH=f"{products}",
        )
        command = ["xcrun", "xctest", str(bundle)]
    else:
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


def resolve_test_targets(requested: list[str], all_targets: list[str], tests_root: Path) -> tuple[list[str], list[str]]:
    """Map Target/Class[/method] or bare test class names to owning SwiftPM test targets.

    Prevents callers passing a class name (e.g. PlexVersionsRefreshTests) from
    silently falling back to a full 50-target Plozz-Package build.
    Returns (deduplicated_targets, notes).
    """
    target_set = set(all_targets)
    resolved: list[str] = []
    notes: list[str] = []

    def add(name: str) -> None:
        if name not in resolved:
            resolved.append(name)

    for item in requested:
        if item in target_set:
            add(item)
            continue
        if "/" in item:
            head = item.split("/", 1)[0]
            if head in target_set:
                add(head)
                notes.append(f"mapped '{item}' -> target '{head}' (scoped build)")
                continue
        decl_re = re.compile(rf"\b(?:final\s+)?(?:class|struct|actor)\s+{re.escape(item)}\b")
        matches: list[str] = []
        for target in all_targets:
            tdir = tests_root / target
            if not tdir.is_dir():
                continue
            hit = False
            for swift_file in tdir.rglob("*.swift"):
                try:
                    if decl_re.search(swift_file.read_text(errors="ignore")):
                        hit = True
                        break
                except OSError:
                    continue
            if hit:
                matches.append(target)
        if len(matches) == 1:
            add(matches[0])
            notes.append(f"mapped '{item}' -> target '{matches[0]}' (scoped build)")
        else:
            add(item)
    return resolved, notes


def main():
    if len(sys.argv) >= 2 and sys.argv[1] == "--resolve-targets":
        parser = argparse.ArgumentParser()
        parser.add_argument("--resolve-targets", action="store_true")
        parser.add_argument("--tests-root", type=Path, required=True)
        parser.add_argument("--all-targets", required=True, help="comma-separated known test targets")
        parser.add_argument("requested", nargs="+")
        args = parser.parse_args()
        known = [t for t in args.all_targets.split(",") if t]
        targets, notes = resolve_test_targets(args.requested, known, args.tests_root)
        for note in notes:
            print(f"run-tests.sh: {note}", file=sys.stderr)
        for target in targets:
            print(target)
        return 0

    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--platform", choices=("tvos", "macos"), default="tvos",
                        help="execution target: tvos simulator (default) or native macos")
    parser.add_argument("--products", type=Path, required=True, help="Build/Products/Debug[-appletvsimulator]")
    parser.add_argument("--simulator", help="booted tvOS simulator UUID (required for --platform tvos)")
    parser.add_argument("--results", type=Path, required=True)
    parser.add_argument("--silence", type=float, default=180, help="seconds without output before a bundle fails")
    parser.add_argument(
        "--jobs",
        type=int,
        default=int(os.environ.get("PLOZZ_TEST_BUNDLE_JOBS", "4")),
        help="max test bundles to execute concurrently (default 4 or PLOZZ_TEST_BUNDLE_JOBS)",
    )
    parser.add_argument("suites", nargs="+")
    arguments = parser.parse_args()
    if arguments.platform == "tvos" and not arguments.simulator:
        parser.error("--simulator is required when --platform tvos")
    products = arguments.products.resolve()
    missing = [suite for suite in arguments.suites if not (products / f"{suite}.xctest").is_dir()]
    if missing:
        parser.error(f"not built: {', '.join(missing)}")
    developer = None
    if arguments.platform == "tvos":
        platform_path = subprocess.run(["xcrun", "--sdk", "appletvsimulator", "--show-sdk-platform-path"],
                                       check=True, capture_output=True, text=True).stdout.strip()
        developer = Path(platform_path) / "Developer"
    arguments.results.mkdir(parents=True, exist_ok=True)

    jobs = max(1, min(arguments.jobs, len(arguments.suites)))
    print_lock = threading.Lock()
    raw_results = {}

    def _execute(suite: str):
        started = time.monotonic()
        log_path = arguments.results / f"{suite}.log"
        code = run_bundle(products / f"{suite}.xctest", arguments.simulator, developer,
                          log_path, arguments.silence, platform=arguments.platform)
        result = evaluate(log_path.read_text(errors="replace"), code)
        result["seconds"] = round(time.monotonic() - started, 1)
        verdict = "PASS" if result["passed"] else "SKIP" if result["all_skipped"] else "FAIL"
        with print_lock:
            print(f"{verdict} {suite}: {result['tests']} tests, "
                  f"{result['skipped']} skipped, {result['seconds']}s", flush=True)
            if not result["passed"]:
                print(f"     {result['reason']}: {log_path}", flush=True)
                for name in result["failed"][:20]:
                    print(f"     ✗ {name}", flush=True)
        return suite, result

    if jobs == 1:
        for suite in arguments.suites:
            name, res = _execute(suite)
            raw_results[name] = res
    else:
        with ThreadPoolExecutor(max_workers=jobs) as pool:
            futures = [pool.submit(_execute, suite) for suite in arguments.suites]
            for fut in as_completed(futures):
                name, res = fut.result()
                raw_results[name] = res

    results = {suite: raw_results[suite] for suite in arguments.suites}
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
