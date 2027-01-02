#!/usr/bin/env python3
"""Close explicitly declared main fixes and separately notify verified TestFlight delivery."""

from __future__ import annotations

import argparse
from datetime import datetime
from functools import cache
import importlib.util
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import time
from urllib.parse import quote


ROOT = Path(__file__).resolve().parents[1]
SPEC = importlib.util.spec_from_file_location("testflight_announcements", ROOT / "tools/testflight-discord.py")
ANNOUNCEMENTS = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(ANNOUNCEMENTS)
BRIDGE = ANNOUNCEMENTS.BRIDGE
NOTES = ANNOUNCEMENTS.NOTES
Error = BRIDGE.BridgeError
AWAITING_LABEL = "awaiting release"
PLATFORMS = {"tvOS": "TV_OS", "iOS": "IOS"}
NAMES = {"tvOS": "Apple TV", "iOS": "iPhone and iPad"}
# Reviewed historical implementations without a fixing-commit trailer. These
# inform existing Discord cards only; never close issues or create receipts.
HISTORICAL_IMPLEMENTATIONS = {
    568: ("4208ceb0d8097330ed7c2ee23654177470669bd3", ("tvOS", "iOS")),
}
DECLARATION_KEYS = ("TestFlight-Issue:", "TestFlight-Fix:")
TRAILER = re.compile(
    r"(?:TestFlight-Issue: |TestFlight-Fix: #)([1-9][0-9]*) \[(tvOS|iOS|tvOS, *iOS|iOS, *tvOS)\]"
)
SESSION_FOOTER = re.compile(
    r"\n\n+(Copilot-Session: [0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12})\s*\Z"
)


class InvalidDeclaration(Error):
    pass


def git(*args, input=None, allow_nonancestor=False):
    result = subprocess.run(
        ["git", *args], cwd=ROOT, input=input, capture_output=True, text=True, timeout=60,
    )
    if allow_nonancestor and result.returncode == 1:
        return None
    if result.returncode != 0:
        raise Error(f"Git {args[0]} failed; source inclusion could not be verified.")
    return result.stdout.strip()


def ancestor(commit, source):
    return git("merge-base", "--is-ancestor", commit, source, allow_nonancestor=True) is not None


def reverted(commit, source):
    return bool(git(
        "log", "--format=%H", "--fixed-strings", f"--grep=This reverts commit {commit}.",
        f"{commit}..{source}",
    ))


def commit_declarations(commit, body):
    # Older clients appended this independent footer after an otherwise valid
    # trailer block. Normalize only that terminal metadata, never prose/examples.
    normalized = SESSION_FOOTER.sub(r"\n\1", body)
    trailers = git("interpret-trailers", "--parse", input=normalized + "\n").splitlines()
    declarations = [line for line in trailers if line.startswith(DECLARATION_KEYS)]
    raw = [line for line in body.splitlines() if line.startswith(DECLARATION_KEYS)]
    if not declarations or declarations != raw:
        raise InvalidDeclaration(f"{commit}: TestFlight declarations must be in the final trailer block.")
    result = []
    seen = set()
    for line in declarations:
        match = TRAILER.fullmatch(line)
        if not match:
            raise InvalidDeclaration(f"{commit}: invalid TestFlight declaration; expected TestFlight-Issue: 123 [tvOS,iOS].")
        number = int(match[1])
        if number in seen:
            raise InvalidDeclaration(f"{commit}: issue #{number} is declared more than once.")
        seen.add(number)
        result.append({"issue": number, "commit": commit, "platforms": sorted(p.strip() for p in match[2].split(","))})
    return result


