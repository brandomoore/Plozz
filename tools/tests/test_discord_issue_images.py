"""Offline coverage for the local Discord media reader."""

from contextlib import redirect_stdout
import io
import json
from pathlib import Path
import runpy
import shutil
import subprocess
import tempfile
import unittest
from unittest.mock import Mock, patch


READER = runpy.run_path(str(Path(__file__).resolve().parents[1] / "discord-issue-images.py"))
BRIDGE = READER["BRIDGE"]


class DiscordImageTests(unittest.TestCase):
    def test_original_video_is_unchanged_and_sampling_is_opt_in(self):
        thread = "1556500000000000001"
        url = f"https://cdn.discordapp.com/attachments/{thread}/456/recording.mp4"
        body = BRIDGE["managed_body"](BRIDGE["marker"]("report", thread, thread), f"- [video](<{url}>)")
        issue = json.dumps({"body": body, "user": {"login": BRIDGE["GITHUB_BOT"]}})
        data = b"\x00\x00\x00\x14ftypisom"
        for options in ([], ["--preview"]):
            sample = Mock()
            with tempfile.TemporaryDirectory() as folder, patch("tempfile.mkdtemp", return_value=folder), \
                    patch("sys.argv", ["reader", "177", *options]), \
                    patch("subprocess.check_output", side_effect=[issue, "[]"]), \
                    patch("subprocess.run", return_value=subprocess.CompletedProcess([], 0, data)), \
                    patch.dict(READER["main"].__globals__, sample_video=sample), \
                    redirect_stdout(io.StringIO()):
                self.assertEqual(READER["main"](), 0)
                original = Path(folder) / "456.mp4"
                self.assertEqual(original.read_bytes(), data)
                if options:
                    sample.assert_called_once_with(original)
                else:
                    sample.assert_not_called()

    def test_report_and_reply_preserve_signed_urls_and_exclude_other_links(self):
        thread = "1556500000000000001"
        url = f"https://cdn.discordapp.com/attachments/{thread}/123/photo.jpeg?ex=abcd&hm=123&"
        for kind in ("report", "reply"):
            marker = BRIDGE["marker"](kind, thread, thread)
            region = "\n".join(f"- [image](<{link}>)" for link in [
                url, url.replace(".com/", ".com.example.org/").replace("/123/", "/456/"),
                url.replace("/123/", "/789/").replace("jpeg", "txt")
            ])
            body = BRIDGE["managed_body"](marker, region) + "\n" + region.replace("/123/", "/999/")
            record = {"body": body, "user": {"login": BRIDGE["GITHUB_BOT"]}}
            self.assertEqual(READER["images"](record), {"123": url})
            record["user"]["login"] = "reporter"
            self.assertEqual(READER["images"](record), {})

    @patch("subprocess.run")
    def test_rejects_expired_and_non_image_responses(self, run):
        for status, data in [(22, b""), (0, b"<html>Not an image</html>")]:
            run.return_value = subprocess.CompletedProcess([], status, data)
            self.assertIsNone(READER["download"]("https://cdn.discordapp.com/attachments/1/2/a.png"))

    @patch("subprocess.run")
    def test_mirrored_video_requires_a_matching_container(self, run):
        thread = "1556500000000000001"
        url = f"https://media.discordapp.net/attachments/{thread}/456/recording.MOV?ex=abcd&hm=123&"
        body = BRIDGE["managed_body"](BRIDGE["marker"]("reply", thread, thread), f"- [video](<{url}>)")
        self.assertEqual(READER["images"]({"body": body, "user": {"login": BRIDGE["GITHUB_BOT"]}}), {"456": url})
        run.return_value = subprocess.CompletedProcess([], 0, b"<html>expired</html>")
        self.assertIsNone(READER["download"](url))
        data = b"\x00\x00\x00\x14ftypqt  "
        run.return_value = subprocess.CompletedProcess([], 0, data)
        self.assertEqual(READER["download"](url), ("mov", data))
        self.assertIsNone(READER["download"](url.replace(".MOV", ".webm")))

    @unittest.skipUnless(shutil.which("ffmpeg") and shutil.which("ffprobe"), "requires FFmpeg")
    def test_portrait_video_produces_a_time_indexed_contact_sheet(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "fixture.mp4"
            subprocess.run(["ffmpeg", "-v", "error", "-f", "lavfi", "-i", "testsrc2=size=90x160:rate=24",
                            "-t", "2", "-c:v", "mpeg4", str(path)], check=True, timeout=15)
            output = io.StringIO()
            with redirect_stdout(output):
                READER["sample_video"](path)
            self.assertIn("0.00 0.17 0.33", output.getvalue())
            self.assertIn("1.83", output.getvalue())
            sheet = path.with_suffix(".preview.jpg")
            size = subprocess.check_output(["ffprobe", "-v", "error", "-show_entries", "stream=width,height",
                                            "-of", "csv=p=0", str(sheet)], timeout=15)
            self.assertEqual(size.strip(), b"1440,900")
