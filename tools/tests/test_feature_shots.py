import importlib.util
from concurrent.futures import ThreadPoolExecutor
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import Mock, patch

from PIL import Image, ImageDraw

TOOLS = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location("feature_shots", TOOLS / "feature-shots.py")
shots = importlib.util.module_from_spec(spec)
with patch.object(sys, "path", [str(TOOLS), *sys.path]):
    spec.loader.exec_module(shots)


class FeatureShotsTests(unittest.TestCase):
    def test_named_routes_require_a_real_postcondition_on_each_selected_platform(self):
        recipe = {"tv": ["navigation", "focus Home"], "mobile": ["settings", "tap Appearance", "wait Cards"],
                  "duo": ["cards", "wait card-label-customization"]}
        targets = shots.routes(recipe, ["tv", "iphone", "ipad", "duo"])
        self.assertEqual(targets["ipad"], targets["iphone"])
        self.assertEqual(targets["duo"][0], "cards")
        with self.assertRaisesRegex(ValueError, "mac"):
            shots.routes(recipe, ["mac"])
        for invalid in (["settings", "tap Appearance"], ["settings", "wait Cards\nquit"], ["other", "wait Cards"]):
            with self.assertRaises(ValueError):
                shots.routes({"mobile": invalid}, ["iphone"])

    def test_disposable_destination_is_removed_even_after_a_failed_capture(self):
        identifier = "11111111-2222-3333-4444-555555555555"
        runtime = "com.apple.CoreSimulator.SimRuntime.iOS-27-2"
        inventory = [{"identifier": runtime, "version": "27.2", "isAvailable": True,
                      "supportedDeviceTypes": [{"identifier": "com.apple.CoreSimulator.SimDeviceType.iPhone-Duo"}]}]
        unrelated = {"identifier": "other", "version": "99.0", "isAvailable": True, "supportedDeviceTypes": []}
        devices = {"devices": {runtime: [{"udid": identifier, "state": "Booted"}]}}
        with patch.object(shots, "simctl", side_effect=[identifier, "", shots.json.dumps(devices), "", ""]) as simctl, \
                ThreadPoolExecutor(max_workers=1) as pool:
            with self.assertRaisesRegex(RuntimeError, "interrupted"):
                with shots.owned("duo", [unrelated, *inventory], pool) as (_, boot):
                    boot.result()
                    raise RuntimeError("interrupted")
        self.assertEqual(simctl.call_args_list[0].args[-1], runtime)
        self.assertEqual([call.args for call in simctl.call_args_list[-2:]],
                         [("shutdown", identifier), ("delete", identifier)])

    def test_capture_waits_for_matching_pixels_and_preserves_native_source(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            frames = []
            for index, color in enumerate(["red", "white"]):
                path = root / f"{index}.jpg"
                image = Image.new("RGB", (320, 440))
                ImageDraw.Draw(image).rectangle((40, 40, 260, 240), fill=color)
                image.save(path)
                frames.append({"width": 320, "height": 440, "jpeg": str(path)})
            execute = Mock(side_effect=[{"found": "Cards"}, *frames, frames[1]])
            with patch.object(shots.time, "sleep"):
                result = shots.capture(root, "iphone", ["wait Cards"], execute)
            self.assertEqual((root / result["file"]).read_bytes(), (root / "1.jpg").read_bytes())
            self.assertEqual(execute.call_count, 4)
            with self.assertRaisesRegex(ValueError, "did not confirm"):
                shots.capture(root, "ipad", ["wait Cards"], Mock(return_value={"found": "Home"}))
            self.assertFalse((root / "ipad.jpg").exists())
            blank = root / "blank.jpg"
            Image.new("RGB", (320, 440)).save(blank)
            with self.assertRaisesRegex(ValueError, "Blank"):
                shots.sample(blank)

    def test_reject_wrong_or_stale_live_target_before_any_client_command(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp).resolve()
            run = root / "run-example"
            run.mkdir()
            (run / "session.json").write_text('{"platform":"ipad","fixture":"appearance"}')
            (run / "source.json").write_text('{"head":"old"}')
            with patch.object(shots.probe, "RUNS", root), patch.object(Path, "is_socket", return_value=True), \
                    patch.object(shots.probe, "send") as send:
                for key in ("iphone", "ipad"):
                    with self.assertRaises(ValueError):
                        shots.live_capture(root, key, ["appearance", "wait Cards"], run.name, {"head": "new"})
                send.assert_not_called()