def declared_fixes(sources=("HEAD",)):
    fixes = {}
    failures = []
    invalid = []
    competing = set()
    for commit in git(
        "log", "--topo-order", "--format=%H",
        "--grep=^TestFlight-Issue:", "--grep=^TestFlight-Fix:", *sources,
    ).splitlines():
        if not re.fullmatch(r"[0-9a-f]{40}", commit):
            raise Error("Git returned an invalid fixing commit.")
        body = git("show", "-s", "--format=%B", commit)
        try:
            declarations = commit_declarations(commit, body)
        except InvalidDeclaration as error:
            lines = [line for line in body.splitlines() if line.startswith(DECLARATION_KEYS)]
            references = [
                re.match(r"TestFlight-(?:Issue|Fix):\s*#?([1-9][0-9]*)(?=\s|\[|$)", line)
                for line in lines
            ]
            # A partially identified block is still unidentifiable: do not let
            # its recognized issues hide another malformed declaration.
            referenced = {int(match[1]) for match in references} if all(references) else set()
            invalid.append((commit, referenced, str(error)))
            continue
        for fix in declarations:
            number = fix["issue"]
            previous = fixes.get(number)
            if previous:
                if ancestor(commit, previous["commit"]):
                    continue
                if not ancestor(previous["commit"], commit):
                    pair = ", ".join(sorted((commit, previous["commit"])))
                    failures.append(f"Issue #{number} has competing fixes ({pair}); add one final declaration after integration.")
                    competing.add(number)
                    continue
            fixes[number] = fix
    for commit, referenced, failure in invalid:
        if referenced and all(
            number in fixes and number not in competing and ancestor(commit, fixes[number]["commit"])
            for number in referenced
        ):
            continue
        failures.append(failure)
        for number, fix in list(fixes.items()):
            # An unidentifiable declaration cannot authorize an older fix.
            # A new explicit declaration after the bad commit can supersede it.
            if (not referenced or number in referenced) and not ancestor(commit, fix["commit"]):
                del fixes[number]
    return sorted(
        (fix for number, fix in fixes.items() if number not in competing),
        key=lambda item: item["issue"],
    ), failures


def lint_declarations(base, head):
    base, head = (git("rev-parse", "--verify", "--end-of-options", f"{ref}^{{commit}}") for ref in (base, head))
    if not git("log", "-1", "--format=%H", "--grep=^TestFlight-Issue:", "--grep=^TestFlight-Fix:", f"{base}..{head}"):
        return
    _, existing = declared_fixes((base,))
    _, proposed = declared_fixes((base, head))
    problems = sorted(set(proposed) - set(existing))
    for sha in git("log", "--format=%H", "--grep=^TestFlight-Fix:", f"{base}..{head}").splitlines():
        problems.append(f"{sha}: use TestFlight-Issue: N [platforms], not the GitHub closing keyword TestFlight-Fix.")
    if problems:
        raise Error("\n".join(problems))


def verified_release_source(release):
    tag = NOTES.release_tag(release["build"])
    platform = "macOS" if release["platforms"] == {"MAC_OS"} else None
    source_tag = NOTES.source_tag(NOTES.load_catalog(NOTES.DEFAULT_CATALOG), release["build"], platform) if platform else tag
    source = git("rev-parse", "--verify", f"refs/tags/{source_tag}^{{commit}}")
    if not re.fullmatch(r"[0-9a-f]{40}", source):
        raise Error("A release tag has an invalid source commit.")
    catalog = NOTES.validate_catalog(json.loads(git("show", f"{source}:App/Resources/ReleaseNotes.json")))
    entry = NOTES.selected_release(catalog, tag, release["marketing"], release["build"], platform)
    return {**release, "source": source, "tag": tag, "version": entry["version"]}


def delivered_releases(apple, github, minimum):
    published = github.pages(f"/repos/{BRIDGE.REPO}/releases")
    result = []
    for release in ANNOUNCEMENTS.available_builds(apple, minimum, platforms=ANNOUNCEMENTS.RESOLUTION_PLATFORMS):
        if ANNOUNCEMENTS.published_release(release["build"], published) is None:
            continue
        result.append(verified_release_source(release))
    return result


