"""Offline coverage for the local Discord screenshot reader."""

from pathlib import Path
import runpy
import subprocess
import unittest
from unittest.mock import patch


READER = runpy.run_path(str(Path(__file__).resolve().parents[1] / "discord-issue-images.py"))
BRIDGE = READER["BRIDGE"]


class DiscordImageTests(unittest.TestCase):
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
