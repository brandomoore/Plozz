#!/usr/bin/env python3
"""Reads a recorded app log and reports how long Live TV took to show saved listings after opening.

    python3 tools/live-tv-open-report.py app.log

Exit status: 0 when saved rows had listings within --limit seconds (default 1) of being on screen,
1 when they took longer or never did, 2 when the log holds no Live TV open. Only times and counts are
printed: no channel, provider or address text is copied from the log.

"Listings visible" is the app's `savedListings` line, or a completed guide batch; an older build logs
no `savedListings` line, so there it is the first completed batch.
"""
import argparse
import datetime
import re
import sys

STAMP = re.compile(r"(\d{4}-\d\d-\d\d \d\d:\d\d:\d\d\.\d+)")
BATCH = re.compile(r"IPTV_GUIDE batch=([0-9A-F-]+) event=(begin|complete)\b")


def seconds(line):
    match = STAMP.search(line)
    if not match:
        return None
    return datetime.datetime.strptime(match.group(1)[:26], "%Y-%m-%d %H:%M:%S.%f").timestamp()


def read(lines):
    opened = rows = None
    lineups = []
    unchanged = 0
    began, batches, saved = {}, [], []
    for line in lines:
        at = seconds(line)
        if at is None:
            continue
        if "LIVE_TV event=destinationActive active=true" in line and opened is None:
            opened = at
        if opened is None:
            continue
        if "LIVE_TV event=lineupApplied" in line:
            lineups.append(at - opened)
        if "LIVE_TV event=serverLineupUnchanged" in line:
            unchanged += 1
        if rows is None and ("LIVE_TV event=lineupApplied" in line or "LIVE_TV event=lastSeenRows" in line
                             or ("event=destinationActive active=true" in line and re.search(r"channels=[1-9]", line))):
            rows = at - opened
        if "LIVE_TV event=savedListings" in line:
            saved.append(at - opened)
        match = BATCH.search(line)
        if match:
            identifier, event = match.groups()
            if event == "begin":
                began[identifier] = at
            elif identifier in began:
                start = began.pop(identifier)
                batches.append((start - opened, at - opened))
    return opened, rows, lineups, unchanged, batches, saved


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("log")
    parser.add_argument("--limit", type=float, default=1.0, help="seconds saved rows may wait for listings")
    args = parser.parse_args(argv)
    with open(args.log, errors="replace") as handle:
        opened, rows, lineups, unchanged, batches, saved = read(handle)
    if opened is None:
        print("no Live TV open in this log")
        return 2

    def text(value):
        return "never" if value is None else f"{value:.2f}s"

    visible = saved + [end for _, end in batches]
    first = min(visible, default=None)
    last = max(visible, default=None)
    print(f"rows on screen after opening:   {text(rows)}")
    print(f"first listings visible:         {text(first)}")
    print(f"last listings visible:          {text(last)}")
    print(f"lineup applications:            {len(lineups)} at {', '.join(f'{v:.2f}s' for v in lineups) or '-'}"
          f" (unchanged, skipped: {unchanged})")
    print(f"guide batches:                  {len(batches)}, slowest {text(max((e - s for s, e in batches), default=None))}")
    if rows is None or first is None or first - rows > args.limit:
        print(f"FAIL: saved rows waited more than {args.limit:g}s for listings")
        return 1
    print("PASS")
    return 0


if __name__ == "__main__":
    sys.exit(main())