def forum_availability(github, fixes, beta, store):
    """Return current build evidence, or invalidate a superseded implementation."""
    implementations = HISTORICAL_IMPLEMENTATIONS | {
        fix["issue"]: (fix["commit"], fix["platforms"]) for fix in fixes
    }

    @cache
    def lookup(number):
        if number not in implementations:
            return None
        commit, platforms = implementations[number]
        declared = datetime.fromisoformat(git("show", "-s", "--format=%cI", commit))
        if was_reopened(github, number, declared) or reverted(commit, "HEAD"):
            return BRIDGE.WITHDRAWN
        lines = []
        for platform in platforms:
            # External builds are in ascending version/build order. Don't fall
            # back to an older beta if the latest one withdrew the change.
            for channel, releases in (("App Store", store), ("TestFlight", beta)):
                release = next((r for r in reversed(releases) if PLATFORMS[platform] in r["platforms"]), None)
                if release and ancestor(commit, release["source"]) and not reverted(commit, release["source"]):
                    lines.append(f"**{NAMES[platform]}:** {channel} {release['version']} (build {release['build']})")
                    break
        return "\n".join(lines)

    return lookup


def resolution_body(receipt, *, on_main=False, delivery_known=True):
    metadata = BRIDGE.RESOLUTION_HEADER + json.dumps(receipt, sort_keys=True, separators=(",", ":")) + " -->"
    lines = []
    for platform in BRIDGE.RESOLUTION_PLATFORMS:
        if delivery := receipt["deliveries"].get(platform):
            lines.append(
                f"- **{NAMES[platform]}:** fixed in **build {delivery['build']}** "
                f"(Plozz {delivery['version']}). "
                f"[Release notes](https://github.com/{BRIDGE.REPO}/releases/tag/{delivery['tag']})"
            )
    missing = set(receipt["platforms"]) - set(receipt["deliveries"])
    if missing:
        names = ", ".join(NAMES[p] for p in BRIDGE.RESOLUTION_PLATFORMS if p in missing)
        text = (f"Fixed on `main`. The fix is coming in the next TestFlight release for {names}."
                if on_main else f"Implemented; **awaiting external TestFlight availability for {names}**.")
        if on_main and not delivery_known:
            text = f"Fixed on `main`. External TestFlight availability has not yet been verified for {names}."
    elif receipt["status"] == "awaiting_release":
        text = "Delivery history is recorded below. A current build has not been verified for every affected platform."
    else:
        text = f"The fix has reached external TestFlight testers. [Update in TestFlight]({ANNOUNCEMENTS.TESTFLIGHT})."
    if lines:
        text += "\n\n" + "\n".join(lines)
    text += (
        f"\n\n[Fixing commit `{receipt['commit'][:9]}`]"
        f"(https://github.com/{BRIDGE.REPO}/commit/{receipt['commit']})."
    )
    return metadata + "\n\n" + text


def fix_record(comments, fix):
    matches = {}
    for comment in comments:
        if receipt := BRIDGE.release_resolution(comment, fix["issue"]):
            if receipt["commit"] == fix["commit"]:
                if receipt["platforms"] != fix["platforms"]:
                    raise Error(f"Issue #{fix['issue']}'s recorded platforms differ from its fixing commit.")
                delivered = receipt["status"] == "delivered"
                if delivered in matches:
                    raise Error(f"Issue #{fix['issue']} has duplicate release records; refusing an ambiguous update.")
                matches[delivered] = (comment, receipt)
    return matches.get(True) or matches.get(False) or (None, {**fix, "deliveries": {}, "status": "awaiting_release"})


def was_reopened(github, number, declared_at):
    return any(
        event.get("event") == "reopened"
        and datetime.fromisoformat(event["created_at"].replace("Z", "+00:00")) >= declared_at
        for event in github.pages(f"/repos/{BRIDGE.REPO}/issues/{number}/events")
    )


