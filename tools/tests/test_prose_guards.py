import importlib.util
from pathlib import Path
import sys
import tempfile
import unittest

TOOLS = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(TOOLS))


def load(name):
    spec = importlib.util.spec_from_file_location(name.replace("-", "_"), TOOLS / f"{name}.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


STALE, RATCHET = load("stale-names-guard"), load("ratchet-guard")


class StaleNamesTests(unittest.TestCase):
    def findings(self, contents, allowed=frozenset()):
        with tempfile.TemporaryDirectory() as root:
            files = {}
            for name, text in contents.items():
                path = Path(root) / name
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_text(text)
                files[name] = path
            return [(name, word) for name, _, word in STALE.findings(files, allowed)]

    def test_reports_names_and_files_that_no_longer_exist(self):
        found = self.findings({
            "Sources/A.swift": "/// See ``RemovedEngine`` and docs/gone.md.\nstruct PlayerModel {}\n",
            "docs/player.md": "`PlayerModel` replaced `OldPlayer.startNow()`.\n",
        })
        self.assertEqual(found, [("Sources/A.swift", "RemovedEngine"), ("Sources/A.swift", "docs/gone.md"),
                                 ("docs/player.md", "OldPlayer"), ("docs/player.md", "startNow")])

    def test_a_name_that_survives_only_in_comments_is_stale(self):
        self.assertEqual(self.findings({
            "Sources/A.swift": "// `RemovedEngine` is fast.\n", "Sources/B.swift": "// RemovedEngine\nlet x = 1\n",
        }), [("Sources/A.swift", "RemovedEngine")])

    def test_ignores_prose_allowed_names_and_forwarded_test_variables(self):
        self.assertEqual(self.findings({
            "docs/a.md": "`simple words`, `NSOutsideName`, `TEST_RUNNER_PLOZZ_URL`\n",
            "tools/run.sh": "echo $PLOZZ_URL\n",
        }, frozenset({"NSOutsideName"})), [])


class RatchetTests(unittest.TestCase):
    def test_substantial_cross_shell_copies_keep_string_literals_and_ignore_indentation(self):
        body = '''
        let marker = "}"
        guard let entry = lookup(id) else { return }
        if entry.isVisible {
            present(entry)
        } else {
            clear()
        }
        record(marker)
        '''
        first = f"func show(id: String) {{\n{body}\n}}"
        second = f"func open(\n    id: String\n) {{\n{body.replace('    ', '  ')}\n}}"
        files = {"Sources/AppShell/Detail.swift": first, "Sources/AppShell/Other.swift": first,
                 "Sources/AppShellMac/Detail.swift": second.replace('"}"', '"other"'),
                 "Tests/Detail.swift": second}
        self.assertFalse(RATCHET.count(files)["copied-shell-function"])
        files["Sources/AppShelliOS/Detail.swift"] = second
        copies = RATCHET.count(files)["copied-shell-function"]
        self.assertEqual(sum(copies.values()), 1)
        self.assertIn("AppShelliOS/Detail.swift:1", next(iter(copies)))

    def test_short_comments_cannot_accumulate_or_move_inline(self):
        source = '''
        // Copyright 2026 Plozz
        // swiftlint:disable:next force_try
        let title = "https://example.org" // l10n:content
        let example = """
        // Not a comment
        """
        /// First
        let value = 1 // Second
        /* Third
           Fourth */
        '''
        found = RATCHET.count({"Sources/A.swift": source, "Tests/A.swift": source})
        self.assertEqual(found["comment-lines"], {"Sources/A.swift": 4})
        self.assertFalse(found["long-comment"])
        self.assertTrue(RATCHET.compare(found, {"comment-lines": 3})[0])

    def test_counts_production_waits_across_lines_without_counting_examples(self):
        source = '''
        // Task.sleep(for: delay)
        let example = "Task.sleep(for: delay)"
        /* clock.sleep(for: delay) */
        try await Task<Never, Never>
            .sleep(nanoseconds: 1)
        try await ContinuousClock().sleep(until: deadline)
        try await Task.sleep(for: delay)
        '''
        found = RATCHET.count({"Sources/A.swift": source, "Tests/A.swift": source})
        self.assertEqual(found["timed-wait"], {"Sources/A.swift": 3})
        self.assertTrue(RATCHET.compare(found, {"timed-wait": 2})[0])

    def test_counts_code_but_not_comments(self):
        found = RATCHET.count({"Sources/A.swift": "// AnyView(x)\nlet a = AnyView(x)\nlet b = try! c()\n"})
        self.assertEqual(sum(found["AnyView"].values()), 1)
        self.assertEqual(sum(found["force-try"].values()), 1)

    def test_long_comments_and_docs(self):
        found = RATCHET.count({
            "Sources/A.swift": "// 1\n// 2\n// 3\nlet a = 1\n    /// 1\n    /// 2\n    /// 3\n    /// 4\nlet b = 2\n",
            "docs/a.md": "x\n" * 301, "docs/b.md": "x\n" * 300,
        })
        self.assertEqual(sum(found["long-comment"].values()), 1)
        self.assertEqual(list(found["long-doc"]), ["docs/a.md"])

    def test_limits_only_go_down(self):
        found = RATCHET.count({"Sources/A.swift": "let a = AnyView(x)\n"})
        problems, _ = RATCHET.compare(found, {"AnyView": 0})
        self.assertEqual(len(problems), 1)
        problems, lowered = RATCHET.compare(found, {"AnyView": 5})
        self.assertEqual((problems, lowered["AnyView"]), ([], 1))


if __name__ == "__main__":
    unittest.main()
