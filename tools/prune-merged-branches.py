#!/usr/bin/env python3
"""Delete branches whose work has landed on main. Dry run unless --apply.

--remote NAME removes remote branches whose tip is contained in --base. With
--landed-since REV only branches that a push brought in (REV..base) qualify, so
a branch freshly cut from main and not yet committed to is never mistaken for
finished work. --local removes merged local branches that no worktree has checked
out. Squash and rebase merges leave a tip that main does not contain; those
branches are always kept and need a person's decision.
"""

import argparse
import fnmatch
import json
import subprocess
import sys

PROTECTED = ("main", "master", "release/*", "copilot/prewarm/*")


def git(*args, check=True):
    return subprocess.run(["git", *args], capture_output=True, text=True, check=check)


def resolve(ref):
    result = git("rev-parse", "--verify", "--quiet", f"{ref}^{{commit}}", check=False)
    return result.stdout.strip() or None


def contains(base, tip):
    code = git("merge-base", "--is-ancestor", tip, base, check=False).returncode
    if code > 1:
        raise RuntimeError(f"Cannot compare {tip} with {base}")
    return code == 0


def refs(prefix):
    output = git("for-each-ref", "--format=%(refname)%09%(objectname)", prefix).stdout
    for line in output.splitlines():
        ref, tip = line.split("\t")
        name = ref[len(prefix):]
        if name != "HEAD":
            yield name, tip


def checked_out():
    held, path = {}, None
    for line in git("worktree", "list", "--porcelain").stdout.splitlines():
        if line.startswith("worktree "):
            path = line[len("worktree "):]
        elif line.startswith("branch refs/heads/"):
            held[line[len("branch refs/heads/"):]] = path
    return held


def open_pull_request_heads():
    try:
        result = subprocess.run(
            ["gh", "pr", "list", "--state", "open", "--limit", "1000", "--json", "headRefName"],
            capture_output=True, text=True)
    except OSError as error:
        raise RuntimeError(f"Cannot list open pull requests: {error}") from error
    if result.returncode != 0:
        raise RuntimeError(f"Cannot list open pull requests: {result.stderr.strip()}")
    return {item["headRefName"] for item in json.loads(result.stdout)}


def scan(args):
    """Return (rows, tally); a row is (kind, name, tip, keep_reason or None)."""
    base = resolve(args.base)
    if base is None:
        raise RuntimeError(f"Unknown base {args.base}")
    since = None
    if args.landed_since:
        since = None if set(args.landed_since) == {"0"} else resolve(args.landed_since)
        if since is None:
            print("No usable previous main commit; no branch counts as landed by this push.")
            return [], {}
    keep = list(args.keep)
    if args.keep_open_prs:
        keep += sorted(open_pull_request_heads())
    patterns = (*PROTECTED, *keep)
    held = checked_out() if args.local else {}
    targets = []
    if args.remote:
        targets.append(("remote", f"refs/remotes/{args.remote}/"))
    if args.local:
        targets.append(("local", "refs/heads/"))
    rows, tally = [], {"unmerged": 0, "landed earlier": 0}
    for kind, prefix in targets:
        for name, tip in sorted(refs(prefix)):
            if not contains(base, tip):
                tally["unmerged"] += 1
            elif since and contains(since, tip):
                tally["landed earlier"] += 1
            elif (f"{args.remote}/{name}" if kind == "remote" else name) == args.base:
                rows.append((kind, name, tip, "is the base"))
            elif any(fnmatch.fnmatchcase(name, pattern) for pattern in patterns):
                rows.append((kind, name, tip, "protected or has an open pull request"))
            elif kind == "local" and name in held:
                rows.append((kind, name, tip, f"checked out at {held[name]}"))
            else:
                rows.append((kind, name, tip, None))
    return rows, tally


def delete(args, kind, name, tip):
    if kind == "remote":
        git("push", args.remote, f"--force-with-lease=refs/heads/{name}:{tip}",
            f":refs/heads/{name}")
    else:
        git("update-ref", "-d", f"refs/heads/{name}", tip)
        git("config", "--remove-section", f"branch.{name}", check=False)


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("--remote", metavar="NAME", help="prune this remote's branches")
    parser.add_argument("--local", action="store_true", help="prune local branches")
    parser.add_argument("--base", default="origin/main", help="ref that must contain a branch")
    parser.add_argument("--landed-since", metavar="REV",
                        help="remote only: previous main tip; keep branches landed before it")
    parser.add_argument("--keep", action="append", default=[], metavar="GLOB",
                        help="extra branch name or glob to keep")
    parser.add_argument("--keep-open-prs", action="store_true",
                        help="remote only: keep heads of open pull requests (needs gh)")
    parser.add_argument("--fetch", action="store_true",
                        help="git fetch --prune the remote first (origin for --local)")
    parser.add_argument("--apply", action="store_true", help="delete instead of listing")
    args = parser.parse_args(argv)
    if not (args.remote or args.local):
        parser.error("choose --remote NAME and/or --local")
    if (args.landed_since or args.keep_open_prs) and (args.local or not args.remote):
        parser.error("--landed-since and --keep-open-prs apply to --remote only")
    try:
        if args.fetch:
            remote = args.remote or "origin"
            git("fetch", "--prune", "--no-tags", remote, f"+refs/heads/*:refs/remotes/{remote}/*")
        rows, tally = scan(args)
    except (RuntimeError, subprocess.CalledProcessError) as error:
        print(f"prune-merged-branches: {error}", file=sys.stderr)
        return 1
    failures = removed = 0
    for kind, name, tip, reason in rows:
        label = f"{args.remote}/{name}" if kind == "remote" else name
        if reason:
            print(f"keep    {label}  {tip[:9]}  {reason}")
            continue
        if not args.apply:
            print(f"would delete  {label}  {tip[:9]}  contained in {args.base}")
            continue
        try:
            delete(args, kind, name, tip)
            removed += 1
            print(f"deleted {label}  {tip[:9]}")
        except (RuntimeError, subprocess.CalledProcessError) as error:
            failures += 1
            detail = getattr(error, "stderr", None) or error
            print(f"failed  {label}: {str(detail).strip()}", file=sys.stderr)
    doomed = removed if args.apply else sum(1 for row in rows if row[3] is None)
    skipped = ", ".join(f"{count} {label}" for label, count in tally.items() if count)
    print(f"{doomed} {'deleted' if args.apply else 'to delete'}"
          f"{f'; kept untouched: {skipped}' if skipped else ''}.")
    return 1 if failures else 0


if __name__ == "__main__":
    raise SystemExit(main())
