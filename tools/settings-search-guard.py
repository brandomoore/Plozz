#!/usr/bin/env python3
"""Check independently discovered Settings controls against reviewed coverage."""

from __future__ import annotations

import argparse
from collections import Counter, defaultdict
from fnmatch import fnmatchcase
import json
from pathlib import Path
import re
import sys


def control_key(component: dict, control: dict) -> str:
    label = re.sub(r"\s+", " ", control["label"]).strip()
    return "|".join((component["file"], component["name"], control["context"], control["kind"], label))


def is_mac(component: dict) -> bool:
    return component["file"].startswith("Sources/AppShellMac/")


def discover(inventory: list[dict], policy: dict) -> list[dict]:
    """Follow component calls, stopping only at reviewed presentation boundaries."""
    by_name: dict[str, list[dict]] = defaultdict(list)
    for component in inventory:
        by_name[component["name"]].append(component)
    boundaries = policy.get("boundaries", {})
    selected = {}
    queue = [
        component for component in inventory
        if component["name"] in policy["roots"]
        or any(component["file"].startswith(prefix) for prefix in policy["directories"])
        or re.search(r"(Settings|Preferences)[^/]*\.swift$", component["file"])
    ]
    while queue:
        component = queue.pop()
        key = (component["file"], component["name"])
        if key in selected or component["name"] in boundaries:
            continue
        selected[key] = component
        for name in component["calls"]:
            candidates = by_name.get(name, [])
            local = [candidate for candidate in candidates if candidate["file"] == component["file"]]
            for candidate in local or candidates:
                if (candidate["file"].startswith(tuple(policy["traversable_directories"]))
                    or candidate["file"] in policy.get("files", [])
                    or re.search(r"(Settings|Preferences)[^/]*\.swift$", candidate["file"])):
                    queue.append(candidate)
    return sorted(selected.values(), key=lambda component: (component["file"], component["name"]))


def mac_catalog(inventory: list[dict], errors: list[str]) -> tuple[set[str], set[str]]:
    """Mac search intersects native + shared entries with MacSettingsCatalog's route table."""
    groups = {c["name"]: set(c["macRoutes"]) for c in inventory if is_mac(c) and c.get("macRoutes")}
    routes = groups.get("MacSettingsCatalog", set()).copy()
    for provider, reference in (
        ("MacAppearanceSearch", "MacAppearanceSearch.targets"),
        ("MacMetadataSettings", "MacMetadataSettings.searchIDs"),
        ("MacLiveGuideControls", "MacLiveGuideControls.searchIDs"),
        ("PlayerOptionalTab", "macSearchID"),
    ):
        if reference in routes:
            routes.update(groups.get(provider, set()))
    ids = {pattern for expression in routes if (pattern := string_pattern(expression)) is not None}
    catalog = set()
    for component in inventory:
        for registration in component.get("registrations", []):
            key = string_pattern(registration["id"])
            anchor = string_pattern(registration["anchor"])
            group = registration.get("routeGroup")
            if group in routes or (key and any(patterns_overlap(key, target) for target in ids)) or (
                registration["page"] == ".circadian" and ".circadian" in routes
                and key != "circadian-mode-tv"
            ):
                if anchor:
                    catalog.add(anchor)
            elif is_mac(component):
                errors.append(f"Mac catalog entry has no route: {registration['id']}")
    tabs = {key for value in groups.get("PlayerOptionalTab", set()) if (key := string_pattern(value))}
    return catalog, tabs


