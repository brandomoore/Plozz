#!/usr/bin/env python3
"""Export the newest installed release Xcode for subsequent Actions steps."""

from pathlib import Path
import re
import sys


def release_xcode(applications: Path) -> Path:
    releases = {}
    for app in applications.glob("Xcode_*.app"):
        # The runner also provides plain version aliases for release candidates.
        canonical = app.resolve()
        match = re.fullmatch(r"Xcode_(\d+(?:\.\d+){0,2})\.app", canonical.name)
        if not match:
            continue
        version = tuple(map(int, match[1].split(".")))
        developer = canonical / "Contents/Developer"
        if version >= (27,) and (developer / "usr/bin/xcodebuild").is_file():
            releases[version] = developer
    if not releases:
        raise ValueError("No release Xcode 27+ installed on the runner")
    return releases[max(releases)]


if __name__ == "__main__":
    try:
        print(f"DEVELOPER_DIR={release_xcode(Path('/Applications'))}")
    except ValueError as error:
        sys.exit(str(error))
