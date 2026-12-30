#!/usr/bin/env python3
"""Run the required fixture-backed presentation suites and verify every case."""

from __future__ import annotations

import argparse
import json
import os
from pathlib import Path
import re
import subprocess
import sys

from lib.swift_source import code_lines

# The complete hosts also include live-account, device-only and interactive tests.
HOSTS = {
    "ios": ("PlozziOSPresentationTests", "PlozziOSPresentationTests", (
        "DownloadArtworkPresentationTests",
        "HeroReflectionPresentationTests",
        "HomeWidgetCardMappingTests",
        "MusicLandingLoadingTests",
        "PlaybackResumePromptTests",
        "PlayerAudioMenuPresentationTests",
        "PlexHomeOnboardingFlowTests",
        "PlexPINPresentationTests",
        "PlexSyncAuthorizationTests",
        "SeasonPickerLayoutTests",
    )),
    "macos": ("PlozzMac", "PlozzMacTests", (
        "MacContinueWatchingActionTests",
        "MacCustomRowSourcesTests",
        "MacExternalPlayerTests",
        "MacPlayerChapterTests",
        "MacProfileAvatarTests",
        "MacResumeWordmarkTests",
        "MacTrackMenuTests",
        "MacWidgetPresentationTests",
    )),
}


def required_cases(platform: str, classes: tuple[str, ...]) -> set[str]:
    # These suites each occupy one file, with no conditional or live-only methods.
    directory = Path("Tests") / ("iOSPresentationTests" if platform == "ios" else "MacPresentationTests")
    expected = set()
    for name in classes:
        source = (directory / f"{name}.swift").read_text()
        methods = re.findall(r"\bfunc\s+(test\w*)\s*\(\s*\)", "\n".join(code_lines(source.splitlines())))
        if not methods or len(methods) != len(set(methods)):
            raise ValueError(f"Empty or ambiguous test inventory for {name}")
        expected.update(f"{name}/{method}()" for method in methods)
    return expected


def verify(run: Path, target: str, expected: set[str]) -> None:
    summary = json.loads((run / "summary.json").read_text())
    with (run / "tests.json").open("w") as output:
        subprocess.run(
            ["xcrun", "xcresulttool", "get", "test-results", "tests", "--path", run / "Test.xcresult"],
            stdout=output, check=True, timeout=90,
        )
    nodes = json.loads((run / "tests.json").read_text())["testNodes"]
    bundles = []
    passed = set()
    while nodes:
        node = nodes.pop()
        nodes.extend(node.get("children", []))
        if node["nodeType"].lower().endswith("test bundle"):
            bundles.append(node["name"])
        if node["nodeType"] == "Test Case":
            identifier = node["nodeIdentifier"]
            if node["result"] != "Passed" or identifier in passed:
                raise ValueError(f"Expected one pass for {identifier}: {node['result']}")
            passed.add(identifier)
    if bundles != [target] or passed != expected:
        raise ValueError(f"Unexpected hosted selection: bundles={bundles}, missing={expected - passed}, "
                         f"extra={passed - expected}")
    # The wrapper already checks the summary verdict. Also reject any skips
    # or gaps between that summary and the individual case records.
    if not passed or len(passed) != summary["passedTests"] or len(passed) != summary["totalTestCount"]:
        raise ValueError("Hosted test counts do not match the passing cases")
    print(f"{target}: {len(passed)} required tests passed")


def run_hosted(platform: str) -> int:
    scheme, target, classes = HOSTS[platform]
    if not classes or len(classes) != len(set(classes)):
        raise ValueError(f"Empty or duplicate hosted selection for {target}")
    expected = required_cases(platform, classes)
    if platform == "ios":
        simulator = os.environ.get("PLOZZ_SIM_ID")
        if not simulator:
            raise ValueError("Set PLOZZ_SIM_ID to an owned iPhone simulator")
        subprocess.run(["python3", "tools/run-bounded.py", "300", "iPhone startup", "--",
                        "xcrun", "simctl", "bootstatus", simulator, "-b"], check=True)
    results = Path(".build/xcresults") / platform
    previous = set(results.glob("Run-*"))
    command = ["tools/xcbuild.sh", platform, "-scheme", scheme, "test",
               *(f"-only-testing:{target}/{name}" for name in classes)]
    status = subprocess.run(command).returncode
    if status:
        return status
    runs = set(results.glob("Run-*")) - previous
    if len(runs) != 1:
        raise ValueError(f"Expected one fresh {platform} test result; found {len(runs)}")
    verify(runs.pop(), target, expected)
    return 0


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("platform", choices=HOSTS)
    try:
        sys.exit(run_hosted(parser.parse_args().platform))
    except (KeyError, ValueError, OSError, subprocess.SubprocessError) as error:
        sys.exit(f"Hosted checks failed: {error}")