def ensure_awaiting_label(github, issue):
    if AWAITING_LABEL in {label["name"] for label in issue.get("labels", [])}:
        return
    path = f"/repos/{BRIDGE.REPO}/labels/{quote(AWAITING_LABEL, safe='')}"
    try:
        github.call("GET", path)
    except BRIDGE.APIError as error:
        if error.status != 404:
            raise
        github.call("POST", f"/repos/{BRIDGE.REPO}/labels", {
            "name": AWAITING_LABEL, "color": "d4c5f9",
            "description": "Implemented; awaiting verified external TestFlight delivery.",
        })
    github.call("POST", f"/repos/{BRIDGE.REPO}/issues/{issue['number']}/labels", {"labels": [AWAITING_LABEL]})


def resolve_issues(github, fixes, releases, *, publish=False, delivery_known=True):
    failures = []
    for fix in fixes:
        number = fix["issue"]
        path = f"/repos/{BRIDGE.REPO}/issues/{number}"
        try:
            issue = github.call("GET", path)
            if "pull_request" in issue:
                raise Error(f"#{number} is a pull request, not an issue.")
            closed = issue["state"] == "closed"
            if closed and (issue.get("state_reason") != "completed" or
                           AWAITING_LABEL not in {label["name"] for label in issue.get("labels", [])}):
                continue
            comments = github.pages(path + "/comments")
            comment, receipt = fix_record(comments, fix)
            if closed and comment is None and not any(
                prior and prior["status"] == "awaiting_release" and ancestor(prior["commit"], fix["commit"])
                for prior in (BRIDGE.release_resolution(c, number) for c in comments)
            ):
                continue  # Follow a superseding declaration, but never enroll by label alone.
            previously_delivered = receipt["status"] == "delivered"
            declared_at = datetime.fromisoformat(git("show", "-s", "--format=%cI", fix["commit"]))
            if was_reopened(github, number, declared_at):
                print(f"Issue #{number}: reopened after this fix; requires a new fixing-commit declaration.")
                continue
            if reverted(fix["commit"], "HEAD"):
                print(f"WARNING: issue #{number}'s fixing commit was reverted; leaving it open.")
                continue
            on_main = ancestor(fix["commit"], "HEAD")
            available = set()
            for release in releases:
                if not ancestor(fix["commit"], release["source"]) or reverted(fix["commit"], release["source"]):
                    continue
                for platform in fix["platforms"]:
                    if PLATFORMS[platform] in release["platforms"]:
                        available.add(platform)
                        receipt["deliveries"].setdefault(platform, {
                            key: release[key] for key in ("build", "version", "tag", "source")
                        })
            ready = available == set(fix["platforms"])
            if not on_main and not available:
                continue
            if ready:
                receipt["status"] = "delivered"
            elif previously_delivered:
                if not on_main:
                    continue
                # Finish interrupted main closure/label cleanup without announcing delivery again.
                ready = True
            body = resolution_body(receipt, on_main=on_main, delivery_known=delivery_known)
            close = not closed and (on_main or ready)
            print(f"Issue #{number}: {receipt['status']}{'; close' if close else ''} ({'sync' if publish else 'check'})")
            if not publish:
                continue
            # Recheck after the source/API reads; do not overwrite a new human decision.
            current = github.call("GET", path)
            if current["state"] != issue["state"] or current["updated_at"] != issue["updated_at"]:
                print(f"WARNING: issue #{number} changed during verification; deferred to the next run.")
                continue
            if comment is None or (ready and not previously_delivered):
                comment = github.call("POST", path + "/comments", {"body": body})
            elif comment["body"] != body:
                github.call("PATCH", f"/repos/{BRIDGE.REPO}/issues/comments/{comment['id']}", {"body": body})
            if not ready:
                ensure_awaiting_label(github, current)
            if was_reopened(github, number, declared_at):
                print(f"WARNING: issue #{number} was reopened during notification; not closing it.")
                continue
            current = github.call("GET", path)
            if current["state"] != issue["state"]:
                continue
            if ready and AWAITING_LABEL in {label["name"] for label in current.get("labels", [])}:
                github.call("DELETE", path + "/labels/" + quote(AWAITING_LABEL, safe=""))
            if not close:
                continue
            github.call("PATCH", path, {"state": "closed", "state_reason": "completed"})
            verified = github.call("GET", path)
            if verified["state"] != "closed" or verified.get("state_reason") != "completed":
                raise Error(f"Issue #{number}'s completed state did not persist.")
        except (Error, ValueError, KeyError, TypeError) as error:
            detail = str(error) if isinstance(error, Error) else "Invalid resolution metadata or API response."
            failures.append((error, f"Issue #{number}: {detail}"))
    BRIDGE.raise_sync_failures(failures)


