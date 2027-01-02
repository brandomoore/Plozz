#!/usr/bin/env python3
"""Gate matched Apple TV runs on playback and concurrent guide travel."""

import argparse
import json
import math
import re
import sys
from pathlib import Path
from statistics import median

from performance import timing_budget
from iptv_media import PROFILES

SUCCESS = "** TEST EXECUTE SUCCEEDED **"
TIMINGS = ("select_ms", "motion_ms", "gap_ms")
COUNTERS = ("frames", "stalls", "rebuffers")
FOCUS_ROUTE = [*range(1, 13), *range(11, -1, -1)]


def p95(values):
    return sorted(values)[math.ceil(0.95 * len(values)) - 1]


def positive(fields, key):
    value = float(fields[key])
    if not math.isfinite(value) or value <= 0:
        raise ValueError(f"invalid {key}")
    return value


def records(path, markers):
    with path.open(encoding="utf-8") as log:
        for number, line in enumerate(log, 1):
            if re.search(r"(?:Test Case .*|testIPTVLab.*)\b(?:skipped|failed)\b"
                         r"|\*\* TEST (?:EXECUTE )?FAILED \*\*", line, re.I):
                raise ValueError(f"{path}:{number}: failed or skipped test")
            # Device stdout can follow a partially flushed OS log on the same line.
            if markers == "GUIDE_TRAVEL " and markers in line:
                line = line[line.index(markers):]
            if line.strip().startswith(markers):
                yield line.strip()


def fields(line):
    marker, _, text = line.partition(" ")
    result = {}
    for token in re.sub(r",\s+", ",", text).split():
        key, sep, value = token.partition("=")
        if not sep or not value or key in result:
            raise ValueError(f"malformed or unsuccessful {marker}")
        result[key] = value
    return result


def tunes(path):
    lines = list(records(path, ("IPTV_LAB ", "LIVE_TUNE ", SUCCESS)))
    if not lines or not lines[0].startswith("IPTV_LAB ") or lines[-1] != SUCCESS:
        raise ValueError(f"{path}: expected IPTV_LAB header and {SUCCESS}")
    header = fields(lines[0])
    pairs = int(header["pairs"])
    preview = {"0": "false", "1": "true"}.get(header["preview"])
    channels = {"public-1", "public-2", "public-3"} if header["profile"] == "public" else {"lab-1", "lab-2"}
    if (not 1 <= pairs <= 30 or not 12 <= int(header["seconds"]) <= 3600
            or header["profile"] not in (*PROFILES, "public") or not header["device"] or not header["source"]
            or not 2 <= int(header["channels"]) <= 20000 or not 0 <= int(header["days"]) <= 7
            or len(lines) != 2 + pairs * len(channels)):
        raise ValueError(f"{path}: incomplete LIVE_TUNE pairs or invalid IPTV_LAB header")
    samples = {}
    for line in lines[1:-1]:
        if not line.startswith("LIVE_TUNE "):
            raise ValueError(f"{path}: multiple runs")
        row = fields(line)
        pair = int(row["pair"])
        key = row["format"], pair
        if row["format"] not in channels or not 0 <= pair < pairs or key in samples:
            raise ValueError(f"{path}: invalid or duplicate pair {key}")
        if row["rewind"] != "true" or row["preview"] != preview:
            raise ValueError(f"{path}: invalid rewind or preview for {key}")
        metrics = {name: positive(row, name) for name in TIMINGS}
        for name in COUNTERS:
            metrics[name] = int(row[name])
            if metrics[name] < 0:
                raise ValueError(f"{path}: negative {name} for {key}")
        if metrics["frames"] <= 5 or metrics["motion_ms"] < metrics["select_ms"]:
            raise ValueError(f"{path}: insufficient moving video for {key}")
        samples[key] = (row["preview"], row["route"], metrics)
    return lines[0], samples


