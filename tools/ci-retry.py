#!/usr/bin/env python3
"""Recover a completed CI attempt that failed only because Apple runners were unavailable."""

import argparse
import json
import subprocess
from urllib.parse import quote


REPO = "brandomoore/Plozz"
NO_RUNNER = "The job was not acquired by Runner of type hosted even after multiple attempts"


def read(path):
    return json.loads(subprocess.check_output(["gh", "api", f"repos/{REPO}/{path}"], timeout=30))


def capacity_jobs(jobs):
    missed = []
    skipped = False
    for job in jobs:
        result = job["conclusion"]
        if result == "success":
            continue
        if job["name"] == "Build and test tvOS app" and result == "failure":
            if [s["name"] for s in job["steps"] if s["conclusion"] == "failure"] == ["Require every CI lane to succeed"]:
                continue
        if result == "skipped":
            skipped = True
            continue
        if (result != "cancelled" or job["runner_id"] or job["runner_name"] or job["steps"]
                or job["labels"] not in (["macos-26"], ["xcode-27"])):
            return []
        annotations = read(f"check-runs/{job['id']}/annotations")
        if not any(a["annotation_level"] == "failure" and a["message"] == NO_RUNNER for a in annotations):
            return []
        missed.append(job["name"])
    if skipped and missed != ["Deterministic preflight"]:
        return []
    return missed


def recover(run_id, attempt, *, apply):
    path = f"actions/runs/{run_id}"
    run = read(path)
    if (run["path"] != ".github/workflows/ci.yml" or run["event"] not in ("push", "workflow_dispatch")
            or (run["head_repository"] or {}).get("full_name") != REPO
            or run["status"] != "completed" or run["conclusion"] != "failure"
            or run["run_attempt"] != attempt or not 1 <= attempt <= 2):
        return "Not an eligible completed CI attempt."
    page = read(f"{path}/attempts/{attempt}/jobs?per_page=100")
    if len(page["jobs"]) != page["total_count"]:
        raise ValueError("Incomplete CI job inventory")
    missed = capacity_jobs(page["jobs"])
    if not missed:
        return "Not a runner-only failure."

    branch = quote(run["head_branch"], safe="")
    refs = read(f"git/matching-refs/heads/{branch}")
    if not any(ref["ref"] == f"refs/heads/{run['head_branch']}" and ref["object"]["sha"] == run["head_sha"]
               for ref in refs):
        return "No current branch at this revision."
    runs = read(f"actions/workflows/ci.yml/runs?branch={branch}&per_page=100")["workflow_runs"]
    latest = next((item for item in runs if item["event"] in ("push", "workflow_dispatch")
                   and (item["head_repository"] or {}).get("full_name") == REPO), None)
    if (not latest or latest["id"] != run_id or latest["run_attempt"] != attempt
            or latest["status"] != "completed" or latest["conclusion"] != "failure"):
        return "A newer commit, run or attempt superseded this request."
    if apply:
        subprocess.run(["gh", "run", "rerun", str(run_id), "--repo", REPO, "--failed"], check=True, timeout=60)
    return ("Requested retry: " if apply else "Would retry: ") + ", ".join(missed)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("run_id", type=int)
    parser.add_argument("attempt", type=int)
    parser.add_argument("--apply", action="store_true")
    args = parser.parse_args()
    print(recover(args.run_id, args.attempt, apply=args.apply))
