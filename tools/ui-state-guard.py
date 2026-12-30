#!/usr/bin/env python3
"""Catch timer-driven loading visibility and missing placeholder geometry."""

from __future__ import annotations

import argparse
import pathlib
import re
import sys

from lib.swift_source import SLEEP, code_lines

ROOT = pathlib.Path(__file__).resolve().parent.parent
UI_DIRS = ["Sources/AppShell", "Sources/AppShelliOS", "Sources/AppShellMac", "Sources/CoreUI",
           "Sources/FeatureHome", "Sources/HeroUI", "Sources/FeatureMusic"]

# A view that mints a "loading" flag by waiting is the anti-pattern.
LOADING_EVENTS = re.compile(
    rf"(?P<sleep>{SLEEP.pattern})|(?P<open>\{{)|(?P<close>\}})"
    r"|(?P<skeleton>\bstruct\s+\w*Skeleton\w*\s*:)"
    r"|(?P<flag>\b\w*(?:skeleton|placeholder|spinner)\w*\s*=\s*(?:false|true)\b)"
    r"|(?P<visible>\b(?:isVisible|visible)\s*=\s*true\b)", re.IGNORECASE
)

# Skeleton/placeholder views must be laid out, not swapped out entirely: a bare
# `if isLoading { Skeleton } else { content }` deletes the reservation the moment
# content is pending-but-hidden.
SKELETON_VIEW = re.compile(r"\b\w*(?:Skeleton|Placeholder)\w*\s*\(")
RESERVED_VIEW = re.compile(r"\bPlozzReservedPlaceholder\s*\(")


def rel(path: pathlib.Path) -> str:
    try:
        return path.relative_to(ROOT).as_posix()
    except ValueError:
        return path.as_posix()


def swift_files() -> list[pathlib.Path]:
    files: list[pathlib.Path] = []
    for directory in UI_DIRS:
        base = ROOT / directory
        if base.is_dir():
            files.extend(sorted(base.rglob("*.swift")))
    return files


def check_time_gated_loading(path: pathlib.Path) -> list[str]:
    """A *loading affordance* must never be armed by a delay.

    Narrow on purpose: background loops, debounces and automation all sleep, and
    none of them are the problem. The problem is a flag that decides whether a
    skeleton/placeholder/spinner is painted being set after a sleep.
    """
    text = path.read_text(encoding="utf-8", errors="replace")
    if "sleep" not in text:
        return []
    findings: list[str] = []
    code = "\n".join(code_lines(text.splitlines()))
    depth = 0
    waits = set()
    skeleton_depth = None
    for event in LOADING_EVENTS.finditer(code):
        if event.lastgroup == "open":
            depth += 1
        elif event.lastgroup == "close":
            waits.discard(depth)
            if depth == skeleton_depth:
                skeleton_depth = None
            depth -= 1
        elif event.lastgroup == "skeleton":
            skeleton_depth = depth + 1
        elif event.lastgroup == "sleep":
            waits.add(depth)
        elif waits and (event.lastgroup == "flag" or skeleton_depth is not None):
            number = code.count("\n", 0, event.start()) + 1
            findings.append(f"{rel(path)}:{number}: loading visibility follows a sleep — derive it from state instead")
    return findings


def check_reserved_geometry(path: pathlib.Path) -> list[str]:
    """Skeleton views are fine; skeletons swapped out by a boolean are not."""
    text = path.read_text(encoding="utf-8", errors="replace")
    if not SKELETON_VIEW.search(text) or RESERVED_VIEW.search(text):
        return []
    findings: list[str] = []
    for number, line in enumerate(text.splitlines(), start=1):
        # `if isLoading { SomeSkeleton() }` — the branch removes the reservation.
        if re.search(r"if\s+\w*[Ll]oading\w*\s*\{\s*$", line) and number <= len(text.splitlines()):
            following = "\n".join(text.splitlines()[number - 1:number + 2])
            if SKELETON_VIEW.search(following):
                findings.append(
                    f"{rel(path)}:{number}: skeleton shown conditionally instead of "
                    "reserved — use PlozzReservedPlaceholder so pending content keeps its space"
                )
    return findings


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--verbose", action="store_true")
    args = parser.parse_args()

    findings: list[str] = []
    for path in swift_files():
        findings.extend(check_time_gated_loading(path))
        findings.extend(check_reserved_geometry(path))

    if findings:
        print("UI loading-state guard failed:\n", file=sys.stderr)
        for finding in findings:
            print(f"  {finding}", file=sys.stderr)
        print(
            "\nSee docs/swiftui-guidelines.md (loading states, PlozzReservedPlaceholder).",
            file=sys.stderr,
        )
        return 1

    if args.verbose:
        print(f"checked {len(swift_files())} UI files: no time-gated loading state, "
              "skeletons reserve geometry")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