CHECK_ERRORS = (Error, ValueError, KeyError, TypeError, subprocess.SubprocessError)


def diagnostic(level, message):
    for line in message.splitlines():
        if os.environ.get("GITHUB_ACTIONS") == "true":
            print(f"::{level}::{line.replace('%', '%25')}", flush=True)
        else:
            print(f"{level.upper()}: {line}", file=sys.stderr)


def synchronize(publish):
    if publish and os.environ.get("TESTFLIGHT_RESOLUTION_ENABLED") != "true":
        raise Error("TestFlight issue resolution is not explicitly enabled.")
    github = BRIDGE.API("GitHub", os.environ.get("GITHUB_TOKEN"), write=publish)
    failures = []
    releases = []
    availability = None
    try:
        apple = BRIDGE.API("App Store Connect", ANNOUNCEMENTS.apple_token())
        releases = delivered_releases(
            apple, github, NOTES.build_parts(os.environ.get("TESTFLIGHT_DISCORD_MIN_BUILD", "")),
        )
    except CHECK_ERRORS as error:
        failures.append((error, str(error) if isinstance(error, Error) else "External release verification failed."))
    try:
        fixes, declaration_failures = declared_fixes(("HEAD", *(release["source"] for release in releases)))
        for warning in declaration_failures:
            diagnostic("warning", warning)
        resolve_issues(github, fixes, releases, publish=publish, delivery_known=not failures)
        if not fixes:
            print("No eligible TestFlight declarations on main or available release tags; no GitHub issues changed.")
    except CHECK_ERRORS as error:
        failures.append((error, str(error) if isinstance(error, Error) else "Invalid release metadata or source history."))
    if os.environ.get("DISCORD_BRIDGE_ENABLED") == "true":
        if not failures:
            try:
                published = github.pages(f"/repos/{BRIDGE.REPO}/releases")
                store = [verified_release_source(row) for row in ANNOUNCEMENTS.app_store_builds(apple)
                         if ANNOUNCEMENTS.published_release(row["build"], published) is not None]
                availability = forum_availability(github, fixes, releases, store)
            except CHECK_ERRORS as error:
                failures.append((error, str(error) if isinstance(error, Error) else "App Store verification failed."))
        try:
            BRIDGE.sync_release_resolutions(
                BRIDGE.API("Discord", os.environ.get("DISCORD_BOT_TOKEN"), write=publish),
                github, publish=publish, availability=availability,
            )
        except CHECK_ERRORS as error:
            failures.append((error, str(error) if isinstance(error, Error) else "Forum delivery verification failed."))
    else:
        print("Discord issue mirroring is disabled; no Discord posts changed.")
    BRIDGE.raise_sync_failures(failures)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--lint", nargs=2, metavar=("BASE", "HEAD"), help="Check incoming declarations offline.")
    mode.add_argument("--mode", choices=("check", "sync"), default="check")
    parser.add_argument("--recover", action="store_true", help="Retry once after a temporary service failure.")
    args = parser.parse_args()
    for attempt in range(2):
        try:
            if args.lint:
                lint_declarations(*args.lint)
            else:
                synchronize(args.mode == "sync")
            return 0
        except CHECK_ERRORS as error:
            detail = str(error) if isinstance(error, Error) else "Invalid configuration, source history, or API response."
            if args.recover and not args.lint and not attempt and BRIDGE.retryable_failure(error):
                diagnostic("warning", f"{detail}\nRetrying once in 20 seconds with fresh remote state.")
                time.sleep(20)
                continue
            diagnostic("error", detail)
            return 1


if __name__ == "__main__":
    sys.exit(main())
