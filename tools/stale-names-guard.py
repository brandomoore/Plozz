#!/usr/bin/env python3
"""Fail when a comment or doc names code, a file or a doc that no longer exists.

Checks identifiers in backticks and repository paths against the current code.
Prose words are out of scope: only names with internal capitals or underscores count.
"""
from pathlib import Path
import re
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
ALLOWLIST = ROOT / "tools/stale-names-allowlist.txt"
CODE_SUFFIXES = {".swift", ".py", ".sh", ".rb", ".yml", ".yaml", ".plist", ".entitlements", ".xcconfig",
                 ".json", ".c", ".h", ".m", ".java", ".js", ".resolved"}
WORD = re.compile(r"[A-Za-z_][A-Za-z0-9_]*")
SPAN = re.compile(r"`{1,2}([^`\n]+)`{1,2}")
COMMENT = re.compile(r"^\s*///?(.*)$")
REPO_PATH = re.compile(
    r"(?<![\w/.-])(?:\.\./)*((?:docs|Sources|tools|\.github|Tests|App)/[\w./+-]+\.(?:md|py|sh|swift|yml))")


def is_identifier(word):
    return len(word) > 5 and not word.endswith("_") and re.search(r"[a-z0-9][A-Z]|[A-Z]{2,}[a-z]|_", word) is not None


def tracked():
    output = subprocess.run(["git", "ls-files", "-z"], cwd=ROOT, check=True, capture_output=True).stdout
    names = [name for name in output.decode().split("\0") if name and (ROOT / name).is_file()]
    return {name: (ROOT / name) for name in names}


def findings(files, allowed=frozenset()):
    """Yield (file, line, name) for every reference with no matching code or file."""
    known, prose = set(allowed), []
    for name, path in files.items():
        known.update(WORD.findall(name))
        is_code = path.suffix in CODE_SUFFIXES or path.name in {"Fastfile", "Gemfile"}
        if path.suffix != ".md" and not is_code:
            continue
        notes = []
        for number, line in enumerate(path.read_text(errors="replace").splitlines(), 1):
            comment = COMMENT.match(line) if path.suffix == ".swift" else None
            if path.suffix == ".md" or comment:
                notes.append((number, comment[1] if comment else line))
            else:
                known.update(WORD.findall(line))
        prose.append((name, notes))
    for name, notes in prose:
        for number, line in notes:
            words = (word for span in SPAN.findall(line) for word in WORD.findall(span) if is_identifier(word))
            # xcodebuild strips TEST_RUNNER_ before the test sees the variable.
            missing = {word for word in words if word.removeprefix("TEST_RUNNER_") not in known}
            missing |= {target for target in REPO_PATH.findall(line) if target not in files and target not in allowed}
            for word in sorted(missing):
                yield name, number, word


def main():
    stale = list(findings(tracked(), frozenset(ALLOWLIST.read_text().split())))
    for name, number, word in stale:
        print(f"{name}:{number}: `{word}` doesn't exist")
    if stale:
        print(f"\n{len(stale)} stale reference(s). Delete or correct the sentence. For a real "
              f"outside name, add it to {ALLOWLIST.relative_to(ROOT)}.")
        return 1
    print("Stale names OK")
    return 0


if __name__ == "__main__":
    sys.exit(main())
