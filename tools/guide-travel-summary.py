#!/usr/bin/env python3
"""Summarize GUIDE_TRAVEL probe output (tvOS FocusHost or iOS PresentationHost).

Reads the host's stdout, requires `GUIDE_TRAVEL PASS`, discards the warmup `rep=0` and, per phase
(`travel`, and on iOS `fling` and `pan`), reports the median of per-pass nearest-rank p95 display-link gaps,
the median worst gap, gaps over 50 ms / sampled intervals and the median process CPU, as
docs/performance-lab.md describes. With --max-p95-ms / --max-late, exit 1 when any phase's median p95 is
over it, or it has more gaps over 25 ms (a dropped frame at 60 Hz).
"""
import argparse
import math
import re
import statistics
import sys

LINE = re.compile(r"GUIDE_TRAVEL (?:(scroll|fling|pan) )?rep=(\d+) elapsed=([\d.]+) cpu=([\d.]+).*gapsUs=\[([\d, ]*)\]"
                  r"(?: cpuUs=\[([\d, ]*)\])?")
# A frame whose main-thread work alone is over this misses its display deadline even on an idle device (60 Hz).
FRAME_BUDGET_MS = 16.67


def p95(values):
    ordered = sorted(values)
    return ordered[max(0, math.ceil(0.95 * len(ordered)) - 1)]


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", help="probe stdout file")
    parser.add_argument("--max-p95-ms", type=float, help="fail when a phase's median p95 exceeds this")
    parser.add_argument("--max-late", type=int,
                        help="fail when a phase has more late frames (gaps over 1.5 refresh intervals) than this")
    parser.add_argument("--max-frame-cpu-ms", type=float,
                        help="fail when any frame's main-thread CPU time exceeds this (independent of host load)")
    parser.add_argument("--zero-frame-cpu-phases", default="",
                        help="comma-separated phases which must report zero frames over FRAME_BUDGET_MS")
    args = parser.parse_args(argv)
    text = open(args.output, errors="replace").read()
    if "GUIDE_TRAVEL PASS" not in text:
        failure = re.findall(r"GUIDE_TRAVEL FAIL.*", text)
        print(failure[-1] if failure else "GUIDE_TRAVEL incomplete: no PASS")
        return 1
    phases = {}
    for match in LINE.finditer(text):
        phase, rep = match.group(1) or "travel", int(match.group(2))
        if rep == 0:
            continue
        gaps = [int(value) / 1000 for value in match.group(5).split(",") if value.strip()]
        frame_cpu = [int(value) / 1000 for value in (match.group(6) or "").split(",") if value.strip()]
        phases.setdefault(phase, []).append((float(match.group(3)), float(match.group(4)), gaps, frame_cpu))
    failed = False
    for phase, passes in phases.items():
        if len(passes) != 5:
            print(f"{phase}: expected 5 measured passes, found {len(passes)}")
            failed = True
            continue
        all_gaps = [gap for _, _, gaps, _ in passes for gap in gaps]
        median_p95 = statistics.median(p95(gaps) for _, _, gaps, _ in passes)
        print(f"{phase}: median p95 {median_p95:.2f} ms; "
              f"median worst {statistics.median(max(gaps) for _, _, gaps, _ in passes):.2f} ms; "
              f">50 ms {sum(gap > 50 for gap in all_gaps)}/{len(all_gaps)}; "
              f">25 ms {sum(gap > 25 for gap in all_gaps)}/{len(all_gaps)}; "
              f"median cpu {statistics.median(cpu for _, cpu, _, _ in passes):.3f} s; "
              f"median elapsed {statistics.median(elapsed for elapsed, _, _, _ in passes):.3f} s")
        all_cpu = [ms for *_, frame_cpu in passes for ms in frame_cpu]
        if phase in {name for name in args.zero_frame_cpu_phases.split(",") if name} and not all_cpu:
            print(f"{phase}: missing per-frame CPU samples")
            failed = True
        if all_cpu:
            over = sum(ms > FRAME_BUDGET_MS for ms in all_cpu)
            print(f"{phase}: main-thread cpu per frame p95 {p95(all_cpu):.2f} ms; worst {max(all_cpu):.2f} ms; "
                  f"over {FRAME_BUDGET_MS} ms {over}/{len(all_cpu)}")
            if args.max_frame_cpu_ms is not None and max(all_cpu) > args.max_frame_cpu_ms:
                failed = True
            if phase in {name for name in args.zero_frame_cpu_phases.split(",") if name} and over:
                failed = True
        if args.max_p95_ms is not None and median_p95 > args.max_p95_ms:
            failed = True
        if args.max_late is not None and sum(gap > 25 for gap in all_gaps) > args.max_late:
            failed = True
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
