"""Check the actual TestFlight installer payload, not just its Distribution XML."""

import argparse
from pathlib import Path
import plistlib
import subprocess
import tempfile


def entitlements(bundle):
    return plistlib.loads(subprocess.check_output(
        ["codesign", "-d", "--entitlements", "-", "--xml", str(bundle)],
        stderr=subprocess.PIPE, timeout=60,
    ))


def validate_payload(app, identifier, version, build, release_version, release_id):
    widgets = list((app / "Contents/PlugIns").glob("*.appex"))
    if len(widgets) != 1 or widgets[0].name != "PlozzMacWidgets.appex":
        raise ValueError("Expected one embedded Mac widget.")
    identity = {
        "CFBundleSupportedPlatforms": ["MacOSX"],
        "CFBundleVersion": build,
        "CFBundleShortVersionString": version,
    }
    host = entitlements(app)
    team = host.get("com.apple.developer.team-identifier")
    if not team or host.get("com.apple.application-identifier") != f"{team}.{identifier}":
        raise ValueError("Missing or mismatched Mac application identifier.")
    if (host.get("com.apple.developer.aps-environment") != "production"
            or host.get("com.apple.developer.icloud-container-environment") != "Production"
            or "CloudKit" not in host.get("com.apple.developer.icloud-services", [])
            or f"iCloud.{identifier}" not in host.get("com.apple.developer.icloud-container-identifiers", [])
            or host.get("com.apple.developer.ubiquity-kvstore-identifier") != f"{team}.{identifier}"):
        raise ValueError("Mac distribution requires production push and iCloud entitlements.")
    for bundle, claims in [(app, host), (widgets[0], entitlements(widgets[0]))]:
        info = plistlib.loads((bundle / "Contents/Info.plist").read_bytes())
        expected = dict(identity, CFBundleIdentifier=identifier if bundle == app else identifier + ".Widgets")
        if bundle == app:
            expected.update(PlozzReleaseChannel="testflight", PlozzReleaseVersion=release_version, PlozzReleaseID=release_id)
        elif any(key in claims for key in ("com.apple.developer.aps-environment", "com.apple.developer.icloud-services")):
            raise ValueError("The Mac widget must not claim app push or iCloud access.")
        for key, value in expected.items():
            if not value or info.get(key) != value:
                raise ValueError(f"{bundle.name}: {key} does not match the approved release.")
        if (claims.get("com.apple.security.app-sandbox") is not True
                or claims.get("com.apple.security.get-task-allow") or claims.get("get-task-allow")
                or claims.get("com.apple.security.application-groups") != [f"{team}.{identifier}"]):
            raise ValueError(f"{bundle.name}: invalid sandbox, debugger or widget group entitlements.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("package", type=Path)
    for key in ("identifier", "version", "build", "release_version", "release_id"):
        parser.add_argument(key)
    args = parser.parse_args()
    subprocess.run(["pkgutil", "--check-signature", args.package], check=True, timeout=60, stdout=subprocess.DEVNULL)
    with tempfile.TemporaryDirectory(prefix="plozz-pkg-") as directory:
        root = Path(directory) / "expanded"
        subprocess.run(["pkgutil", "--expand-full", args.package, root], check=True, timeout=300)
        apps = list(root.rglob("Payload/*.app"))
        if len(apps) != 1:
            raise ValueError("Expected exactly one installer application.")
        app = apps[0]
        subprocess.run(["codesign", "--verify", "--deep", "--strict", app], check=True, timeout=120)
        validate_payload(app, args.identifier, args.version, args.build, args.release_version, args.release_id)


if __name__ == "__main__":
    try:
        main()
    except (ValueError, OSError, subprocess.SubprocessError) as error:
        raise SystemExit(f"Mac package validation failed: {error}") from error
