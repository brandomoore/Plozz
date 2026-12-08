#!/usr/bin/env python3
"""Freeze a small, pre-judged public TMDB search sample or score the Swift XCTest replay."""
import argparse
import datetime
import json
import os
from pathlib import Path
import re
import time
import urllib.parse
import urllib.request

REPORT = [
    ("Halloween", [("Halloween", "movie", 1978)]),
    ("Halloween II", [("Halloween II", "movie", 1981)]),
    ("Time 2021", [("Time", "tv", 2021)]),
    ("War", [("War", "movie", 2007), ("War", "tv", 2025)]),
    ("Alien", [("Alien", "movie", 1979)]),
    ("Dune", [("Dune", "movie", 1984), ("Dune", "movie", 2021)]),
    ("The Bear", [("The Bear", "tv", 2022)]),
    ("Severance", [("Severance", "tv", 2022)]),
    ("It", [("It", "movie", 2017)]),
    ("Blade Runner 2049", [("Blade Runner 2049", "movie", 2017)]),
    ("Spirited Away", [("Spirited Away", "movie", 2001)]),
    ("The Office", [("The Office", "tv", 2001), ("The Office", "tv", 2005)]),
]
CONTROL = [
    ("Star Trek (2009)", [("Star Trek", "movie", 2009)]),
    ("Ghosts 2019", [("Ghosts", "tv", 2019)]),
    ("Heat", [("Heat", "movie", 1995)]),
    ("Alien: Romulus", [("Alien: Romulus", "movie", 2024)]),
    ("The Thing 1982", [("The Thing", "movie", 1982)]),
    ("Crash 1996", [("Crash", "movie", 1996)]),
    ("Up", [("Up", "movie", 2009)]),
    ("Seven Samurai", [("Seven Samurai", "movie", 1954)]),
    ("Kiki's Delivery Service", [("Kiki's Delivery Service", "movie", 1989)]),
    ("Chernobyl", [("Chernobyl", "tv", 2019)]),
    ("Ghost in the Shell 1995", [("Ghost in the Shell", "movie", 1995)]),
    ("Fargo (2014)", [("Fargo", "tv", 2014)]),
]
# A separate challenge set; do not pool it into the original exact-title/year score.
CHALLENGE = [
    ("hallwoeen", [("Halloween", "movie", 1978)]),
    ("Hallowen II", [("Halloween II", "movie", 1981)]),
    ("blade run", [("Blade Runner", "movie", 1982), ("Blade Runner 2049", "movie", 2017)]),
    ("severan", [("Severance", "tv", 2022)]),
    ("spirited aw", [("Spirited Away", "movie", 2001)]),
    ("Sen to Chihiro no kamikakushi", [("Spirited Away", "movie", 2001)]),
    ("千と千尋の神隠し", [("Spirited Away", "movie", 2001)]),
    ("war of the wor", [("War of the Worlds", "movie", 2005), ("The War of the Worlds", "movie", 1953)]),
    ("dark knight", [("The Dark Knight", "movie", 2008)]),
    ("spider man into the spider verse", [("Spider-Man: Into the Spider-Verse", "movie", 2018)]),
    ("beatlejuice", [("Beetlejuice", "movie", 1988)]),
    ("mononoke hime", [("Princess Mononoke", "movie", 1997)]),
]
SPELLING = {
    "hallwoeen": "halloween", "Hallowen II": "halloween ii", "beatlejuice": "beetlejuice",
    "severacne": "severance", "intrestellar": "interstellar", "ratatouile": "ratatouille",
}
TYPO_CONTROLS = [
    ("severacne", [("Severance", "tv", 2022)]),
    ("intrestellar", [("Interstellar", "movie", 2014)]),
    ("ratatouile", [("Ratatouille", "movie", 2007)]),
]
NEGATIVES = [("qzxvplmrt", []), ("zzqqxxzzqq", []), ("qzxv 2097", [])]
# Keep same-named films and shows distinct and count a missing candidate as a retrieval miss.
COMPACT = {
    "spiderman": "movie:557", "antman": "movie:102899", "xmen": "movie:36657",
    "walle": "movie:10681", "kickass": "movie:23483", "faceoff": "movie:754",
    "the ateam": "movie:34544", "the xfiles": "tv:4087", "ironman": "movie:1726",
    "pointbreak": "movie:1089", "meninblack": "movie:607", "backtothefuture": "movie:105",
}


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args):
        return None


