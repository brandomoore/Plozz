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
        self.assertTrue(guard.check_page(recipe, set()))

    def test_rejects_unindexed_page_and_stale_recipe_references(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "AGENTS.md").write_text("")
            folder = root / "docs/features"
            folder.mkdir(parents=True)
            (folder / "README.md").write_text("[Map](listen.md)")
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
tools/xcbuild.sh ios test -only-testing:PlozziOSInteractionTests/MusicTests/testRemoved
```
## Gotchas
Mute audio.
""")
            errors = "\n".join(guard.check_local(root))
            for expected in ("exactly once: missing.md", "unique", "missing heading", "missing iOS check",
                             "Missing AGENTS.md route"):
                self.assertIn(expected, errors)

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
