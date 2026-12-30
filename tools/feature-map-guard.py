#!/usr/bin/env python3
"""Check the Plozz verification map offline. --upstream also compares pstack trees."""
from __future__ import annotations

import argparse
from collections import Counter
from collections.abc import Callable
from functools import lru_cache
import json
from pathlib import Path
import re
import shlex
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
SKILLS = (".github/skills/plozz-verification", ".github/skills/maintain-plozz-verification")
PSTACK = {"create-verification-skill", "maintain-verification-skill", "principle-encode-lessons-in-structure"}
SECTIONS = ["Sub-features", "How to get to it (user POV)", "Driving it with Plozz", "Gotchas"]
BASH = re.compile(r"^```bash\n(.*?)^```", re.M | re.S)
XCBUILD = re.compile(r"^[ \t]*(?:\w+=\S+[ \t]+)*(?:\./)?tools/xcbuild\.sh\b(.*)", re.M)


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


def check_page(text: str, ids: set[str], drivers: dict[str, str]) -> list[str]:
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
    setup, _, steps = drive.strip().partition("\n\n")
    if not re.match(r"Preconditions:\s+\S", setup) or not steps.strip():
        errors.append("include Preconditions: followed by a separate journey")
    # Shared steps apply across platforms. Check only explicit platform exceptions.
    seen = Counter()
    for section in re.split(r"^### ", drive, flags=re.M)[1:]:
        heading, _, body = section.partition("\n")
        surfaces = heading.split(" and ")
        seen.update(surfaces)
        recipes = BASH.findall(body)
        if not body.strip():
            errors.append(f"{heading}: describe the platform difference")
        for recipe in recipes:
            for arguments in XCBUILD.findall(recipe):
                runner = arguments.strip().partition(" ")[0]
                if any(drivers.get(name) != runner for name in surfaces):
                    errors.append(f"{heading}: wrong runner {runner}")
    for name in sorted(seen):
        if name not in drivers or seen[name] != 1:
            errors.append(f"unknown or repeated surface: {name}")
    return errors


def read_project(root: Path) -> dict:
    return json.loads(subprocess.check_output([
        "ruby", "-ryaml", "-rjson", "-e",
        "puts JSON.generate(YAML.safe_load(File.read(ARGV.fetch(0)), aliases: true))",
        str(root / "project.yml"),
    ]))


def test_methods(root: Path, target: dict) -> set[str]:
    """Index declared test sources, including files shared by several targets."""
    methods = set()
    for entry in target.get("sources", []):
        path = root / (entry if isinstance(entry, str) else entry["path"])
        if not path.is_relative_to(root / "Tests"):
            continue
        sources = [path] if path.is_file() else path.rglob("*.swift")
        for source in sources:
            if source.suffix != ".swift":
                continue
            parts = re.split(r"^(?:[\w@]+ )*(?:class|extension) (\w+)\b", source.read_text(), flags=re.M)
            for cls, body in zip(parts[1::2], parts[2::2]):
                for method in re.findall(r"^[ \t]+(?:@\w+ )*func (test\w+)\(\)", body, re.M):
                    methods.add(f"{cls}/{method}")
    return methods


def check_recipe(recipe: str, project: dict, methods: Callable[[str], set[str]]) -> list[str]:
    syntax = subprocess.run(["bash", "-n"], input=recipe, text=True, capture_output=True)
    if syntax.returncode:
        return [syntax.stderr.strip()]
    errors = []
    for arguments in XCBUILD.findall(recipe.replace("\\\n", " ")):
        args = shlex.split(arguments, comments=True)
        if "-scheme" not in args[1:-1]:
            errors.append("specify a platform and -scheme for xcbuild.sh")
            continue
        runner = args[0]
        scheme = args[args.index("-scheme") + 1]
        if scheme not in project["schemes"]:
            errors.append(f"unknown scheme {scheme}")
            continue
        plan = project["schemes"][scheme].get("test", {})
        selectors = [arg.removeprefix("-only-testing:") for arg in args if arg.startswith("-only-testing:")]
        if "test" in args and not selectors:
            errors.append(f"select an explicit test in {scheme}")
        for selector in selectors:
            target, _, check = selector.partition("/")
            platform = project["targets"].get(target, {}).get("platform", "")
            if target not in plan.get("targets", []) or platform.lower() != runner:
                errors.append(f"{target} not in {runner} scheme {scheme}")
            if check not in methods(target):
                errors.append(f"missing check {selector}")
    return errors


def check_local(root: Path) -> list[str]:
    errors = []
    project = read_project(root)
    targets = project["targets"]

    @lru_cache(None)
    def methods(target: str) -> set[str]:
        return test_methods(root, targets.get(target, {}))

    skill_path = root / SKILLS[0] / "SKILL.md"
    skill_text = skill_path.read_text() if skill_path.is_file() else ""
    rows = re.findall(r"^\| \[([^]]+)\]\([^)]+\) \| `([\w-]+)` \|", skill_text, re.M)
    drivers = dict(rows)
    if not drivers or len(drivers) != len(rows):
        errors.append("Register each surface once in the verification skill's driver table")
    folder = root / "docs/features"
    index = (folder / "README.md").read_text()
    entries = re.findall(r"^\| *\[([^]]+)\]\(([\w-]+\.md)\) *\|", index, re.M)
    counts = Counter(name for _, name in entries)
    pages = {p.name for p in folder.glob("*.md")} - {"README.md"}
    for name in sorted(pages | counts.keys()):
        if name not in pages or counts[name] != 1:
            errors.append(f"Index each existing feature file exactly once: {name} (links: {counts[name]})")
    ids: set[str] = set()
    for title, name in entries:
        if name not in pages:
            continue
        text = (folder / name).read_text()
        if not text.startswith(f"# {title}\n"):
            errors.append(f"{name}: link the feature by its page title, not '{title}'")
        # Older pages cover a single journey until their full feature is mapped.
        if not re.search(r"^## ", text, re.M) and all(
            f"**{field}:** " in text for field in ("Goal", "Route", "Check")
        ):
            continue
        errors.extend(f"{name}: {error}" for error in check_page(text, ids, drivers))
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
        for recipe in BASH.findall(text):
            errors.extend(f"{page.name}: {error}" for error in check_recipe(recipe, project, methods))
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
        for target, check in re.findall(r"`(?:(\w+)/)?(\w+Tests/test\w+)`", text):
            if check not in methods(target):
                errors.append(f"{page.name}: missing check {target}/{check}")
    return errors


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--upstream", action="store_true")
    args = parser.parse_args()
    errors = []
    try:
        errors = check_local(ROOT)
    except (OSError, ValueError, subprocess.CalledProcessError) as exc:
        errors.append(f"Cannot check local verification references: {exc}")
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
