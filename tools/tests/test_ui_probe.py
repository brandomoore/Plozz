import importlib.util
import io
import json
from pathlib import Path
import plistlib
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import Mock, patch

spec = importlib.util.spec_from_file_location("ui_probe", Path(__file__).parents[1] / "ui-probe.py")
probe = importlib.util.module_from_spec(spec)
spec.loader.exec_module(probe)


class UIProbeTests(unittest.TestCase):
    def test_simulator_ax_override_restores_the_original_type_on_failure(self):
        key = "ApplicationAccessibilityEnabled"
        for off, expected in [(0, ["-int", "0"]), (False, ["-bool", "NO"])]:
            replies = [plistlib.dumps({key: value, "AccessibilityEnabled": True}) for value in (off, True, True, off)]
            with self.subTest(kind=type(off)), patch.object(probe.subprocess, "check_output", side_effect=replies), \
                    patch.object(probe.subprocess, "run") as write:
                with self.assertRaisesRegex(ValueError, "guard failed"):
                    with probe.simulator_accessibility("owned"):
                        raise ValueError("guard failed")
                prefix = ["xcrun", "simctl", "spawn", "owned", "defaults", "write", "com.apple.Accessibility", key]
                self.assertEqual([call.args[0] for call in write.call_args_list],
                                 [prefix + ["-bool", "YES"], prefix + expected])

    def test_simulator_ax_leaves_enabled_settings_alone(self):
        domain = {"ApplicationAccessibilityEnabled": True, "AccessibilityEnabled": 1}
        with patch.object(probe.subprocess, "check_output", return_value=plistlib.dumps(domain)), \
                patch.object(probe.subprocess, "run") as write:
            with probe.simulator_accessibility("owned"):
                pass
            write.assert_not_called()

    def test_simulator_ax_removes_only_settings_materialized_by_first_attach(self):
        domain = "com.apple.Accessibility"
        key = "ApplicationAccessibilityEnabled"
        both = {key: True, "AccessibilityEnabled": 1}
        replies = [plistlib.dumps(values) for values in ({}, {key: True}, both, both, {"AccessibilityEnabled": 1}, {})]
        with patch.object(probe.subprocess, "check_output", side_effect=replies), \
                patch.object(probe.subprocess, "run") as write:
            with probe.simulator_accessibility("owned"):
                pass
            self.assertEqual(write.call_count, 4)
            self.assertEqual([c.args[0][-3:] for c in write.call_args_list[-2:]],
                             [["delete", domain, key], ["delete", domain, "AccessibilityEnabled"]])

    def test_tv_routes_whole_batch_before_input_and_keeps_xctest_for_png_and_tree(self):
        with tempfile.TemporaryDirectory() as directory:
            env = {"PLOZZ_JPEG_PREFIX": directory}
            args = SimpleNamespace(platform="tv", xctest=False, commands=["right"])
            with patch("sys.stderr", new_callable=io.StringIO) as log:
                self.assertFalse(probe.use_direct_simulator(args, env))
                self.assertIn("jpeg-turbo", log.getvalue())
            for name in ("include/turbojpeg.h", "lib/libturbojpeg.a"):
                path = Path(directory) / name
                path.parent.mkdir()
                path.touch()
            self.assertTrue(probe.use_direct_simulator(args, env))
            args.commands = ["right until Row 0 Item 2", "tile"]
            self.assertTrue(probe.use_direct_simulator(args, env))
            args.commands.append("tree")
            with self.assertRaisesRegex(ValueError, "Cannot mix"):
                probe.use_direct_simulator(args, env)
            args.commands = ["wait view.tracker-status", "jpeg"]
            self.assertTrue(probe.use_direct_simulator(args, env))
            for operation in ("shot", "tree", "read Home"):
                args.commands = ["left", operation]
                self.assertFalse(probe.use_direct_simulator(args, env))
            args.commands = []
            args.xctest = True
            self.assertFalse(probe.use_direct_simulator(args, env))
            args.xctest = False
            args.platform = "mac"
            self.assertFalse(probe.use_direct_simulator(args, env))
            for platform in ("iphone", "ipad", "duo"):
                args.platform = platform
                args.commands = ["tap Appearance", "wait Cards", "read Cards", "tile Cards", "jpeg"]
                self.assertTrue(probe.use_direct_simulator(args, env))
                args.commands.append("swipe up")
                with self.assertRaisesRegex(ValueError, "Cannot mix"):
                    probe.use_direct_simulator(args, env)
                for operation in ("swipe right", "tree", "shot"):
                    args.commands = ["tap Appearance", operation]
                    self.assertFalse(probe.use_direct_simulator(args, env))

    @patch.object(probe, "report")
    @patch.object(probe.select, "select", return_value=([1], [], []))
    def test_mobile_attach_and_failed_toggle_are_not_replayed(self, select_ready, report):
        bridge = SimpleNamespace(stdin=io.BytesIO(), stdout=io.BytesIO(
            b'{"found":"Appearance"}\n{"error":"Switch did not change"}\n'))
        with tempfile.TemporaryDirectory() as directory, self.assertRaisesRegex(ValueError, "did not change"):
            probe.serve_simulator(None, Path(directory), bridge, ["attach", "toggle setting", "tap next"])
        self.assertEqual(bridge.stdin.getvalue(), b"attach\ntoggle setting\n")

    def test_mac_image_transport_preserves_both_formats(self):
        with tempfile.TemporaryDirectory() as directory:
            stream = io.BytesIO(b'{"image":"AQI=","format":"jpeg"}\n{"image":"AwQ="}\n')
            run = Path(directory)
            for i, (kind, expected) in enumerate([("jpeg", b"\x01\x02"), ("png", b"\x03\x04")]):
                result = probe.test_command(run, Mock(), stream, i, kind.encode())
                self.assertEqual(Path(result[kind]).read_bytes(), expected)
                self.assertNotIn("image", result)

    @patch.object(probe, "report")
    @patch.object(probe.select, "select", return_value=([1], [], []))
    def test_direct_guard_failure_does_not_send_following_select(self, select_ready, report):
        bridge = SimpleNamespace(stdin=io.BytesIO(), stdout=io.BytesIO(
            b'{"label":"Home"}\n{"error":"Did not reach Settings in 5 presses"}\n'))
        with tempfile.TemporaryDirectory() as directory, self.assertRaisesRegex(ValueError, "5 presses"):
            probe.serve_simulator(None, Path(directory), bridge, ["down until Settings", "select"])
        self.assertEqual(bridge.stdin.getvalue(), b"attach\ndown until Settings\n")

    def test_direct_timeout_never_reports_success(self):
        with patch.object(probe.select, "select", return_value=([], [], [])):
            with self.assertRaisesRegex(ValueError, "do not replay"):
                probe.bridge_response(Mock(), 1)

    @patch.object(probe, "report")
    def test_batch_stops_on_a_failed_assertion_before_the_next_input(self, report):
        with tempfile.TemporaryDirectory() as directory:
            run = Path(directory)
            connection = Mock()
            stream = io.BytesIO(b'{"focus":"Home"}\n{"error":"Missing: Settings"}\n')
            with self.assertRaisesRegex(ValueError, "Missing: Settings"):
                probe.drive(run, connection, stream, ["left", "focus Settings", "select", "quit"])
            self.assertEqual(connection.sendall.call_count, 2)
            self.assertEqual(json.loads((run / "2.json").read_text())["error"], "Missing: Settings")
            self.assertFalse((run / "3.txt").exists())

    @patch.object(probe.subprocess, "check_output")
    def test_duo_cannot_be_mislabeled_as_an_ordinary_iphone(self, devices):
        udid = "11111111-2222-3333-4444-555555555555"
        device = {"udid": udid, "state": "Booted", "deviceTypeIdentifier": "com.apple.CoreSimulator.SimDeviceType.iPhone-Duo"}
        devices.return_value = json.dumps({"devices": {"com.apple.CoreSimulator.SimRuntime.iOS-27-2": [device]}})
        self.assertEqual(probe.destination("duo", udid), udid)
        with self.assertRaises(ValueError):
            probe.destination("iphone", udid)

    @patch.object(probe.subprocess, "check_output")
    def test_only_the_requested_booted_simulator_family_is_accepted(self, devices):
        udid = "11111111-2222-3333-4444-555555555555"
        ipad = {"udid": udid, "state": "Booted", "deviceTypeIdentifier": "com.apple.CoreSimulator.SimDeviceType.iPad-Pro"}
        runtime = "com.apple.CoreSimulator.SimRuntime.iOS-26-2"
        devices.return_value = json.dumps({"devices": {runtime: [ipad]}})
        self.assertEqual(probe.destination("ipad", udid), udid)
        for platform in ("iphone", "tv", "mac"):
            with self.subTest(platform=platform), self.assertRaises(ValueError):
                probe.destination(platform, udid)
        ipad["state"] = "Shutdown"
        devices.return_value = json.dumps({"devices": {runtime: [ipad]}})
        with self.assertRaises(ValueError):
            probe.destination("ipad", udid)
        with self.assertRaises(ValueError):
            probe.destination("ipad", "booted")

    def test_never_replay_an_uncertain_command_or_continue_after_failure(self):
        with tempfile.TemporaryDirectory() as directory:
            run = Path(directory)
            (run / "fixture").write_text("settings")
            (run / "ready.json").touch()
            (run / "1.txt").write_text("tap settings-category-appearance")
            for outcome in (None, {"error": "not hittable"}, {"closed": True}):
                if outcome:
                    (run / "1.json").write_text(json.dumps(outcome))
                with self.subTest(outcome=outcome), self.assertRaises(ValueError):
                    probe.send(run, ["shot"])
                self.assertFalse((run / "2.txt").exists())

    @patch.object(probe, "report")
    def test_separate_clients_continue_the_same_sequence(self, report):
        with tempfile.TemporaryDirectory() as directory:
            run = Path(directory)
            (run / "fixture").write_text("navigation")
            (run / "ready.json").touch()

            def respond(_):
                request = max(run.glob("*.txt"))
                request.with_suffix(".json").write_text(json.dumps({"focus": request.read_text()}))

            with patch.object(probe.time, "sleep", side_effect=respond):
                probe.send(run, ["left", "down"])
                probe.send(run, ["focus Music"])
            self.assertEqual([call.kwargs["focus"] for call in report.call_args_list],
                             ["left", "down", "focus Music"])
