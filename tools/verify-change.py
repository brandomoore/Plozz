#!/usr/bin/env python3
"""Plan affected surfaces, then bind a local journey check to the exact main update."""
from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path
import re
import subprocess
import sys

from lib.l10n_freshness import FreshnessError, phase_graph, source_fingerprint


ROOT = Path(__file__).resolve().parents[1]
SURFACES = {"ios": {"iphone", "ipad"}, "tvos": {"tv"}, "macos": {"mac"}}
ALL = set.union(*SURFACES.values())


def git(*args):
    return subprocess.check_output(["git", *args], cwd=ROOT, text=True, timeout=30).strip("\n")


def affected(files):
    paths = [Path(f) for f in files if f.startswith(("App/", "Sources/", "Widgets/", "TopShelf/"))
             and (f.endswith((".swift", ".m", ".mm", ".h", ".metal", ".xcstrings")) or ".xcassets/" in f)]
    if not paths:
        return set()
    graph = phase_graph(ROOT)
    owners = {platform: graph(platform + "-build")[1] for platform in SURFACES}
    result = set()
    for path in paths:
        parents = {str(parent) for parent in (path, *path.parents)}
        matches = [SURFACES[key] for key, roots in owners.items() if parents & roots]
        result.update(set.union(*matches) if matches else ALL)
    return result


def hosted(bundle, fingerprint):
    if bundle.name != "Test.xcresult" or not bundle.is_dir():
        raise ValueError(f"Missing hosted Test.xcresult: {bundle}")
    if (bundle.parent / "source.sha256").read_text().strip() != fingerprint:
        raise ValueError(f"Stale hosted run: {bundle}")
    summary = json.loads(subprocess.check_output([
        "xcrun", "xcresulttool", "get", "test-results", "summary", "--path", bundle
    ], timeout=60))
    devices = summary["devicesAndConfigurations"]
    if (summary["result"] != "Passed" or summary["passedTests"] <= 0
            or summary["failedTests"] or summary["skippedTests"] or summary["expectedFailures"]
            or summary["passedTests"] != summary["totalTestCount"] or summary["testFailures"]
            or len(devices) != 1 or devices[0]["passedTests"] != summary["passedTests"]):
        raise ValueError(f"Expected one destination with only passing tests: {bundle}")
    device = devices[0]["device"]
    platform = device["platform"].partition(" ")[0]
    if platform == "macOS":
        return "mac"
    if platform == "tvOS":
        return "tv"
    if platform == "iOS":
        for family in SURFACES["ios"]:
            if device["modelName"].lower().startswith(family):
                return family
    raise ValueError(f"Unknown test destination: {device['modelName']}")


def manual_digest(path):
    if (not path.is_file() or not path.stat().st_size or path.name == "summary.json"
            or any(p.endswith(".xcresult") for p in path.parts)):
        raise ValueError(f"Expected a nonempty manual capture, not a test result: {path}")
    checksum = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            checksum.update(chunk)
    return checksum.hexdigest()


def validate(record, required, fingerprint):
    if "internal" in record:
        if not record["internal"].strip():
            raise ValueError("Explain why no viewer behavior changes")
        print("Internal change, not UI verification:", record["internal"])
        return {}
    journey = record["journey"]
    if not any(re.search(rf"^- `{re.escape(journey)}` ", page.read_text(), re.M)
               for page in (ROOT / "docs/features").glob("*.md")):
        raise ValueError(f"Unknown feature map ID: {journey}")
    covered = set()
    artifacts = {}
    for path in record["runs"]:
        surface = hosted(Path(path), fingerprint)
        print(f"{surface}: {journey} — {path}")
        covered.add(surface)
    for surface, path, observation in record["manual"]:
        checksum = manual_digest(Path(path))
        if surface not in ALL or not observation.strip() or checksum in artifacts.values():
            raise ValueError(f"Invalid or repeated manual evidence for {surface}")
        artifacts[path] = checksum
        print(f"{surface}: manual — {observation}")
        covered.add(surface)
    excluded = set()
    for surface, reason in record["unaffected"]:
        if surface not in required - covered - excluded or not reason.strip():
            raise ValueError(f"Invalid unaffected surface or reason: {surface}")
        print(f"{surface}: unaffected — {reason}")
        excluded.add(surface)
    missing = required - covered - excluded
    if missing or not covered.intersection(required):
        raise ValueError("Missing journey evidence: " + ", ".join(sorted(missing or required)))
    return artifacts


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--stamp", action="store_true", help=argparse.SUPPRESS)
    mode.add_argument("--require", nargs=2, metavar=("BASE", "HEAD"), help="recheck a recorded landing")
    mode.add_argument("--journey", metavar="FEATURE_ID")
    mode.add_argument("--internal", metavar="REASON", help="explain a non-user-facing change")
    parser.add_argument("--base", default="origin/main")
    parser.add_argument("--run", action="append", default=[], type=Path, metavar="Test.xcresult")
    parser.add_argument("--manual", nargs=3, action="append", default=[], metavar=("SURFACE", "FILE", "OBSERVATION"))
    parser.add_argument("--unaffected", nargs=2, action="append", default=[], metavar=("SURFACE", "REASON"))
    args = parser.parse_args()
    if args.stamp:
        print(source_fingerprint(ROOT, scope="journey"))
        return
    if (args.run or args.manual or args.unaffected) and not args.journey:
        parser.error("Evidence requires --journey")
    head = git("rev-parse", "HEAD")
    base, target = args.require or (git("merge-base", args.base, head), head)
    plan = not args.require and args.journey is None and args.internal is None
    files = git("diff", "--no-renames", "--name-only", "-z", base, *([] if plan else [target])).split("\0")
    if plan:
        files += git("ls-files", "--others", "--exclude-standard", "-z").split("\0")
    required = affected(files)
    if not required:
        print("No app changes requiring surface checks.")
        return
    print("Check affected surfaces:", ", ".join(sorted(required)))
    if plan:
        print("Before landing, record the journey: python3 tools/verify-change.py --help")
        return
    if head != target or git("status", "--porcelain", "--untracked-files=all"):
        raise ValueError("Record and land the committed change from its clean checkout")
    receipt = ROOT / ".build" / "verification" / f"{base}-{head}.json"
    fingerprint = source_fingerprint(ROOT, scope="journey")
    if args.require:
        if not receipt.exists():
            raise ValueError("Run python3 tools/verify-change.py --journey ID with evidence before landing (docs/testing-policy.md)")
        record = json.loads(receipt.read_text())
        if record["source"] != fingerprint:
            raise ValueError("Source inputs changed since verification")
    elif args.internal is not None:
        record = {"internal": args.internal}
    else:
        record = {"journey": args.journey, "runs": [str(path.resolve()) for path in args.run],
                  "manual": [(s, str(Path(p).resolve()), note) for s, p, note in args.manual],
                  "unaffected": args.unaffected}
    if "internal" in record and any(f.startswith("docs/features/") for f in files):
        raise ValueError("A change to app code and the feature map requires a journey check")
    artifacts = validate(record, required, fingerprint)
    if args.require:
        if artifacts != record["artifacts"]:
            raise ValueError("Changed manual evidence")
    else:
        receipt.parent.mkdir(parents=True, exist_ok=True)
        receipt.write_text(json.dumps(dict(record, source=fingerprint, artifacts=artifacts)))
        print("Local record:", receipt)


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, KeyError, TypeError, FreshnessError, subprocess.SubprocessError) as error:
        sys.exit(f"verify-change: {error}")
