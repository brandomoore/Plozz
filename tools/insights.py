#!/usr/bin/env python3
"""Read only the same rounded weekly percentages published on plozz.app."""

import argparse
import json
import sys
import urllib.error
import urllib.request
from datetime import date, timedelta

URL = "https://plozz.app/stats/weekly.json"
PLATFORMS = ("tv", "iphone", "ipad", "mac")
SOURCES = ("plex", "jellyfin", "emby", "silo", "subsonic", "mediaShare", "iptv", "smb", "webDAV", "nfs", "sftp", "ftp")
FEATURES = ("video", "music", "live", "downloads", "trackers", "dual", "direct", "transcode", "hevc", "h264")
METRICS = PLATFORMS + SOURCES + FEATURES


def summarize(reports, metric=None, weeks=1):
    if not isinstance(reports, list) or len(reports) != 13:
        raise ValueError("expected 13 closed weeks")
    previous = None
    output = []
    for report in reports:
        if not isinstance(report, dict) or not isinstance(report.get("metrics"), dict):
            raise ValueError("expected a weekly metrics object")
        monday = date.fromisoformat(report["date"])
        if monday.weekday() or (previous and monday - previous != timedelta(days=7)):
            raise ValueError("expected consecutive Mondays")
        previous = monday
        values = {}
        for key in (metric,) if metric else METRICS:
            if key not in report["metrics"]:
                continue
            pair = report["metrics"][key]
            if not isinstance(pair, list) or len(pair) != 2 or not all(
                type(n) is int and 0 <= n <= 100 and n % 5 == 0 for n in pair
            ):
                raise ValueError(f"invalid published percentages for {key}")
            values[key] = {"adoption_pct": pair[0]}
            if key not in PLATFORMS:
                values[key]["frequency_pct_of_20"] = pair[1]
        output.append({"week": monday.isoformat(), "metrics": values})
    selected = output[-weeks:]
    return {
        "source": URL,
        "scope": "Opt-in reports, rounded to 5 points. Missing means unpublished, not zero.",
        "metric": metric,
        "status": "published" if any(row["metrics"] for row in selected) else "unpublished",
        "weeks": selected,
    }


def main():
    parser = argparse.ArgumentParser(
        description="Print public Plozz usage as JSON. Defaults to the newest closed week, not the last nonempty week.",
        epilog="Example: python3 tools/insights.py dual --weeks 13 (dual subtitles). "
               "Adoption = share of reports. Frequency = average uses among adopters as a percentage of 20.",
    )
    parser.add_argument("metric", nargs="?", choices=METRICS, help="Optional local selection, never sent to the server")
    parser.add_argument("--weeks", type=int, choices=range(1, 14), default=1, help="Number of consecutive closed weeks")
    args = parser.parse_args()
    request = urllib.request.Request(URL, headers={"User-Agent": "Plozz-Community-Insights/1", "Accept": "application/json"})
    try:
        with urllib.request.urlopen(request, timeout=10) as response:
            result = summarize(json.load(response), args.metric, args.weeks)
    except (OSError, urllib.error.URLError, KeyError, TypeError, ValueError) as error:
        print(f"Cannot read {URL}: {error}. Check the public feed before citing results.", file=sys.stderr)
        return 1
    print(json.dumps(result, separators=(",", ":")))
    return 0


if __name__ == "__main__":
    sys.exit(main())
