import importlib.util
from pathlib import Path
import unittest


spec = importlib.util.spec_from_file_location(
    "cinema_runner", Path(__file__).resolve().parents[1] / "run-cinema-preview-tests.py"
)
runner = importlib.util.module_from_spec(spec)
spec.loader.exec_module(runner)


class CinemaPreviewRunnerTests(unittest.TestCase):
    def test_loopback_broker_requires_private_path_and_no_credentials(self):
        base = "http://127.0.0.1:4000/" + "a" * 32
        self.assertTrue(runner.valid_broker(base))
        for url in (base[:-22], base + "?value=x", base + "#value", base + "/plex",
                    base.replace("127.0.0.1", "example.net"), base.replace("127", "a:b@127"),
                    base.replace("4000", "0"), base.replace("4000", "65536")):
            self.assertFalse(runner.valid_broker(url))
        self.assertEqual(runner.requested_sources(["mixed", "plozz-sftp", "plozz-ftps"]),
                         ("jellyfin", "sftp", "ftps"))
        self.assertEqual(runner.requested_sources(["automatic-webdav", "server-plex"]), ("webdav", "plex"))

    def setUp(self):
        self.cases = ["server-plex", "mixed"]
        self.target = "PlozzFocusTests"
        self.summary = dict(result="Passed", passedTests=2, totalTestCount=2, expectedFailures=0,
                            failedTests=0, skippedTests=0, testFailures=[])
        self.tests = [
            dict(nodeType="Test Case", nodeIdentifier=f"LiveCinemaPreviewTests/{method}()", result="Passed")
            for method in ("testServerPlex", "testMixed")
        ]
        self.reports = [
            dict(scenario=case, segments=[
                dict(role="preview", source=preview, frameProof="softwareRender", progress=0.6, firstFrameMilliseconds=98),
                dict(role="feature", source=feature, frameProof="pixelBuffers", progress=2.0, firstFrameMilliseconds=113),
            ]) for case, preview, feature in (("server-plex", "plex", "plex"), ("mixed", "sftp", "jellyfin"))
        ]

    def result(self, driver=0):
        tree = dict(testNodes=[dict(nodeType="Unit test bundle", name=self.target, children=self.tests)])
        return runner.verdict(self.cases, "PlozzFocusTests", self.summary, tree, self.reports, driver)

    def test_exact_xctest_identity_and_authoritative_result_are_both_required(self):
        self.assertTrue(self.result()[0])
        self.assertFalse(self.result(driver=65)[0])
        self.summary["skippedTests"] = 1
        self.assertFalse(self.result()[0])
        self.summary["skippedTests"] = 0
        self.tests[1]["nodeIdentifier"] = "OtherSuite/testMixed()"
        passed, rows = self.result()
        self.assertFalse(passed)
        self.assertEqual(rows["mixed"]["status"], "missing")
        self.assertEqual(rows["server-plex"]["status"], "passed")
        self.tests[1] = self.tests[0]
        self.assertEqual(self.result()[1]["server-plex"]["status"], "duplicate")

    def test_failed_skipped_or_wrong_target_cannot_be_certified_by_attachments(self):
        for result, status in (("Failed", "failed"), ("Skipped", "skipped")):
            self.tests[0]["result"] = result
            passed, rows = self.result()
            self.assertFalse(passed)
            self.assertEqual(rows["server-plex"]["status"], status)
        self.tests[0]["result"] = "Passed"
        self.target = "OtherTarget"
        self.assertEqual(self.result()[1]["mixed"]["status"], "wrong-bundle")

    def test_ftps_cannot_pass_with_plain_ftp_or_a_mixed_handoff(self):
        segments = self.reports[1]["segments"]
        for segment in segments:
            segment["source"] = "ftp"
        self.assertFalse(runner.valid_segments("plozz-ftps", segments))
        segments[0]["source"] = "ftps"
        self.assertFalse(runner.valid_segments("plozz-ftps", segments))
        segments[1]["source"] = "ftps"
        self.assertTrue(runner.valid_segments("plozz-ftps", segments))

    def test_automatic_requires_both_ordered_previews_and_the_original_feature(self):
        preview, feature = self.reports[0]["segments"]
        first = dict(preview, source="webdav")
        last = dict(feature, source="webdav")
        self.assertTrue(runner.valid_segments("automatic-webdav", [first, preview, last]))
        for segments in ([first, last], [preview, first, last], [first, preview, feature]):
            self.assertFalse(runner.valid_segments("automatic-webdav", segments))

    def test_missing_duplicate_wrong_source_and_no_frame_proof_fail_per_case(self):
        mixed = self.reports.pop()
        self.assertEqual(self.result()[1]["mixed"]["status"], "missing-evidence")
        self.reports += [mixed, mixed]
        self.assertEqual(self.result()[1]["mixed"]["status"], "duplicate")
        self.reports.pop()
        for field, value in (("source", "jellyfin"), ("frameProof", "http"), ("progress", 0.1),
                             ("progress", float("nan")), ("progress", True), ("role", "feature")):
            with self.subTest(field=field):
                original = mixed["segments"][0][field]
                mixed["segments"][0][field] = value
                self.assertEqual(self.result()[1]["mixed"]["status"], "invalid-evidence")
                mixed["segments"][0][field] = original
        mixed["segments"].pop()
        self.assertFalse(self.result()[0])
