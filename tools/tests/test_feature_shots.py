import importlib.util
from concurrent.futures import ThreadPoolExecutor
from contextlib import contextmanager
import json
import os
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
    def test_five_target_review_retires_serial_hosts_and_shares_direct_mobile_build(self):
        active = set()
        builds = []
        booting = set()

        @contextmanager
        def owned(key, runtimes, pool):
            self.assertFalse(booting, "Wait for readiness before creating another simulator")
            active.add(key)
            booting.add(key)
            try:
                yield key, Mock(result=lambda: booting.remove(key))
            finally:
                active.remove(key)

        def group(directory, targets, devices, regen, pool, video):
            self.assertEqual(active, set(devices))
            builds.append(list(devices))
            return {key: {"file": key} for key in devices}

        def start(args):
            builds.append([args.platform])
            self.assertEqual(active, {"tv" if args.platform == "mac" else args.platform})
            args.commands(Mock(), Path("run"))

        targets = shots.routes({"tv": ["playback", "focus Autoplay next episode"],
                                "mobile": ["appearance", "tap appearance-artwork", "wait artwork-preset-library"],
                                "mac": ["controls", "wait show-username"]}, shots.PLATFORMS)
        with patch.object(shots, "owned", owned), patch.object(shots, "simctl", return_value='{"runtimes":[]}'), \
                patch.object(shots, "simulator_group", group), patch.object(shots.probe, "start", start), \
                patch.object(shots.probe, "destination", side_effect=lambda key, device: device), \
                patch.object(shots.probe, "reserve"), patch.object(shots, "capture", return_value={"file": "image"}):
            result = shots.fresh(Path("review"), targets, {}, False, True)
        self.assertEqual(set(result), set(shots.PLATFORMS))
        self.assertEqual(builds, [["mac"], ["tv"], ["duo"], ["iphone", "ipad"]])
        self.assertFalse(active)
        self.assertFalse(booting)

    def test_choose_xctest_for_duo_input_but_not_simple_captures(self):
        route = ["appearance", "tap appearance-artwork", "wait artwork-preset-library"]
        self.assertTrue(shots.needs_xctest("duo", route))
        self.assertTrue(shots.needs_xctest("ipad", ["settings", "swipe up", "wait Support"]))
        self.assertFalse(shots.needs_xctest("duo", ["playback", "wait Autoplay next episode"]))
        self.assertFalse(shots.needs_xctest("iphone", route))

    def test_video_does_not_replay_input_and_cleans_up_temporary_frames(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp).resolve()
            run = root / "run-test"
            run.mkdir()
            commands = []

            def execute(command):
                commands.append(command)
                if command != "jpeg":
                    return {"found": "Artwork"}
                frame = run / f"{len(commands)}.jpg"
                image = Image.new("RGB", (128, 128))
                ImageDraw.Draw(image).rectangle((30, 30, 60, 90), fill="white")
                image.save(frame)
                return {"jpeg": str(frame), "width": 128, "height": 128}

            def encode(args, **kwargs):
                self.assertIn("-an", args)
                timeline = args[args.index("-i") + 1].read_text()
                self.assertIn("duration", timeline)
                args[-1].write_bytes(b"encoded")

            with patch.object(shots.time, "monotonic", side_effect=(i * 0.05 for i in range(500))), \
                    patch.object(shots.time, "sleep"), patch.object(shots.subprocess, "run", side_effect=encode):
                result = shots.capture(root, "iphone", ["tap Artwork", "wait Artwork"], execute, run)
            self.assertEqual(commands.count("tap Artwork"), 1)
            self.assertGreater(result["video"]["samples"], 2)
            self.assertFalse(list(root.glob("frames-*")))
            self.assertEqual(len(list(run.glob("*.jpg"))), 2)

    def test_video_rejects_a_frame_from_another_session_without_moving_it(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp).resolve()
            other = root / "1.jpg"
            other.write_bytes(b"not our frame")
            with self.assertRaisesRegex(ValueError, "frame path"):
                shots.capture(root, "mac", ["wait Cards"], Mock(return_value={"jpeg": str(other)}), root / "run-a")
            self.assertEqual(other.read_bytes(), b"not our frame")
            self.assertFalse(list(root.glob("frames-*")))

    def test_one_off_routes_select_only_declared_targets(self):
        route = ["iphone", "appearance", "tap appearance-artwork", "wait artwork-preset-library"]
        title, targets = shots.resolve_routes("Artwork", {}, None, [route], False)
        self.assertEqual(title, "Artwork")
        self.assertEqual(targets, {"iphone": route[1:]})
        recipe = {"Artwork": {"title": title, "mobile": route[1:]}}
        self.assertEqual(set(shots.resolve_routes(title, recipe, None, None, False)[1]), {"iphone", "ipad", "duo"})
        with self.assertRaisesRegex(ValueError, "mac"):
            shots.resolve_routes(title, recipe, ["iphone", "mac"], None, False)
        with self.assertRaisesRegex(ValueError, "unique"):
            shots.resolve_routes(title, {}, None, [route, route], False)

    def test_standalone_view_needs_neither_a_saved_recipe_nor_tv_focus(self):
        _, targets = shots.resolve_routes("tracker-status", {}, ["tv", "mac"], None, True)
        self.assertEqual(targets, {"tv": ["view.tracker-status", "wait view.tracker-status"],
                                   "mac": ["view.tracker-status", "wait view.tracker-status"]})
        for name in ("", "--other-fixture", "../app", "foo:bar", "foo\nquit"):
            with self.assertRaises(ValueError):
                shots.resolve_routes(name, {}, ["mac"], None, True)

    def test_small_isolated_view_is_not_blank_or_stable_while_changing(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            frames = []
            for index, offset in enumerate((0, 60)):
                path = root / f"{index}.jpg"
                image = Image.new("RGB", (1920, 1080), "black")
                ImageDraw.Draw(image).rectangle((900 + offset, 540, 925 + offset, 547), fill="white")
                image.save(path)
                frames.append({"width": 1920, "height": 1080, "jpeg": str(path)})
            execute = Mock(side_effect=[{"found": "badge"}, *frames, frames[1]])
            with patch.object(shots.time, "sleep"):
                shots.capture(root, "tv", ["wait badge"], execute)
            self.assertEqual((root / "tv.jpg").read_bytes(), (root / "1.jpg").read_bytes())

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
        with patch.dict(os.environ, {"PLOZZ_SIM_POOL": "0"}), \
                patch.object(shots, "simctl", side_effect=[identifier, "", shots.json.dumps(devices), "", ""]) as simctl, \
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

    def test_warm_pool_reuses_existing_simulator_and_terminates_host_without_deleting(self):
        identifier = "22222222-3333-4444-5555-666666666666"
        runtime = "com.apple.CoreSimulator.SimRuntime.tvOS-27-0"
        kind = "com.apple.CoreSimulator.SimDeviceType.Apple-TV-4K-3rd-generation-4K"
        inventory = [{"identifier": runtime, "version": "27.0", "isAvailable": True,
                      "supportedDeviceTypes": [{"identifier": kind}]}]
        devices = {"devices": {runtime: [{
            "udid": identifier,
            "name": "Plozz-Pool-tv-0",
            "deviceTypeIdentifier": kind,
            "isAvailable": True,
            "state": "Booted",
        }]}}
        with tempfile.TemporaryDirectory() as tmp:
            clean_env = {k: v for k, v in os.environ.items() if k not in ("CI", "GITHUB_ACTIONS", "PLOZZ_SIM_POOL")}
            clean_env["PLOZZ_SIM_POOL_DIR"] = tmp
            with patch.dict(os.environ, clean_env, clear=True), \
                    patch.object(shots, "simctl", side_effect=[json.dumps(devices), ""]) as simctl, \
                    patch.object(shots.subprocess, "run") as sub_run, \
                    ThreadPoolExecutor(max_workers=1) as pool:
                with shots.owned("tv", inventory, pool) as (dev, boot):
                    self.assertEqual(dev, identifier)
                    boot.result()
            calls = [call.args for call in simctl.call_args_list]
            self.assertEqual(calls, [("list", "devices", "-j"), ("bootstatus", identifier, "-b")])
            sub_run.assert_called_once_with(
                ["xcrun", "simctl", "terminate", identifier, shots.probe.TV_HOST],
                capture_output=True,
                timeout=15,
                check=False,
            )

    def test_warm_pool_opt_out_uses_ephemeral_create_and_delete(self):
        identifier = "33333333-4444-5555-6666-777777777777"
        runtime = "com.apple.CoreSimulator.SimRuntime.iOS-27-0"
        kind = "com.apple.CoreSimulator.SimDeviceType.iPhone-17"
        inventory = [{"identifier": runtime, "version": "27.0", "isAvailable": True,
                      "supportedDeviceTypes": [{"identifier": kind}]}]
        devices = {"devices": {runtime: [{"udid": identifier, "state": "Booted"}]}}
        for override in ({"PLOZZ_SIM_POOL": "0"}, {"CI": "true"}):
            with self.subTest(override=override):
                clean_env = {k: v for k, v in os.environ.items() if k not in ("CI", "GITHUB_ACTIONS", "PLOZZ_SIM_POOL")}
                clean_env.update(override)
                with patch.dict(os.environ, clean_env, clear=True), \
                        patch.object(shots, "simctl", side_effect=[identifier, "", json.dumps(devices), "", ""]) as simctl, \
                        ThreadPoolExecutor(max_workers=1) as pool:
                    with shots.owned("iphone", inventory, pool) as (dev, boot):
                        self.assertEqual(dev, identifier)
                        boot.result()
                verbs = [call.args[0] for call in simctl.call_args_list]
                self.assertEqual(verbs, ["create", "bootstatus", "list", "shutdown", "delete"])
