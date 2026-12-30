"""Exercise feature-map drift without editing a map or contacting GitHub."""
import importlib.util
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location("feature_map_guard", ROOT / "tools/feature-map-guard.py")
guard = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(guard)


class FeatureMapTests(unittest.TestCase):
    def test_one_working_recipe_does_not_make_a_map(self):
        recipe = "# Listen\n\nPlay a song.\n\n## Driving it with Plozz\n\nPreconditions: Music\n\n```bash\nplay\n```"
        self.assertTrue(guard.check_page(recipe, set(), {"Mac": "macos"}))

    def test_shared_journey_needs_no_platform_inventory(self):
        drivers = {"iPhone": "ios", "iPad": "ios", "Apple TV": "tvos", "Mac": "macos"}
        page = """# Browse

Find a title.

## Sub-features
- `browse-title` Open the title.
## How to get to it (user POV)
Select Browse.
## Driving it with Plozz
Preconditions: A library

Open a poster and check the title.
## Gotchas
Check the active viewer.
"""
        self.assertEqual(guard.check_page(page, set(), drivers), [])
        drivers["New surface"] = "new"
        self.assertEqual(guard.check_page(page, set(), drivers), [])
        empty = page.replace("Open a poster and check the title.", "")
        self.assertTrue(guard.check_page(empty, set(), drivers))
        exception = page.replace("## Gotchas", """### Apple TV
```bash
TEST_RUNNER_PLOZZ_SETTINGS_REVIEW=1 tools/xcbuild.sh tvos -scheme TVFixture test -only-testing:RemoteTests/FocusTests/testMove
```
## Gotchas""")
        self.assertEqual(guard.check_page(exception, set(), drivers), [])
        wrong = exception.replace("xcbuild.sh tvos", "xcbuild.sh ios")
        self.assertIn("Apple TV: wrong runner ios", guard.check_page(wrong, set(), drivers))
        unknown = exception.replace("### Apple TV", "### Unknown")
        self.assertIn("unknown or repeated surface: Unknown", guard.check_page(unknown, set(), drivers))

    def test_checks_selector_against_the_scheme_platform_and_declared_sources(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "AGENTS.md").write_text("")
            (root / "project.yml").write_text("""
targets:
  RemoteTests:
    platform: tvOS
    sources:
      - path: Tests/Shared.swift
  DesktopTests:
    platform: macOS
    sources:
      - path: Tests/Desktop
schemes:
  TVFixture:
    test:
      targets: [RemoteTests]
  Desktop:
    test:
      targets: [DesktopTests]
""")
            desktop = root / "Tests/Desktop"
            desktop.mkdir(parents=True)
            (desktop / "Window.swift").write_text("final class WindowTests: XCTestCase {\n    func testOpen() {}\n}")
            (root / "Tests/Shared.swift").write_text("final class FocusTests: XCTestCase {\n    func testMove() {}\n}")
            folder = root / "docs/features"
            folder.mkdir(parents=True)
            (folder / "README.md").write_text("| [Browse](browse.md) | Browse titles |")
            (folder / "browse.md").write_text("""# Browse

**Goal:** Find a title.
**Route:** Open Browse.
**Check:** Select a title and check its details.

```bash
tools/xcbuild.sh tvos -scheme TVFixture test -only-testing:RemoteTests/FocusTests/testMove
tools/xcbuild.sh macos -scheme Desktop test -only-testing:DesktopTests/WindowTests/testOpen
tools/xcbuild.sh macos -scheme TVFixture test -only-testing:RemoteTests/FocusTests/testMove
TEST_RUNNER_PLOZZ_SETTINGS_REVIEW=1 tools/xcbuild.sh tvos -scheme Desktop test -only-testing:RemoteTests/FocusTests/testRemoved
tools/xcbuild.sh macos -scheme Desktop test -only-testing:DesktopTests/FocusTests/testMove
```
""")
            self.assertEqual([e for e in guard.check_local(root) if e.startswith("browse.md:")], [
                "browse.md: RemoteTests not in macos scheme TVFixture",
                "browse.md: RemoteTests not in tvos scheme Desktop",
                "browse.md: missing check RemoteTests/FocusTests/testRemoved",
                "browse.md: missing check DesktopTests/FocusTests/testMove",
            ])

    def test_rejects_unindexed_page_and_stale_recipe_references(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "AGENTS.md").write_text("")
            (root / "project.yml").write_text("targets: {}\nschemes: {Mobile: {}}\n")
            folder = root / "docs/features"
            folder.mkdir(parents=True)
            (folder / "README.md").write_text("| [Listen](listen.md) | Play music |")
            (folder / "missing.md").write_text("# Other")
            (folder / "listen.md").write_text("""# Listen

Play music.

## Sub-features
- `listen-song` Play.
- `listen-song` Pause.
## How to get to it (user POV)
Open [Music](#retired).
## Driving it with Plozz
Preconditions: Music
```bash
tools/xcbuild.sh ios -scheme Mobile test -only-testing:PlozziOSInteractionTests/MusicTests/testRemoved
```
## Gotchas
Mute audio.
""")
            errors = "\n".join(guard.check_local(root))
            for expected in ("exactly once: missing.md", "unique", "missing heading", "missing check",
                             "Missing AGENTS.md route"):
                self.assertIn(expected, errors)

    def test_index_links_use_the_feature_name_in_the_first_column(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "AGENTS.md").write_text("")
            (root / "project.yml").write_text("targets: {}\nschemes: {}\n")
            folder = root / "docs/features"
            folder.mkdir(parents=True)
            (folder / "README.md").write_text("""| [Map](search.md) | Find titles |
| Watchlist | Save titles | [Example](watchlist.md) |
""")
            (folder / "search.md").write_text("# Search\n")
            (folder / "watchlist.md").write_text("# Watchlist\n")
            errors = "\n".join(guard.check_local(root))
            self.assertIn("search.md: link the feature by its page title", errors)
            self.assertIn("exactly once: watchlist.md (links: 0)", errors)

    def test_upstream_change_or_removal_requires_review(self):
        pins = dict.fromkeys(guard.PSTACK, "old")
        updated = dict(pins)
        updated["create-verification-skill"] = "new"
        del updated["maintain-verification-skill"]
        with patch.object(guard, "upstream_trees", side_effect=[pins, updated]):
            errors = guard.check_upstream("baseline")
        self.assertEqual(len(errors), 2)
        self.assertIn("create-verification-skill", errors[0])
        self.assertIn("maintain-verification-skill", errors[1])
