from pathlib import Path
import tempfile
import unittest
from unittest.mock import Mock, patch

from tools import iptv_media


FIXTURE = (Path(__file__).resolve().parents[2] /
           "Tests/SubtitlePresentationSupport/Fixtures/live-continuity-ts.m3u8")
SOURCE = FIXTURE.with_name("live-continuity.ts")


class MediaTests(unittest.TestCase):
    def setUp(self):
        self.now = 0
        timer = patch.object(iptv_media, "time")
        clock = timer.start()
        self.addCleanup(timer.stop)
        clock.monotonic.side_effect = lambda: self.now
        clock.sleep.side_effect = self.advance

    def advance(self, seconds):
        self.now += seconds

    def get(self, media, path):
        handler = Mock()
        media.serve(handler, "/hls/17/" + path)
        handler.send_response.assert_called_once_with(200)
        data = b"".join(call.args[0] for call in handler.wfile.write.call_args_list)
        handler.send_header.assert_any_call("Content-Length", str(len(data)))
        return data

    def test_live_edge_follows_variable_durations_and_marks_wrap(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "test.m3u8"
            data = SOURCE.read_bytes()
            path.with_suffix(".ts").write_bytes(data[:92872])
            path.write_text("#EXTM3U\n#EXTINF:2,\n#EXT-X-BYTERANGE:44744@0\ntest.ts\n"
                            "#EXTINF:2.5,\n#EXT-X-BYTERANGE:48128@44744\ntest.ts\n")
            media = iptv_media.Media(path, "steady")
            self.advance(45000 + 4.49)
            index = self.get(media, "index.m3u8").decode()
            self.assertIn("#EXT-X-MEDIA-SEQUENCE:20001\n", index)
            self.assertIn("#EXT-X-DISCONTINUITY-SEQUENCE:10000\n", index)
            self.assertIn("20001.ts\n#EXT-X-DISCONTINUITY\n#EXTINF:2.000000,\n20002.ts", index)
            self.assertEqual(self.get(media, "20001.ts"), data[44744:92872])
            self.advance(0.01)
            self.assertIn(b"#EXT-X-MEDIA-SEQUENCE:20002\n", self.get(media, "index.m3u8"))

    def test_rejects_invalid_ranges_and_paths(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "test.m3u8"
            path.with_suffix(".ts").write_bytes(bytes(188))
            for span, name in [("188@0", "../test.ts"), ("188", "test.ts"),
                               ("188@188", "test.ts"), ("188@0", "test.ts")]:
                path.write_text(f"#EXTM3U\n#EXTINF:1,\n#EXT-X-BYTERANGE:{span}\n{name}\n")
                with self.assertRaises(ValueError):
                    iptv_media.Media(path, "steady")
        handler = Mock()
        iptv_media.Media(FIXTURE, "steady").serve(handler, "/hls/10/../../0.ts")
        handler.send_error.assert_called_once_with(404)

    def raw(self, profile, limit):
        self.now = 0
        writes = []
        handler = Mock()

        def write(data):
            writes.append((self.now, bytes(data)))
            if len(writes) == limit:
                raise BrokenPipeError
            self.advance(0.001)

        handler.wfile.write.side_effect = write
        with self.assertRaises(BrokenPipeError):
            iptv_media.Media(FIXTURE, profile).serve(handler, "/raw/1.ts")
        return writes

    def test_raw_pcr_pacing_and_loop_retiming(self):
        writes = self.raw("steady", 1351)
        self.assertEqual(b"".join(data for _, data in writes[:-1]), SOURCE.read_bytes())
        self.assertAlmostEqual(writes[1][0], 1 / 15)
        self.assertAlmostEqual(writes[-1][0], 90.05)
        first, repeated = (int.from_bytes(writes[i][1][570:575], "big") >> 7 for i in (0, -1))
        self.assertEqual(repeated - first, 90.05 * 90000)

    def test_faults_and_recovery_use_absolute_media_deadlines(self):
        self.assertAlmostEqual(self.raw("backlog", 106)[-1][0], 1)
        self.assertAlmostEqual(self.raw("bursty", 30)[-1][0], 0.029)
        self.assertAlmostEqual(self.raw("bursty", 31)[-1][0], 2)
        delayed = self.raw("delayed", 31)
        self.assertAlmostEqual(delayed[0][0], 2)
        self.assertAlmostEqual(delayed[-1][0], 4)
        self.assertAlmostEqual(self.raw("latency", 1)[0][0], 1.5)
        self.assertAlmostEqual(self.raw("slow", 22)[-1][0], 2)
        self.assertEqual(self.raw("jitter", 10), self.raw("jitter", 10))
        outage = self.raw("outage", 466)
        self.assertAlmostEqual(outage[300][0], 30)
        self.assertAlmostEqual(outage[-1][0], 31)

    def test_hls_slow_and_burst_segment_delivery(self):
        self.get(iptv_media.Media(FIXTURE, "slow"), "0.ts")
        self.assertAlmostEqual(self.now, 2 / 0.7)
        media = iptv_media.Media(FIXTURE, "bursty")
        self.advance(0.25)
        self.get(media, "0.ts")
        self.assertAlmostEqual(self.now, 2 / 0.7 + 2)
