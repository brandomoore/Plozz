#!/usr/bin/env python3
"""Reconcile GitHub stable releases against the public Apple builds, not uploads."""

import argparse
import os
from pathlib import Path
import runpy
import subprocess
import sys

ROAD = runpy.run_path(str(Path(__file__).with_name("discord-roadmap.py")))
ANN, BRIDGE = ROAD["ANN"], ROAD["BRIDGE"]
# The paired platforms are required even before the first Mac approval.
REQUIRED = {"TV_OS", "IOS"}
RELEASES = f"/repos/{BRIDGE.REPO}/releases"
START, END = "<!-- plozz-app-store:start -->", "<!-- plozz-app-store:end -->"


def store_block(entries):
    first = entries[0]
    versions = {row["marketing"] for row in entries}
    lines = [START, f"App Store version **{first['marketing']}**, build **{first['build']}**."
             if len(versions) == 1 else f"App Store build **{first['build']}**."]
    by_note = {}
    for row in entries:
        platform, = row["platforms"]
        by_note.setdefault((row["marketing"], row["notes"].strip()), []).append(ANN.PLATFORMS[platform])
    for (version, note), names in by_note.items():
        lines += ["", "**" + " and ".join(names) + "**" + (f" ({version})" if len(versions) > 1 else "")]
        if note:
            if START in note or END in note:
                raise BRIDGE.BridgeError("Unexpected release marker in Apple's notes.")
            lines += ["", note]
    return "\n".join([*lines, END])


def release_body(existing, block):
    if START not in existing and END not in existing:
        return block + ("\n\n" + existing if existing else "")
    if existing.count(START) != 1 or existing.count(END) != 1 or existing.index(END) < existing.index(START):
        raise BRIDGE.BridgeError("Malformed App Store section; refusing to overwrite the release.")
    return existing[:existing.index(START)] + block + existing[existing.index(END) + len(END):]


def plan(live, releases, latest):
    platforms = [platform for row in live for platform in row["platforms"]]
    if len(set(platforms)) != len(platforms) or not REQUIRED <= set(platforms) <= set(ANN.PLATFORMS):
        raise BRIDGE.BridgeError("Public Apple TV and iPhone/iPad builds are required.")
    grouped = {}
    for row in sorted(live, key=lambda row: sorted(row["platforms"])):
        grouped.setdefault(row["tag"], []).append(row)
    by_tag = {release["tag_name"]: release for release in releases}
    writes = []
    ordered = sorted(grouped.values(), key=lambda rows: (
        ANN.NOTES.version_parts(rows[0]["marketing"], (3,)), ANN.NOTES.build_parts(rows[0]["build"])
    ))
    for entries in ordered:
        first = entries[0]
        tag = first["tag"]
        wanted_latest = tag == ordered[-1][0]["tag"]
        old = by_tag.get(tag)
        if old is not None and old["draft"]:
            raise BRIDGE.BridgeError(f"{tag} has a human-owned draft; refusing to publish it.")
        if old is None:
            writes.append(("create", tag, {
                "name": f"{first['version']} ({first['build']})",
                "body": store_block(entries), "make_latest": str(wanted_latest).lower(),
            }))
            continue
        fields = {}
        body = old.get("body") or ""
        if old["prerelease"] or START in body or END in body:
            updated = release_body(body, store_block(entries))
            if updated != body:
                fields["body"] = updated
        if old["prerelease"]:
            fields["prerelease"] = False
        if (wanted_latest and tag != latest) or old["prerelease"]:
            fields["make_latest"] = str(wanted_latest).lower()
        if fields:
            writes.append(("edit", old["id"], fields))
    return writes, ordered[-1][0]["tag"]


def latest_tag(github):
    try:
        return github.call("GET", RELEASES + "/latest")["tag_name"]
    except BRIDGE.APIError as error:
        if error.status != 404:
            raise
        return None


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--apply", action="store_true", help="Apply changes; otherwise only report them.")
    args = parser.parse_args()
    if args.apply and (os.environ.get("GITHUB_REPOSITORY"), os.environ.get("GITHUB_REF")) != (
        BRIDGE.REPO, "refs/heads/main"
    ):
        raise BRIDGE.BridgeError("Publication requires this repository's main branch.")
    github = BRIDGE.API("GitHub", os.environ.get("GH_TOKEN"), write=args.apply)
    apple = BRIDGE.API("App Store Connect", ANN.apple_token())
    live = [ROAD["RES"]["verified_release_source"](row) for row in ROAD["app_store_builds"](apple, with_notes=True)]
    writes, latest = plan(live, github.pages(RELEASES), latest_tag(github))
    for action, target, fields in writes:
        print(f"{action} {target}: {', '.join(fields)}", flush=True)
        if not args.apply:
            continue
        if action == "create":
            # Unlike the REST create endpoint, --verify-tag refuses a missing
            # remote tag instead of silently tagging the default branch.
            subprocess.run(["gh", "release", "create", target, "--repo", BRIDGE.REPO, "--verify-tag",
                            "--title", fields["name"], "--latest=" + fields["make_latest"], "--notes-file", "-"],
                           input=fields["body"], text=True, check=True, timeout=60)
        else:
            github.call("PATCH", f"{RELEASES}/{target}", fields)
    if args.apply:
        remaining, _ = plan(live, github.pages(RELEASES), latest_tag(github))
        if remaining:
            raise BRIDGE.BridgeError("GitHub did not confirm the intended stable releases.")
    print(f"App Store Latest: {latest}; {len(writes)} change(s).")


if __name__ == "__main__":
    try:
        main()
    except (BRIDGE.BridgeError, ValueError, subprocess.SubprocessError) as error:
        sys.exit(str(error))
