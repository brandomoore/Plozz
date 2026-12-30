#!/usr/bin/env python3
"""Select a compatible Apple TV or iPhone on the CI runner."""

import argparse
import json
import subprocess
import sys


SDKS = {"appletvsimulator": ("tvOS", "Apple TV"), "iphonesimulator": ("iOS", "iPhone")}


def select_device(devices: dict, sdk_version: str, sdk: str = "appletvsimulator") -> tuple[str, str, str]:
    platform, family = SDKS[sdk]
    prefix = f"com.apple.CoreSimulator.SimRuntime.{platform}-"
    major = int(sdk_version.split(".")[0])
    candidates = []
    for runtime, items in devices["devices"].items():
        if not runtime.startswith(prefix):
            continue
        parts = runtime[len(prefix):].split("-")
        if not all(part.isdigit() for part in parts) or int(parts[0]) != major:
            continue
        # Older runtimes on the same image can be listed but fail to boot.
        version = tuple(map(int, parts))
        for device in items:
            name = device.get("name", "")
            if not device.get("isAvailable") or not device.get("udid") or not name.startswith(family):
                continue
            candidates.append((version, "1080p" in name, "4K" not in name, name, device["udid"], runtime))
    if not candidates:
        raise ValueError(f"No available {family} simulator for {platform} SDK {sdk_version}")
    newest = max(candidate[0] for candidate in candidates)
    _, _, _, name, identifier, runtime = min(candidate for candidate in candidates if candidate[0] == newest)
    return identifier, name, runtime


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--sdk", choices=SDKS, required=True)
    parser.add_argument("--sdk-version", required=True)
    args = parser.parse_args()
    try:
        result = subprocess.run(
            ["xcrun", "simctl", "list", "devices", "available", "--json"],
            capture_output=True, text=True, check=True, timeout=300,
        )
        identifier, name, runtime = select_device(json.loads(result.stdout), args.sdk_version, args.sdk)
    except (KeyError, ValueError, OSError, subprocess.SubprocessError) as error:
        print(f"CI simulator selection failed: {error}", file=sys.stderr)
        return 1
    print(f"Selected {runtime} for SDK {args.sdk_version}: {name} ({identifier})", file=sys.stderr)
    print(identifier)
    return 0


if __name__ == "__main__":
    sys.exit(main())
