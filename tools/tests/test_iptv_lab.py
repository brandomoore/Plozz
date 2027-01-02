import json
from pathlib import Path
import runpy
import sys
import threading
import unittest
from unittest.mock import patch
from urllib.error import HTTPError
from urllib.request import urlopen
from xml.etree import ElementTree


TOOLS = Path(__file__).resolve().parents[1]
with patch.object(sys, "path", [str(TOOLS), *sys.path]):
    lab = runpy.run_path(str(TOOLS / "iptv-lab.py"))


class IPTVLabTests(unittest.TestCase):
    def start(self, profile="steady"):
        media = None if profile == "public" else lab["Media"](lab["FIXTURE"], profile)
        server = lab["Lab"](("127.0.0.1", 0), media, profile, 101, 1)
        worker = threading.Thread(target=server.serve_forever, args=(0.01,))
        worker.start()
        self.addCleanup(server.server_close)
        self.addCleanup(worker.join)
        self.addCleanup(server.shutdown)
        self.base = server.base

    def get(self, path):
        with urlopen(self.base + path, timeout=3) as response:
            return response.read()

    def assert_status(self, path, status):
        with self.assertRaises(HTTPError) as error:
            self.get(path)
        with error.exception as response:
            self.assertEqual(response.code, status)

    def test_matching_lineups_and_missing_guide_data(self):
        self.start()
        playlist = self.get("/playlist.m3u").decode()
        self.assertEqual(playlist.count("#EXTINF:"), 101)
        self.assertIn(f'{self.base}/hls/2/index.m3u8', playlist)
        self.assertIn('group-title="Lab 02",Lab 00101', playlist)
        api = "/player_api.php?username=lab&password=lab"
        streams = json.loads(self.get(api + "&action=get_live_streams"))
        self.assertEqual([row["num"] for row in streams], list(range(1, 102)))
        guide = ElementTree.fromstring(self.get("/xmltv.php?username=lab&password=lab"))
        self.assertEqual([row["epg_channel_id"] for row in streams],
                         [node.get("id") for node in guide.findall("channel")])
        self.assertEqual(len(guide.findall("programme")), 91 * 12)
        self.assertIsNone(guide.find("programme[@channel='lab-10']"))
        self.assertIn(b"#EXT-X-MEDIA-SEQUENCE:", self.get("/live/lab/lab/2.m3u8"))
        self.assert_status("/public.m3u", 404)

    def test_public_is_a_separate_playlist_not_a_proxy(self):
        self.start("public")
        lines = self.get("/public.m3u").decode().splitlines()
        self.assertEqual([url for url in lines if not url.startswith("#")],
                         [url for _, url in lab["PUBLIC"]])
        self.assert_status("/raw/1.ts", 404)

    def test_limit_counts_channels_not_hls_segment_requests(self):
        self.start("limited")
        self.get("/hls/2/index.m3u8")
        self.assertEqual(self.get("/hls/2/0.ts")[0], 0x47)
        for path in ["/hls/4/index.m3u8", "/raw/1.ts"]:
            self.assert_status(path, 429)