def guide(path):
    rows = list(records(path, "GUIDE_TRAVEL "))
    if (len(rows) != 9 or not rows[0].startswith("GUIDE_TRAVEL setup ")
            or rows[1] not in ("GUIDE_TRAVEL source=iptv route=localHLS", "GUIDE_TRAVEL source=iptv route=nativeHLS")
            or rows[-1] != "GUIDE_TRAVEL PASS"):
        raise ValueError(f"{path}: expected integrated IPTV playback and six completed guide passes")
    tails, cpus = [], []
    for rep, line in enumerate(rows[2:-1]):
        row = fields(line)
        if int(row["rep"]) != rep or positive(row, "media") <= 0.8 * positive(row, "elapsed"):
            raise ValueError(f"{path}: invalid rep or stalled playback at rep={rep}")
        route, gaps = (json.loads(row[key]) for key in ("route", "gapsUs"))
        if (route != FOCUS_ROUTE or not isinstance(gaps, list) or len(gaps) < 2
                or not all(type(gap) is int and gap > 0 for gap in gaps)):
            raise ValueError(f"{path}: invalid focus route or gaps at rep={rep}")
        tails.append(p95(gaps) / 1000)
        cpus.append(positive(row, "cpu") * 1000)
    return rows[:2], {"p95_gap_ms": tails[1:], "cpu_ms": cpus[1:]}


def compare(base_path, candidate_path):
    header, base = tunes(base_path)
    other_header, candidate = tunes(candidate_path)
    if header != other_header:
        raise ValueError("IPTV_LAB headers differ")
    if base.keys() != candidate.keys() or any(base[k][:2] != candidate[k][:2] for k in base):
        raise ValueError("unmatched channel, pair, preview or route")
    setup, old = guide(base_path)
    other_setup, new = guide(candidate_path)
    if setup != other_setup:
        raise ValueError("guide configuration or playback route changed")
    profile = fields(header)["profile"]
    healthy = profile in ("steady", "limited", "backlog")
    regressions, uncertain = [], []
    for name in old:
        before, after, allowance, verdict = timing_budget(old[name], new[name], 5)
        print(f"guide {name}: {before:.3f} -> {after:.3f} (+{allowance:.3f} budget) {verdict}")
        if verdict == "regression":
            regressions.append(name)
        elif verdict == "inconclusive":
            uncertain.append(name)
    for channel in sorted({name for name, _ in base}):
        keys = [key for key in base if key[0] == channel]
        preview, route, _ = base[keys[0]]
        if any(base[key][1] != route for key in keys):
            raise ValueError(f"{channel}: mixed routes")
        print(f"{channel} preview={preview} route={route} n={len(keys)} (median/p95 base -> candidate)")
        if len(keys) < 3:
            uncertain.append(f"{channel}: need at least three passes")
        for name in (*TIMINGS, *COUNTERS):
            before, after = ([run[k][2][name] for k in keys] for run in (base, candidate))
            print(f"  {name}: {median(before):.3f}/{p95(before):.3f} -> {median(after):.3f}/{p95(after):.3f}")
            if name in ("stalls", "rebuffers"):
                if sum(after) > (0 if healthy else sum(before)):
                    regressions.append(f"{channel} {name}")
            elif name in TIMINGS:
                _, _, allowance, verdict = timing_budget(before, after, 10)
                if verdict == "regression" or p95(after) - p95(before) > max(100, allowance):
                    regressions.append(f"{channel} {name}")
                elif verdict == "inconclusive":
                    uncertain.append(f"{channel} {name}")
                if healthy and name == "gap_ms" and max(after) >= 1000:
                    regressions.append(f"{channel} frozen picture")
    if regressions:
        print("REGRESSION:", ", ".join(regressions))
        return 1
    if uncertain:
        print("INCONCLUSIVE:", ", ".join(uncertain))
        return 2
    print("Playback and guide within budget")
    return 0


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("base_log", type=Path)
    parser.add_argument("candidate_log", type=Path)
    args = parser.parse_args(argv)
    try:
        return compare(args.base_log, args.candidate_log)
    except KeyError as error:
        print(f"INCOMPLETE: missing field {error}", file=sys.stderr)
        return 2
    except (OSError, ValueError) as error:
        print(f"INCOMPLETE: {error}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())
