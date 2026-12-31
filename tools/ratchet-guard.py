#!/usr/bin/env python3
"""Keep known problems from spreading: each count may fall but never rise.

Limits live in tools/ratchet-limits.json. After removing some, run with --update to
lower them. Raising a limit by hand needs a reason in the commit message.
"""
import argparse
from collections import Counter
import json
from pathlib import Path
import re
import subprocess
import sys

from lib.swift_source import SLEEP, code_lines

ROOT = Path(__file__).resolve().parents[1]
LIMITS = ROOT / "tools/ratchet-limits.json"
APP = ("Sources/", "App/", "Widgets/", "TopShelf/")

SWIFT_RULES = {
    "AnyView": (r"\bAnyView\(", "Use a concrete view or @ViewBuilder."),
    "screen-bounds": (r"UIScreen\.main\.bounds", "Measure the container; windows can be smaller than the screen."),
    "force-try": (r"\btry!", "Handle the error."),
    "legacy-observation": (r"\bObservableObject\b|@Published\b", "Use @Observable."),
    "fixed-font-size": (r"\.font\(\.system\(size:", "Use a semantic text style or PlozzTypography."),
    "delayed-dispatch": (r"\basyncAfter\(", "Wait for the real event, not a guess at its duration."),
    "system-blue": (r"\.tint\(\.blue\)|\bColor\.blue\b|\.accentColor\b", "Use Plozz's theme-aware control tint."),
    "one-value-onChange": (r"\.onChange\(of: [^)]*\) \{ \w+ in", "Use the two-value or no-value form."),
    "test-detection": (r"XCTestConfigurationFilePath", "Inject the behavior instead of detecting tests."),
    "print": (r"^\s*print\(", "Use PlozzLog, which keeps secrets out."),
}
FIXES = {name: fix for name, (_, fix) in SWIFT_RULES.items()} | {
    "timed-wait": "Use a readiness event for UI work. Keep real deadlines and debounces explicit.",
    "comment-lines": "Default to no comments. Keep only non-obvious constraints; see AGENTS.md.",
    "copied-shell-function": "Share the implementation in the existing core or runtime owner. See --list copied-shell-function.",
    "long-comment": "Keep comments to three lines. State only what the code can't show.",
    "source-text-test": "Test what the app does, not what its source says.",
    "long-doc": "Keep docs under 300 lines. Delete what the code, feature map or tests already say.",
}


def strip_comment(line):
    return "" if line.lstrip().startswith("//") else line


def shell_functions(lines, code):
    for start, line in enumerate(code):
        if not re.search(r"\bfunc\s+\w+\s*\(", line):
            continue
        opening = start
        while opening < len(code) and "{" not in code[opening] and ")" not in code[opening]:
            opening += 1
        if opening == len(code) or not code[opening].rstrip().endswith("{"):
            continue
        depth, body = 1, []
        for index in range(opening + 1, len(code)):
            depth += code[index].count("{") - code[index].count("}")
            if depth <= 0:
                if len(body) >= 8:
                    yield start + 1, tuple(body)
                break
            if lines[index].strip() and not lines[index].lstrip().startswith("//"):
                body.append(lines[index].strip())


def count(files):
    """Return {rule: Counter(file)} for a {name: text} mapping."""
    found = {rule: Counter() for rule in FIXES}
    functions = {}
    for name, text in files.items():
        lines = text.splitlines()
        if name.endswith(".md"):
            if len(lines) > 300 and name.startswith(("docs/", "Sources/", "Tests/", ".github/", "tools/")):
                found["long-doc"][name] += 1
            continue
        if name.startswith("tools/tests/"):
            if re.search(r"\.swift\"?\)\.read_text\(", text):
                found["source-text-test"][name] += 1
            continue
        if not name.endswith(".swift") or not name.startswith(APP):
            continue
        comments = {}
        code = code_lines(lines, comments=comments)
        if name.startswith("Sources/AppShell"):
            for number, body in shell_functions(lines, code):
                functions.setdefault(body, {}).setdefault(name.split("/")[1], f"{name}:{number}")
        if "sleep" in text:
            waits = len(SLEEP.findall("\n".join(code)))
            if waits:
                found["timed-wait"][name] = waits
        for rule, (pattern, _) in SWIFT_RULES.items():
            total = sum(len(re.findall(pattern, strip_comment(line))) for line in lines)
            if total:
                found[rule][name] += total
        previous, run = -2, 0
        for index, comment in comments.items():
            if re.match(r"//\s*(?:Copyright\b|SPDX-|swiftlint:|swiftformat:|l10n:content\b)", comment):
                continue
            found["comment-lines"][name] += 1
            run = 0 if code[index].strip() else (run + 1 if index == previous + 1 else 1)
            previous = index
            if run == 4:
                found["long-comment"][name] += 1
    for locations in functions.values():
        if len(locations) > 1:
            found["copied-shell-function"][" / ".join(sorted(locations.values()))] += len(locations) - 1
    return found


def tracked():
    output = subprocess.run(["git", "ls-files", "--cached", "--others", "--exclude-standard", "-z"],
                            cwd=ROOT, check=True, capture_output=True).stdout.decode()
    names = [name for name in output.split("\0") if name.endswith((".swift", ".md", ".py"))]
    return {name: (ROOT / name).read_text(errors="replace") for name in names if (ROOT / name).is_file()}


def compare(found, limits):
    """Return (problems, lower limits) where every rule must have a limit."""
    problems, lowered = [], {}
    for rule, files in found.items():
        total, limit = sum(files.values()), limits.get(rule, 0)
        if total > limit:
            top = ", ".join(f"{name} ({number})" for name, number in files.most_common(3))
            problems.append(f"{rule}: {total}, limit {limit}. {FIXES[rule]} Most in: {top}")
        lowered[rule] = min(total, limit)
    return problems, lowered


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--update", action="store_true", help="lower limits to the current counts")
    parser.add_argument("--list", metavar="RULE", choices=sorted(FIXES), help="show where a rule matches")
    arguments = parser.parse_args()
    found = count(tracked())
    if arguments.list:
        for name, number in found[arguments.list].most_common():
            print(f"{number:4} {name}")
        return 0
    limits = json.loads(LIMITS.read_text())
    problems, lowered = compare(found, limits)
    for problem in problems:
        print(problem)
    if problems:
        return 1
    if arguments.update and lowered != limits:
        LIMITS.write_text(json.dumps(lowered, indent=2) + "\n")
        print("Lowered the limits.")
    elif lowered != limits:
        better = ", ".join(rule for rule in lowered if lowered[rule] < limits.get(rule, 0))
        print(f"Ratchet OK. Improved: {better}. Run with --update to keep it.")
    else:
        print("Ratchet OK")
    return 0


if __name__ == "__main__":
    sys.exit(main())
