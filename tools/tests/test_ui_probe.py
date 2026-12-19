import importlib.util
import io
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import Mock, patch

spec = importlib.util.spec_from_file_location("ui_probe", Path(__file__).parents[1] / "ui-probe.py")
probe = importlib.util.module_from_spec(spec)
spec.loader.exec_module(probe)


class UIProbeTests(unittest.TestCase):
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