def capture(out):
    access = os.environ.get("TMDB_BEARER_TOKEN")
    if not access:
        raise SystemExit("Set TMDB_BEARER_TOKEN for the official TMDB API.")
    if out.exists():
        raise SystemExit("Output already exists; use the frozen file for comparisons or choose a new path.")
    client = urllib.request.build_opener(NoRedirect())

    def candidates(query):
        params = dict(query=query, language="en-US", page=1, include_adult="false")
        url = "https://api.themoviedb.org/3/search/multi?" + urllib.parse.urlencode(params)
        req = urllib.request.Request(url, headers={"Authorization": "Bearer " + access, "Accept": "application/json"})
        with client.open(req, timeout=12) as res:
            page = json.load(res)
        time.sleep(0.13)
        rows = []
        for r in page["results"]:
            media = r["media_type"]
            if media not in ("movie", "tv") or r.get("adult"):
                continue
            date = r.get("release_date") or r.get("first_air_date") or ""
            rows.append(dict(id=f"{media}:{r['id']}", title=r.get("title") or r.get("name"),
                             original=r.get("original_title") or r.get("original_name"), kind=media,
                             year=int(date[:4]) if date[:4].isdigit() else None, popularity=r.get("popularity")))
        return rows

    cases = []
    for split, batch in [("report-and-common", REPORT), ("controls", CONTROL), ("challenge", CHALLENGE),
                         ("typo-controls", TYPO_CONTROLS), ("no-intended-match", NEGATIVES),
                         ("compact-title", [(q, []) for q in COMPACT])]:
        for q, targets in batch:
            rows = candidates(q)
            m = re.fullmatch(r"(.+?)\s+(?:\([0-9]{4}\)|[0-9]{4})", q)
            case = dict(split=split, query=q, targets=[dict(title=t,kind=k,year=y) for t,k,y in targets],
                        rows=rows, stemRows=candidates(m[1]) if m else [])
            if q in SPELLING:
                case.update(spelling=SPELLING[q], correctedRows=candidates(SPELLING[q]))
            if split == "compact-title":
                case["targetIDs"] = [COMPACT[q]]
            cases.append(case)
    out.parent.mkdir(parents=True, exist_ok=True)
    with out.open("x") as f:
        json.dump(dict(date=datetime.datetime.now(datetime.timezone.utc).isoformat(),
                       language="en-US", source="TMDB search/multi first page", cases=cases), f, ensure_ascii=False)
    print("Saved", len(cases), "judged queries to", out)


def report(log, corpus):
    rows = [json.loads(s.partition("SEARCH_JUDGED ")[2]) for s in log.read_text().splitlines()
            if s.startswith("SEARCH_JUDGED ")]
    cases = json.loads(corpus.read_text())["cases"]
    expected = {(c["split"], c["query"]) for c in cases}
    if not rows or len(rows) != len(cases) or len(expected) != len(rows) or expected != {(r["split"], r["query"]) for r in rows}:
        raise SystemExit("Expected one judgment per case; provide the matching frozen corpus and complete Swift run.")
    for split in dict.fromkeys(r["split"] for r in rows):
        subset = [r for r in rows if r["split"] == split]
        if split == "no-intended-match":
            print(f"{split} ({len(subset)} cases): {sum(r['returned'] for r in subset)} results returned")
            continue
        print(f"{split} ({len(subset)} cases): top 1 / top 3 / in candidate pool")
        for arm in ("raw", "textOnly", "popularityOnly", "tieOnly", "yearOnly", "current"):
            print(f"  {arm}: " + " / ".join(str(sum(0 < r[arm] <= n for r in subset)) for n in (1, 3, float("inf"))))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    cmd = parser.add_subparsers(dest="action", required=True)
    cmd.add_parser("capture").add_argument("output", type=Path)
    summary = cmd.add_parser("report")
    summary.add_argument("log", type=Path)
    summary.add_argument("corpus", type=Path)
    args = parser.parse_args()
    if args.action == "capture":
        capture(args.output)
    else:
        report(args.log, args.corpus)
