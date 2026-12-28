"""Check the actual Mac app and widget in a TestFlight package or direct download."""

import argparse
from datetime import datetime, timezone
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import tempfile
from uuid import UUID


DIRECT_ID = "com.thatcube.Plozz.Direct"
CLOUD_CONTAINER = "iCloud.com.thatcube.Plozz"


def validate_cloud(claims, team, *, profile=False):
    services = claims.get("com.apple.developer.icloud-services")
    kv = claims.get("com.apple.developer.ubiquity-kvstore-identifier")
    if (claims.get("com.apple.application-identifier") != f"{team}.{DIRECT_ID}"
            or claims.get("com.apple.developer.team-identifier") != team
            or claims.get("com.apple.developer.icloud-container-identifiers") != [CLOUD_CONTAINER]
            or claims.get("com.apple.developer.icloud-container-environment") != "Production"
            or claims.get("com.apple.developer.aps-environment") != "production"
            or not (services == ["CloudKit"] or (profile and services == "*"))
            or not (kv == f"{team}.com.thatcube.Plozz" or (profile and kv == f"{team}.*"))):
        raise ValueError("Direct Mac signing must authorize Plozz's production CloudKit container, key-value store and push.")


def direct_profile(path, expected_team=None):
    profile = plistlib.loads(subprocess.check_output(
        ["security", "cms", "-D", "-i", str(path)], stderr=subprocess.PIPE, timeout=60))
    team, = profile["TeamIdentifier"]
    if (not re.fullmatch(r"[A-Z0-9]{10}", team) or (expected_team and team != expected_team)
            or profile.get("Platform") != ["OSX"] or profile.get("ProvisionsAllDevices") is not True
            or profile.get("ProvisionedDevices") or profile["Entitlements"].get("com.apple.security.get-task-allow")
            or profile["ExpirationDate"].replace(tzinfo=timezone.utc) <= datetime.now(timezone.utc)):
        raise ValueError("Expected an active Mac Developer ID provisioning profile.")
    validate_cloud(profile["Entitlements"], team, profile=True)
    UUID(profile["UUID"])
    return profile["UUID"]


def entitlements(bundle):
    return plistlib.loads(subprocess.check_output(
        ["codesign", "-d", "--entitlements", "-", "--xml", str(bundle)],
        stderr=subprocess.PIPE, timeout=60,
    ))


def validate_direct(app, release_id, build, arch, public_key, cloud_profile=None):
    identifier = DIRECT_ID
    widgets = list((app / "Contents/PlugIns").glob("*.appex"))
    if len(widgets) != 1 or widgets[0].name != "PlozzMacWidgets.appex":
        raise ValueError("Expected one embedded Mac widget.")
    if bool(release_id) != bool(build):
        raise ValueError("Supply both release ID and build for distribution.")
    host = entitlements(app)
    info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    mach = "com.apple.security.temporary-exception.mach-lookup.global-name"
    feed = f"https://raw.githubusercontent.com/brandomoore/Plozz/main/docs/mac-updates/{arch}.xml"
    if (info.get("SUFeedURL") != feed or info.get("SUPublicEDKey") != public_key
            or info.get("SUEnableAutomaticChecks") is not True or info.get("SUAutomaticallyUpdate") is not False
            or not re.fullmatch(r"[A-Za-z0-9+/]{43}=", public_key)
            or not all(info.get(key) is True for key in
                       ("SUEnableInstallerLauncherService", "SURequireSignedFeed", "SUVerifyUpdateBeforeExtraction"))
            or host.get(mach) != [identifier + "-spks", identifier + "-spki"]
            or not (app / "Contents/Frameworks/Sparkle.framework/Sparkle").is_file()):
        raise ValueError("Invalid direct Sparkle configuration.")
    groups = host.get("com.apple.security.application-groups", [])
    if len(groups) != 1 or not re.fullmatch(r"[A-Z0-9]{10}\." + re.escape(identifier), groups[0]):
        raise ValueError("Expected the isolated direct-download widget group.")
    team = groups[0].split(".")[0]
    if release_id and not cloud_profile:
        raise ValueError("Direct release identity requires a Developer ID profile.")
    if cloud_profile:
        validate_cloud(host, team)
        if direct_profile(app / "Contents/embedded.provisionprofile", team) != cloud_profile:
            raise ValueError("The embedded Developer ID profile differs from the selected profile.")
    for key in ("network.client", "network.server", "files.user-selected.read-only"):
        if host.get("com.apple.security." + key) is not True:
            raise ValueError(f"Missing sandbox capability: {key}")
    for bundle, claims in [(app, host), (widgets[0], entitlements(widgets[0]))]:
        info = plistlib.loads((bundle / "Contents/Info.plist").read_bytes())
        if bundle != app and (mach in claims or "SUFeedURL" in info):
            raise ValueError("The widget must not contain an updater.")
        expected = identifier if bundle == app else identifier + ".Widgets"
        if (info.get("CFBundleIdentifier") != expected or info.get("LSMinimumSystemVersion") != "15.0"
                or claims.get("com.apple.security.app-sandbox") is not True
                or claims.get("com.apple.security.application-groups") != groups
                or claims.get("com.apple.security.get-task-allow") or claims.get("get-task-allow")
                or ((bundle != app or not cloud_profile) and any(
                    key.startswith(("com.apple.developer.icloud", "com.apple.developer.ubiquity"))
                    or key.endswith("aps-environment") for key in claims))):
            raise ValueError(f"{bundle.name}: invalid direct-download identity or capabilities.")
        if any(value and key.endswith(("ClientID", "Secret", "APIKey", "BearerToken", "ProxyBaseURL", "DSN"))
               for key, value in info.items()):
            raise ValueError("Direct download contains local service configuration.")
        if bundle == app and (info.get("PlozzReleaseID", "") != release_id
                              or info.get("PlozzReleaseChannel", "") != ("production" if release_id else "")):
            raise ValueError("Wrong direct-download release identity.")
        if cloud_profile:
            if release_id and info.get("CFBundleVersion") != build:
                raise ValueError(f"{bundle.name}: unexpected build.")
            subprocess.run(["codesign", "--verify", "--strict", "-R",
                            f'=anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.13] exists and certificate leaf[subject.OU] = "{team}"',
                            bundle], check=True, timeout=60)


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
        if ("SUFeedURL" in info or "SUPublicEDKey" in info
                or (bundle / "Contents/Frameworks/Sparkle.framework").exists()
                or "com.apple.security.temporary-exception.mach-lookup.global-name" in claims):
            raise ValueError("Store packages must not include Sparkle.")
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
    if sys.argv[1:2] == ["--direct-profile"]:
        parser.add_argument("--direct-profile", type=Path, required=True)
        print(direct_profile(parser.parse_args().direct_profile))
        return
    if sys.argv[1:2] == ["--direct"]:
        parser.add_argument("--direct", nargs=3, required=True, metavar=("APP", "RELEASE_ID", "BUILD"))
        parser.add_argument("--arch", choices=("arm64", "x86_64"), required=True)
        parser.add_argument("--public-key", required=True)
        parser.add_argument("--cloud-profile")
        args = parser.parse_args()
        app, release_id, build = args.direct
        validate_direct(Path(app), release_id, build, args.arch, args.public_key, args.cloud_profile)
        return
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