def check(inventory: list[dict], policy: dict) -> list[str]:
    errors = []
    shared = {
        pattern for component in inventory if not is_mac(component)
        for registration in component.get("registrations", [])
        if (pattern := string_pattern(registration["anchor"])) is not None
    }
    mac, player_tabs = mac_catalog(inventory, errors)
    names = {component["name"] for component in inventory}
    for root in policy["roots"]:
        if root not in names:
            errors.append(f"Settings root no longer exists: {root}")
    excluded = policy.get("exclusions", {}).copy()
    required_inputs = set()
    for group in policy.get("reviewed_groups", []):
        if not group["controls"]:
            errors.append(f"Empty coverage group: {group['reason']}")
        required_inputs.update(group.get("requires_inputs", []))
        for key, count in group["controls"].items():
            if key in excluded:
                errors.append(f"Duplicate coverage exclusion: {key}")
            excluded[key] = {"reason": group["reason"], "covered_by": group["covered_by"], "count": count}
    used: Counter[str] = Counter()
    seen_inputs: Counter[str] = Counter()
    for component in discover(inventory, policy):
        catalog = mac if is_mac(component) else shared
        for control in component["controls"]:
            key = control_key(component, control)
            if key in required_inputs:
                seen_inputs[key] += 1
            resolved = {
                pattern
                for expression in control["anchors"]
                for value in [expression, *component.get("anchorResolutions", {}).get(expression, [])]
                if (pattern := string_pattern(value)) is not None
            }
            if is_mac(component) and "tab.macSearchID" in control["anchors"]:
                resolved.update(player_tabs)
            if any(patterns_overlap(source, target) for source in resolved for target in catalog):
                continue
            exemption = excluded.get(key)
            if exemption is None:
                errors.append(
                    f"{component['file']}:{control['line']}: unregistered "
                    f"{component['name']}.{control['context']} {control['kind']} {control['label']}"
                    + (f" (uncatalogued anchors: {control['anchors']})" if control["anchors"] else "")
                )
            elif not exemption.get("reason", "").strip():
                errors.append(f"Coverage exclusion needs a reason: {key}")
            else:
                used[key] += 1
                for target in exemption.get("covered_by", []):
                    if not any(not pattern.startswith("*") and fnmatchcase(target, pattern) for pattern in catalog):
                        errors.append(f"Coverage exclusion points to a missing setting: {key} -> {target}")
    for key in sorted(required_inputs):
        if seen_inputs[key] != 1 or key in excluded:
            errors.append(f"Expected one independently checked input: {key}")
    for key, exemption in excluded.items():
        if used[key] != exemption["count"]:
            errors.append(
                f"Stale or widened coverage exclusion ({used[key]} found, "
                f"{exemption['count']} reviewed): {key}"
            )
    for name, boundary in policy.get("boundaries", {}).items():
        components = [component for component in inventory if component["name"] == name]
        if not boundary.get("reason", "").strip() or not components:
            errors.append(f"Stale or undocumented component boundary: {name}")
        actual = Counter(
            control_key(component, control)
            for component in components for control in component["controls"]
        )
        if actual != Counter(boundary["controls"]):
            errors.append(f"Component boundary changed: {name}; review its controls and call sites")
    anchors = {False: set(), True: set()}
    for component in inventory:
        for expression in component.get("anchors", []):
            if (pattern := string_pattern(expression)) is not None:
                anchors[is_mac(component)].add(pattern)
                if component["file"].startswith("Sources/TrackerSettingsUI/"):
                    anchors[True].add(pattern)
            elif is_mac(component) and expression == "tab.macSearchID":
                anchors[True].update(player_tabs)
    for component in inventory:
        for registration in component.get("registrations", []):
            pattern = string_pattern(registration["anchor"])
            if pattern is None:
                if registration["anchor"] not in policy.get("derived_anchors", {}):
                    errors.append(f"Unresolved catalog anchor: {registration}")
            elif not is_mac(component) and not any(patterns_overlap(pattern, anchor) for anchor in anchors[False]):
                errors.append(f"Catalog destination has no source anchor: {registration['id']}")
    for target in sorted(mac):
        if not any(patterns_overlap(target, anchor) for anchor in anchors[True]):
            errors.append(f"Mac catalog destination has no source anchor: {target}")
    return errors


def string_pattern(expression: str) -> str | None:
    if not expression.startswith('"') or not expression.endswith('"'):
        return None
    return re.sub(r"\\\([^)]*\)", "*", expression[1:-1])


def patterns_overlap(left: str, right: str) -> bool:
    # A bare computed/interpolated ID is not evidence that every destination exists.
    if not left or not right or left.startswith("*") or right.startswith("*"):
        return False
    return fnmatchcase(left, right) or fnmatchcase(right, left)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--inventory", required=True, type=Path)
    parser.add_argument("--policy", required=True, type=Path)
    args = parser.parse_args()
    try:
        inventory = json.loads(args.inventory.read_text())
        policy = json.loads(args.policy.read_text())
        errors = check(inventory, policy)
    except (OSError, ValueError, KeyError, TypeError) as error:
        print(f"Settings search coverage could not be checked: {error}", file=sys.stderr)
        return 1
    if errors:
        print("\n".join(errors), file=sys.stderr)
        return 1
    print(f"Settings search coverage: {len(discover(inventory, policy))} source components checked")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
