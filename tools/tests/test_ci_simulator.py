import importlib.util
from pathlib import Path
import unittest


SPEC = importlib.util.spec_from_file_location(
    "ci_simulator", Path(__file__).resolve().parents[1] / "select-ci-simulator.py"
)
MODULE = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(MODULE)


class CISimulatorTests(unittest.TestCase):
    def device(self, identifier, name="Apple TV 4K", available=True):
        return {"udid": identifier, "name": name, "isAvailable": available}

    def test_selects_sdk_runtime_not_first_or_booted_older_runtime(self):
        devices = {"devices": {
            "com.apple.CoreSimulator.SimRuntime.tvOS-18-5": [
                self.device("old") | {"state": "Booted"}
            ],
            "com.apple.CoreSimulator.SimRuntime.tvOS-26-2": [self.device("matching")],
        }}
        self.assertEqual(MODULE.select_device(devices, "26.2")[0], "matching")

    def test_prefers_full_size_4k_over_1080p_variant(self):
        devices = {"devices": {"com.apple.CoreSimulator.SimRuntime.tvOS-26-2": [
            self.device("unavailable", "Apple TV 4K (at 1080p)", False),
            self.device("regular"),
            self.device("preferred1080", "Apple TV 4K (at 1080p)"),
        ]}}
        self.assertEqual(MODULE.select_device(devices, "26.2")[0], "regular")

    def test_newest_available_runtime_wins_over_exact_sdk_runtime(self):
        devices = {"devices": {
            "com.apple.CoreSimulator.SimRuntime.tvOS-27-0": [self.device("broken")],
            "com.apple.CoreSimulator.SimRuntime.tvOS-27-2": [self.device("healthy")],
        }}
        self.assertEqual(MODULE.select_device(devices, "27.0")[0], "healthy")

    def test_iphone_ignores_tablets_other_platforms_and_incompatible_runtime_majors(self):
        devices = {"devices": {
            "com.apple.CoreSimulator.SimRuntime.tvOS-27-2": [self.device("tv")],
            "com.apple.CoreSimulator.SimRuntime.iOS-28-0": [self.device("future", "iPhone 19")],
            "com.apple.CoreSimulator.SimRuntime.iOS-27-0": [self.device("older", "iPhone 17")],
            "com.apple.CoreSimulator.SimRuntime.iOS-27-2": [
                self.device("pad", "iPad Pro"), self.device("dead", "iPhone 16", False),
                self.device("phone", "iPhone 18 Pro"),
            ],
        }}
        self.assertEqual(MODULE.select_device(devices, "27.2", "iphonesimulator")[0], "phone")
        self.assertEqual(MODULE.select_device(devices, "27.2", "appletvsimulator")[0], "tv")

    def test_patch_release_precedes_device_preferences(self):
        devices = {"devices": {
            "com.apple.CoreSimulator.SimRuntime.tvOS-27-2": [self.device("old")],
            "com.apple.CoreSimulator.SimRuntime.tvOS-27-2-1": [self.device("new", "Apple TV")],
        }}
        self.assertEqual(MODULE.select_device(devices, "27.2")[0], "new")

    def test_iphone_requires_an_available_phone_with_an_identifier(self):
        with self.assertRaisesRegex(ValueError, "No available iPhone simulator"):
            MODULE.select_device({"devices": {
                "com.apple.CoreSimulator.SimRuntime.iOS-27-2": [
                    self.device("pad", "iPad Air"), self.device("", "iPhone 17"),
                ],
                "com.apple.CoreSimulator.SimRuntime.iOS-26-5": [self.device("old", "iPhone 17")],
            }}, "27.2", "iphonesimulator")

    def test_missing_apple_tv_runtime_fails(self):
        with self.assertRaisesRegex(ValueError, "No available Apple TV simulator"):
            MODULE.select_device({"devices": {
                "com.apple.CoreSimulator.SimRuntime.tvOS-18-5": [self.device("old", "iPhone")]
            }}, "26.2")

    def test_unavailable_or_non_tv_devices_are_rejected(self):
        with self.assertRaises(ValueError):
            MODULE.select_device({"devices": {
                "com.apple.CoreSimulator.SimRuntime.tvOS-26-2": [
                    self.device("off", available=False),
                    self.device("phone", "iPhone"),
                ]
            }}, "26.2")


if __name__ == "__main__":
    unittest.main()
