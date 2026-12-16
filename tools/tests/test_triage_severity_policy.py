"""Guard the automatic severity writer's scope and override boundary."""

import json
from pathlib import Path
import re
import unittest


ROOT = Path(__file__).resolve().parents[2]


class TriageSeverityPolicyTests(unittest.TestCase):
    def test_only_automatic_labels_are_writable(self):
        workflow = (ROOT / ".github/workflows/issue-triage.md").read_text()
        frontmatter = workflow.split("---", 2)[1]
        grants = re.findall(r'allowed: (\["triage:.*\])', frontmatter)
        self.assertEqual(len(grants), 2)
        expected = {"triage: needs evidence", "triage: investigate", "triage: verify",
                    "triage: backlog", "severity: blocking", "severity: major", "severity: normal"}
        for grant in grants:
            self.assertEqual(set(json.loads(grant)), expected)
        self.assertNotIn("severity override:", frontmatter)
        self.assertIn("max-labels: 2", frontmatter)
        self.assertIn("schema_version: 3", workflow)
        self.assertIn("no practical workaround", workflow)
        self.assertIn("not a blocker", workflow)
        self.assertIn('args: ["--reasoning-effort", "high"]', frontmatter)

    def test_compiled_analysis_and_detection_resolve_only_the_astra_family(self):
        lock = (ROOT / ".github/workflows/issue-triage.lock.yml").read_text()
        aliases = re.findall(r"GH_AW_MODEL_ALIASES: '(.*)'", lock)
        self.assertEqual(len(aliases), 2)
        for raw in aliases:
            self.assertEqual(json.loads(raw)["plozz-astra"], ["copilot/gpt-*-astra"])
        self.assertEqual(re.findall(r'COPILOT_MODEL: (\S+)', lock), ["plozz-astra"] * 2)
        policy = json.loads(re.search(r"GH_AW_INFO_MODEL_CONFIG: '(.*)'", lock)[1])["models"]
        self.assertEqual(policy["allowed"], ["copilot/gpt-*-astra"])
        self.assertIn("gpt-6.2-astra", policy["blocked"])
        self.assertIn(r'\"fallbackModels\":[\"gpt-6.3-astra\"]', lock)
        self.assertIn(r'\"modelFallback\":{\"enabled\":false}', lock)


if __name__ == "__main__":
    unittest.main()
