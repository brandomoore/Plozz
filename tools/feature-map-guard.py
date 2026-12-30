#!/usr/bin/env python3
"""Check the Plozz verification map offline. --upstream also compares pstack trees."""
from __future__ import annotations

import argparse
from collections import Counter
import json
from pathlib import Path
import re
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
SKILLS = (".github/skills/plozz-verification", ".github/skills/maintain-plozz-verification")
PSTACK = {"create-verification-skill", "maintain-verification-skill", "principle-encode-lessons-in-structure"}
SECTIONS = ["Sub-features", "How to get to it (user POV)", "Driving it with Plozz", "Gotchas"]


def reviewed_revision(text: str) -> str:
    pins = re.findall(r"https://github\.com/cursor/plugins/blob/([a-f0-9]{40})/pstack/skills/([\w-]+)/SKILL\.md", text)
    if {name for _, name in pins} != PSTACK or len({ref for ref, _ in pins}) != 1:
        raise ValueError("Link all three reviewed pstack skills at the same full commit SHA")
    return pins[0][0]


def upstream_trees(ref: str) -> dict[str, str]:
    # A directory SHA covers the skill's examples and helpers, not unrelated plugins.
    data = subprocess.check_output(["gh", "api", f"repos/cursor/plugins/contents/pstack/skills?ref={ref}"])
    return {item["name"]: item["sha"] for item in json.loads(data)
            if item["type"] == "dir" and item["name"] in PSTACK}


def check_upstream(ref: str) -> list[str]:
    reviewed = upstream_trees(ref)
    latest = upstream_trees("main")
    return [f"Review pstack/{name}: https://github.com/cursor/plugins/compare/{ref}...main"
            for name in sorted(PSTACK) if name not in reviewed or reviewed[name] != latest.get(name)]


def check_page(text: str, ids: set[str]) -> list[str]:
    parts = re.split(r"^## (.+)$", text, flags=re.M)
    if parts[1::2] != SECTIONS:
        return [f"expected sections in order: {', '.join(SECTIONS)}"]
    intro, features, routes, drive, gotchas = parts[::2]
    errors = []
    if not re.match(r"# .+\n\n\S", intro) or not routes.strip() or not gotchas.strip():
        errors.append("include a user goal, entry points and gotchas")
    keys = re.findall(r"^- `([a-z][a-z0-9-]+)` \S", features, re.M)
    if not keys or len(keys) != len(set(keys)) or ids.intersection(keys):
        errors.append("sub-features need unique `short-ids`")
    ids.update(keys)
    if not drive.strip().startswith("Preconditions:") or not re.search(r"^```bash\n\S.+?\n```", drive, re.M | re.S):
        errors.append("include Preconditions: and a runnable bash recipe")
    return errors


def check_local(root: Path) -> list[str]:
    errors = []
    folder = root / "docs/features"
    index = (folder / "README.md").read_text()
    entries = re.findall(r"\[(Map|Example)\]\(([\w-]+\.md)\)", index)
    counts = Counter(name for _, name in entries)
    pages = {p.name for p in folder.glob("*.md")} - {"README.md"}
    for name in sorted(pages | counts.keys()):
        if name not in pages or counts[name] != 1:
            errors.append(f"Index each existing feature file exactly once: {name} (links: {counts[name]})")
    ids: set[str] = set()
    for kind, name in entries:
        if name in pages and kind == "Map":
            errors.extend(f"{name}: {error}" for error in check_page((folder / name).read_text(), ids))
    if not ids:
        errors.append("No mapped sub-features")

    documents = list(folder.glob("*.md"))
    agents = (root / "AGENTS.md").read_text()
    for skill in SKILLS:
        path = root / skill / "SKILL.md"
        if f"]({skill}/SKILL.md)" not in agents or not path.is_file():
            errors.append(f"Missing AGENTS.md route to {skill}/SKILL.md")
        elif not re.match(rf"---\nname: {path.parent.name}\ndescription: \S[^\n]*\n---\n", path.read_text()):
            errors.append(f"{skill}: check skill name and description")
        documents.extend(path.parent.glob("*.md"))
    for page in documents:
        text = page.read_text()
        for recipe in re.findall(r"^```bash\n(.*?)^```", text, re.M | re.S):
            syntax = subprocess.run(["bash", "-n"], input=recipe, text=True, capture_output=True)
            if syntax.returncode:
                errors.append(f"{page.name}: {syntax.stderr.strip()}")
        for link in re.findall(r"\]\(([^)]+)\)", text):
            if "://" in link:
                continue
            name, _, anchor = link.partition("#")
            dest = page.parent / name if name else page
            if not dest.is_file():
                errors.append(f"{page.name}: missing {link}")
            elif anchor:
                headings = re.findall(r"^#+ (.+)$", dest.read_text(), re.M)
                if anchor not in {re.sub(r"[^\w -]", "", h.lower()).replace(" ", "-") for h in headings}:
                    errors.append(f"{page.name}: missing heading {link}")
        for cls, method in re.findall(r"(?:-only-testing:PlozziOSInteractionTests/|`)(\w+Tests)/(test\w+)", text):
            source = root / "Tests/iOSInteractionTests" / f"{cls}.swift"
            contents = source.read_text() if source.is_file() else ""
            if not re.search(rf"\bclass {cls}\b", contents) or not re.search(rf"^\s*func {method}\(", contents, re.M):
                errors.append(f"{page.name}: missing iOS check {cls}/{method}")
    return errors


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--upstream", action="store_true")
    args = parser.parse_args()
    errors = check_local(ROOT)
    try:
        ref = reviewed_revision((ROOT / SKILLS[1] / "SKILL.md").read_text())
        if args.upstream:
            errors.extend(check_upstream(ref))
    except (OSError, ValueError, subprocess.CalledProcessError) as exc:
        errors.append(f"Cannot establish pstack freshness: {exc}")
    for error in errors:
        print(error, file=sys.stderr)
    if not errors:
        print("Feature map references OK" + (f"; pstack matches {ref}" if args.upstream else ""))
    return int(bool(errors))


if __name__ == "__main__":
    sys.exit(main())
