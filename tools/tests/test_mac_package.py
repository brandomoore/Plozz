import importlib.util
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
