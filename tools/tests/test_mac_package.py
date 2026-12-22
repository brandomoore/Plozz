import importlib.util
from datetime import datetime
from pathlib import Path
import plistlib
import tempfile
import unittest
from unittest.mock import patch


SPEC = importlib.util.spec_from_file_location(
    "mac_package", Path(__file__).resolve().parents[1] / "validate-mac-package.py")
PACKAGE = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(PACKAGE)


class MacPackageTests(unittest.TestCase):
    def test_direct_profile_must_authorize_the_existing_production_container(self):
        team = "ABCDE12345"
        claims = {
            "com.apple.application-identifier": team + ".com.thatcube.Plozz.Direct",
            "com.apple.developer.team-identifier": team,
            "com.apple.developer.icloud-container-identifiers": ["iCloud.com.thatcube.Plozz"],
            "com.apple.developer.icloud-container-environment": "Production",
            "com.apple.developer.aps-environment": "production",
            "com.apple.developer.icloud-services": "*",
            "com.apple.developer.ubiquity-kvstore-identifier": team + ".*",
        }
        profile = {"TeamIdentifier": [team], "Platform": ["OSX"], "ProvisionsAllDevices": True,
                   "ExpirationDate": datetime(2099, 1, 1), "Entitlements": claims,
                   "UUID": "abcdef01-1234-4567-89ab-123456789012"}
        with patch.object(PACKAGE.subprocess, "check_output", side_effect=lambda *a, **kw: plistlib.dumps(profile)):
            self.assertEqual(PACKAGE.direct_profile("fixture", team), profile["UUID"])
            for obj, key, value in [
                (profile, "ExpirationDate", datetime(2000, 1, 1)),
                (profile, "ProvisionsAllDevices", False),
                (claims, "com.apple.developer.icloud-container-identifiers", []),
                (claims, "com.apple.developer.icloud-container-identifiers", ["iCloud.com.thatcube.Plozz.Direct"]),
                (claims, "com.apple.developer.icloud-container-environment", "Development"),
                (claims, "com.apple.developer.aps-environment", "development"),
                (claims, "com.apple.application-identifier", team + ".com.thatcube.Plozz"),
            ]:
                with self.subTest(key=key, value=value), patch.dict(obj, {key: value}), self.assertRaises(ValueError):
                    PACKAGE.direct_profile("fixture", team)
        # A profile may allow wildcards; the executable must select actual services.
        with self.assertRaises(ValueError):
            PACKAGE.validate_cloud(claims, team)
        claims["com.apple.developer.icloud-services"] = ["CloudKit"]
        claims["com.apple.developer.ubiquity-kvstore-identifier"] = team + ".com.thatcube.Plozz"
        PACKAGE.validate_cloud(claims, team)

    def test_direct_image_is_isolated_and_cannot_carry_local_credentials(self):
        with tempfile.TemporaryDirectory() as directory:
            app = Path(directory) / "Plozz.app"
            widget = app / "Contents/PlugIns/PlozzMacWidgets.appex"
            identifier = "com.thatcube.Plozz.Direct"
            shared = {"com.apple.security.app-sandbox": True,
                      "com.apple.security.application-groups": ["ABCDE12345." + identifier]}
            claims = {app: {**shared, "com.apple.security.network.client": True,
                            "com.apple.security.network.server": True,
                            "com.apple.security.temporary-exception.mach-lookup.global-name":
                                [identifier + "-spks", identifier + "-spki"],
                            "com.apple.security.files.user-selected.read-only": True}, widget: shared}
            framework = app / "Contents/Frameworks/Sparkle.framework"
            framework.mkdir(parents=True)
            (framework / "Sparkle").touch()
            key = "A" * 43 + "="
            update = {"SUFeedURL": "https://raw.githubusercontent.com/brandomoore/Plozz/main/docs/mac-updates/arm64.xml",
                      "SUPublicEDKey": key, "SUEnableInstallerLauncherService": True,
                      "SUEnableAutomaticChecks": True, "SUAutomaticallyUpdate": False,
                      "SUVerifyUpdateBeforeExtraction": True, "SURequireSignedFeed": True}
            for bundle, suffix in [(app, ""), (widget, ".Widgets")]:
                (bundle / "Contents").mkdir(parents=True, exist_ok=True)
                (bundle / "Contents/Info.plist").write_bytes(plistlib.dumps(
                    {"CFBundleIdentifier": identifier + suffix, "LSMinimumSystemVersion": "15.0",
                     **(update if bundle == app else {})}))
            with patch.object(PACKAGE, "entitlements", side_effect=claims.__getitem__):
                PACKAGE.validate_direct(app, "", "", "arm64", key)
                with self.assertRaisesRegex(ValueError, "Sparkle"):
                    PACKAGE.validate_direct(app, "", "", "x86_64", key)
                with self.assertRaisesRegex(ValueError, "Sparkle"):
                    PACKAGE.validate_direct(app, "", "", "arm64", "B" * 43 + "=")
                with self.assertRaisesRegex(ValueError, "release identity"):
                    PACKAGE.validate_direct(app, "release/080", "80", "arm64", key)
                with self.assertRaisesRegex(ValueError, "CloudKit"):
                    PACKAGE.validate_direct(app, "", "", "arm64", key, "missing-cloud-capabilities")
                for bundle, field, value in [
                    (widget, "com.apple.security.application-groups", ["ABCDE12345.com.thatcube.Plozz"]),
                    (app, "com.apple.security.app-sandbox", False),
                    (app, "com.apple.developer.icloud-services", ["CloudKit"]),
                    (widget, "com.apple.security.get-task-allow", True),
                ]:
                    with self.subTest(key=field), patch.dict(claims[bundle], {field: value}), self.assertRaises(ValueError):
                        PACKAGE.validate_direct(app, "", "", "arm64", key)
                path = app / "Contents/Info.plist"
                original = plistlib.loads(path.read_bytes())
                for field in ("SUEnableAutomaticChecks", "SUAutomaticallyUpdate"):
                    path.write_bytes(plistlib.dumps({**original, field: not original[field]}))
                    with self.assertRaisesRegex(ValueError, "Sparkle"):
                        PACKAGE.validate_direct(app, "", "", "arm64", key)
                path.write_bytes(plistlib.dumps({**original, "TMDBBearerToken": "fixture"}))
                with self.assertRaisesRegex(ValueError, "local service configuration"):
                    PACKAGE.validate_direct(app, "", "", "arm64", key)

    def test_export_requires_the_selected_release_and_matching_sandboxed_widget(self):
        with tempfile.TemporaryDirectory() as directory:
            app = Path(directory) / "Payload/PlozzMac.app"
            widget = app / "Contents/PlugIns/PlozzMacWidgets.appex"
            identity = ("com.thatcube.Plozz", "2026.12.19", "80", "2026.12.19", "release/080")
            base = {"CFBundleSupportedPlatforms": ["MacOSX"], "CFBundleShortVersionString": identity[1],
                    "CFBundleVersion": identity[2]}
            host = dict(base, CFBundleIdentifier=identity[0], PlozzReleaseChannel="testflight",
                        PlozzReleaseVersion=identity[3], PlozzReleaseID=identity[4])
            extension = dict(base, CFBundleIdentifier=identity[0] + ".Widgets")
            for bundle, info in [(app, host), (widget, extension)]:
                (bundle / "Contents").mkdir(parents=True, exist_ok=True)
                (bundle / "Contents/Info.plist").write_bytes(plistlib.dumps(info))
            shared = {"com.apple.security.application-groups": ["ABCDE12345.com.thatcube.Plozz"],
                      "com.apple.security.app-sandbox": True}
            claims = {app: {**shared, "com.apple.developer.team-identifier": "ABCDE12345",
                            "com.apple.application-identifier": "ABCDE12345.com.thatcube.Plozz",
                            "com.apple.developer.aps-environment": "production",
                            "com.apple.developer.icloud-container-environment": "Production",
                            "com.apple.developer.icloud-services": ["CloudKit"],
                            "com.apple.developer.icloud-container-identifiers": ["iCloud.com.thatcube.Plozz"],
                            "com.apple.developer.ubiquity-kvstore-identifier": "ABCDE12345.com.thatcube.Plozz"},
                      widget: shared}
            with patch.object(PACKAGE, "entitlements", side_effect=claims.__getitem__):
                PACKAGE.validate_payload(app, *identity)
                path = app / "Contents/Info.plist"
                path.write_bytes(plistlib.dumps(dict(host, SUFeedURL="https://example.invalid/feed.xml")))
                with self.assertRaisesRegex(ValueError, "Sparkle"):
                    PACKAGE.validate_payload(app, *identity)
                path.write_bytes(plistlib.dumps(host))
                with self.assertRaisesRegex(ValueError, "PlozzReleaseID"):
                    PACKAGE.validate_payload(app, *identity[:-1], "release/081")
                for bundle, key, value in [
                    (app, "com.apple.developer.aps-environment", "development"),
                    (app, "com.apple.security.get-task-allow", True),
                    (widget, "com.apple.security.application-groups", ["ABCDE12345.com.thatcube.Plozz.Mac"]),
                ]:
                    with self.subTest(key=key), patch.dict(claims[bundle], {key: value}), self.assertRaises(ValueError):
                        PACKAGE.validate_payload(app, *identity)
                extension["CFBundleVersion"] = "79"
                (widget / "Contents/Info.plist").write_bytes(plistlib.dumps(extension))
                with self.assertRaisesRegex(ValueError, "CFBundleVersion"):
                    PACKAGE.validate_payload(app, *identity)
