import unittest
from datetime import date, timedelta

from tools.insights import summarize


class InsightsTests(unittest.TestCase):
    def setUp(self):
        self.reports = [
            {"date": (date(2026, 9, 21) + timedelta(weeks=i)).isoformat(), "metrics": {}}
            for i in range(13)
        ]

    def test_hidden_week_does_not_reuse_prior_usage_or_invent_a_zero(self):
        self.reports[-2]["metrics"] = {"dual": 0, "mac": 25}
        self.assertEqual(summarize(self.reports, "dual")["status"], "unpublished")
        result = summarize(self.reports, "dual", 2)
        self.assertEqual(result["weeks"][0]["metrics"], {"dual": 0})
        self.assertEqual(result["weeks"][1]["metrics"], {})
        self.assertEqual(summarize(self.reports, "mac", 2)["weeks"][0]["metrics"], {"mac": 25})

    def test_rejects_invalid_data_rather_than_reporting_an_empty_week(self):
        self.reports[-1]["metrics"] = {"video": 101}
        with self.assertRaises(ValueError):
            summarize(self.reports)
        with self.assertRaises(ValueError):
            summarize(self.reports[:-1])
