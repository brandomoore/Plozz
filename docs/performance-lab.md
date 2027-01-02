# Simulator performance lab

Use `run` to measure a bounded workload, `profile` to find where tvOS
navigation spends time, and `compare` to check two completed `run` results.
For device frame pacing, decoder behavior or memory pressure, use the
[physical profiling guide](performance-debugging.md).

## Capture a baseline and candidate

Work from the checkout root. Set `PLOZZ_SIM_ID` to a simulator UUID you own.
Use `tvOS` for Apple TV and `iOS` for either iPhone or iPad. Measure each
device type separately. The runner uses optimized Debug (`-O`), not Release.

```sh
export GIT_CONFIG_PARAMETERS="'safe.bareRepository=all'"
python3 tools/performance.py list
```

Pick the smallest workload that reproduces the symptom. `list` prints JSON
with the fixture, description, counters and selection restrictions. Without a
`platforms` restriction a scenario runs on both platforms.

Run **before editing**. For example, to measure unchanged sync and Share work:

```sh
python3 tools/performance.py run --platform tvOS --sim-id "$PLOZZ_SIM_ID" \
  --scenario sync-unchanged library-unchanged
```

Or pass `--suite` with `core` (default), `ui`, `matrix`, `diagnostics`, `network` or `all`.

- Suites filter by platform and omit `explicitOnly` scenarios, even for `all`.
  Pass explicit names once, after a single `--scenario`. An `isolatedProcess`
  scenario must run alone.
- `run` accepts a booted or shut-down simulator. `profile` requires shutdown.
  The runner shuts down only a simulator it booted. Both commands accept
  `--timeout` in seconds (60–7200, default 2400).
- The runner takes a shared build lease and a checkout-local lock. Don't run
  another project writer alongside it. Package tests temporarily move
  `Plozz.xcodeproj`. If restoration conflicts, the original stays in the
  printed run directory. Recover it before removing any evidence.

Save the `Performance evidence:` path as `BASELINE` and inspect it:

```sh
python3 tools/performance.py report "$BASELINE"
```

Check that the intended work finished. Attribute the cost before changing
production code. Rerun the **same command** on a similarly quiet host, with
the same simulator, `DEVELOPER_DIR`, cache preparation and input data.
Save the new path as `CANDIDATE`. Both paths can be run directories or their
`result.json` files.

```sh
python3 tools/performance.py report "$CANDIDATE"
python3 tools/performance.py compare "$BASELINE" "$CANDIDATE"
```

Runs stay in `.build/performance/runs/<id>/` with command logs, XCTest bundles
and attachments. `compare` writes a new JSON file under
`.build/performance/comparisons/`; it never updates a baseline.

`--scenario subtitle-ass-static subtitle-ass-moving` measures timed 4K samples.
For `--scenario subtitle-ass-long-text`, save JASSUB's pinned
[scroll fixture](https://raw.githubusercontent.com/ThaUnknown/jassub/eaa67956c0b7dd466e0cc9c0ab4d7a35ca208778/test/fixtures/subtitles/perf/long-text.ass)
at `.build/ass-online/long-text.ass`. Each pass starts a fresh renderer and
includes first layout, 300 pictures at 1080p60 and the clear. An untimed replay
compares every output pixel against full layout on a freshly cleared canvas.
Check [picture sync on hardware](physical-device-checks.md#apple-tv-4k-subtitle-gate).

## What counts

1. Require a successful driver exit and exactly the selected tests passing.
   No skipped tests, expected failures, missing or duplicate reports, or
   partial matrices. `runtime-matrix` is one test with 16 required reports.
   A timeout is a failure, not a latency sample.
2. Each report needs one discarded warmup and five ordered samples with finite
   metrics and the exact registered counters. Inspect `report` for medians,
   median absolute deviations (MAD) and counter ranges. Use `result.json`
   for individual samples and memory snapshots.
3. `compare` requires identical scenario lists, environment and fixture hashes.
   This includes simulator type and runtime build, Xcode, SDK, host hardware
   and OS, compiler flags, `tools/performance.py` and **all of `Tests/`**.
   Prepare fixture changes before measuring either revision. Production source
   may differ between runs, never during one. Check the source manifest as
   well as HEAD: local edits and non-ignored untracked inputs can matter.
4. Verify equivalent outputs in every sample. Fewer requests, less CPU or
   faster return don't count if the candidate omitted results, deferred work
   past the clock or abandoned playback. Check cancellation and real changes
   separately. For example, unchanged ledger checks must still allow a later
   edit to persist. `persistenceCalls` counts closure entries and
   `inventoryUpdates` counts SQLite row updates, not physical writes.

### Read the verdict

Wall and process CPU milliseconds are gated unless the scenario's `timing`
selects a narrower set. For a fixed idle window, check CPU, not elapsed sleep.
For each gated metric use the larger MAD of the two runs:

- If MAD exceeds `max(20% of baseline median, 1 ms)`, the metric is inconclusive.
- Otherwise a median increase greater than
  `max(15% of baseline median, 3 × MAD, 1 ms)` is a regression.
  `--tolerance-percent` accepts 0–100 and changes only the 15% term. Choose
  it before measuring; don't relax it to hide a regression.

Exit `0` means within budget, **not proof of improvement**. Exit `1` can mean
a regression or an error; inspect the verdict or stderr. A regression takes
precedence over noise. Exit `2` with an inconclusive verdict calls for
investigating contention, not rerunning until a sample passes.

`work-count` rows, including stage timings in counters, do not gate the verdict.
Report their deltas alongside wall time, CPU, memory and I/O tradeoffs. Resident
bytes and footprint are process snapshots, not peaks, object counts or leak
proof. A display-link or main-actor gap isn't a presented-frame hitch.

## Native Home navigation attribution

Start with a shut-down tvOS simulator. Pick one workload and template and
keep both fixed. Save the printed path as `PROFILE`.

```sh
python3 tools/performance.py profile --platform tvOS --sim-id "$PLOZZ_SIM_ID" \
  --workload home-navigation --template 'Process Sample'
python3 tools/performance.py report "$PROFILE"
```

`home-navigation` is the default. Use `detail-return` for focus restoration,
`horizontal-navigation` for top-bar travel or `jellyfin-home` for authorized
live data. The recorder must start before input, cover the passing UI test
and finalize with samples for the same `FocusHost` process. Inspect
`navigation/` for the raw evidence. Profiles cannot go through `compare`.

- `Process Sample` (default) saves `thread-stacks.txt`. Inclusive stack counts
  include waits. Don't sum parent and child frames or convert them to CPU time.
- `--template 'Time Profiler'` or `--template SwiftUI` requires Instruments
  to attach and export CPU samples. Inspect `Navigation.trace`. There is no
  fallback if attachment fails.

## Workload-specific checks

### Related loading while scrolling

```sh
python3 tools/performance.py run --platform iOS --sim-id "$PLOZZ_SIM_ID" \
  --scenario related-cached-scroll related-cold-scroll \
  related-mixed-servers-scroll related-detail-open-scroll
```

Require all 100 scroll positions and the 12 expected items, accounts, titles
and posters. `firstRowMicroseconds` and `fullRowMicroseconds` time observation
of published entries, not image completion or first pixels.

### Many-share scan pressure

Use `--scenario multi-share-scanning`. Compare `peakListings` and worst cached
read and main-actor delays against whole-scan time. Lower concurrency can cost
throughput. Require 20 completed scans, 500 listings and 3,840 assets. The
listing delay is synthetic, not a measurement of a particular file server.

### Jellyfin Home recommendation reuse

Use `--scenario home-recommendation-navigation` to compare request counts
and response bytes with synthetic HTTP. `items=240` counts six overlapping
40-item window checks, not distinct titles. Preserve ordered IDs and next
offsets. For real Home data use `home-jellyfin-live` below.

### Song recognition

```sh
python3 tools/performance.py run --platform iOS --sim-id "$PLOZZ_SIM_ID" \
  --scenario song-recognition-disabled song-recognition-tap-paced \
  song-recognition-enabled song-recognition-lifecycle
```

Use `tap-paced` to separate matcher cost from feeding audio at playback speed.
`song-recognition-tap-only` drains ahead. Require advancing video, continuous
audio when enabled and a confirmed song, not just a raw match. Check
`hasDropTelemetry` before interpreting zero drops.

Run each longer control in a fresh host. Compare like modes between revisions:

```sh
(
  for state in disabled tap-only enabled; do
    python3 tools/performance.py run --platform iOS --sim-id "$PLOZZ_SIM_ID" \
      --scenario "song-recognition-soak-$state" || exit 1
  done
)
```

Inspect `plozz-song-memory-<mode>.json` for live sessions, workers and engines
after stopping. Keep the 30-second observation separate from the later
diagnostic heap release.

### Mobile guide visibility

Run `--platform iOS --scenario guide-first-visible-mobile` separately on
iPhone and iPad. Compare the cold, switch and warm `VisibleUs` counters.
A matching programme label must be visible for the selected source while
native HTTP is still pending. Index and model completion alone don't count.

## Authorized live workloads

Use [private brokers](live-checks.md#private-broker) for dedicated authorized
accounts. Export only the needed broker URL, `http://127.0.0.1:<port>/<random-path>`,
without credentials, query or fragment. For `performance.py` use the keys
below **without** `TEST_RUNNER_`. Keep schemes, traces and XCTest evidence
private. Match server, viewer, dataset and cache state manually; `compare`
doesn't check them.

- `PLOZZ_JELLYFIN_HOME_BROKER`: return `baseURL`, `serverID`, `userID`,
  `username`, `deviceID` and `token` as a JSON object. `--scenario home-jellyfin-live`
  measures fresh provider/layout state with concurrent library discovery,
  then a refresh. Calls and bytes count logical readers, not wire transfers.
  For rendering, use `profile --workload jellyfin-home` instead. Check
  `navigation/live-home-ui.json` for starting artwork cache size, decoded
  artwork, at least 12 focus changes and no discovery, layout or row failures.
- `PLOZZ_LIVE_HOME_BROKER`: for `home-live-*`, `channels-live-*` and
  `showcase-series-live-jellyfin`, serve the same fields at the requested
  `/jellyfin`, `/emby`, `/plex` or `/silo` suffix. Silo also needs `siloTokens`
  and a PIN-free `siloProfile`. `channels-live-silo` logs one generation
  separately; its measured samples reload the saved lineup and check the guide.
- `PLOZZ_SEERR_BROKER`: for `--scenario seerr-title-details-live`, return
  `baseURL`, a positive integer `userID` and `cookie` for a non-admin viewer.
  Keep first-touch and repeat timings separate.

### Authorized real music transitions

Set `PLOZZ_MUSIC_BROKER` to serve a JSON array of `provider`, `baseURL`,
`serverID`, `userID`, `username` and `token` configurations. Subsonic uses
`password` instead of `token`. Use an account authorized for playback and
history writes. The Subsonic check also toggles and restores a favorite.
Verify restoration if interrupted.

```sh
python3 tools/performance.py run --platform iOS --sim-id "$PLOZZ_SIM_ID" \
  --scenario music-subsonic-live
```

Substitute `music-plex-live` or `music-jellyfin-live` as needed. Match the
`MUSIC_DATASET` fingerprint. Each of six transitions must play the intended
track and sustain progress, not merely reach ready state. Output is muted.

## Standalone tvOS observations

These are not `compare` inputs. Use an owned, booted simulator with the
matching optimized `PlozzFocusHost` installed, as built by `profile`. Keep
the [build lease](apple-maintenance-windows.md) active. Use a fresh process
for each launch. Terminate it after collecting evidence, including on timeout.

```sh
host=com.thatcube.Plozz.FocusHost
data=$(xcrun simctl get_app_container "$PLOZZ_SIM_ID" "$host" data)
```

For rapid guide travel, set `RUN` to a fresh absolute output directory:

```sh
xcrun simctl launch --stdout="$RUN/travel.out" --stderr="$RUN/travel.err" \
  "$PLOZZ_SIM_ID" "$host" --large-native-navigation-fixture --guide-travel \
  --category-live-preview --category-search-guide-first
```

Allow 90 seconds. Require `GUIDE_TRAVEL PASS` and six records with all 24
focus moves and advancing local video. Discard `rep=0`. Compare the median
of the five per-pass nearest-rank p95 `gapsUs` values and process CPU seconds.

For first sign-in pixels, start external video recording before the measured
launch. Choose account sign-in or the seed/profile pair. For account sign-in,
the onboarding broker returns `baseURL`, `username` and `password` for a
dedicated Jellyfin account.

```sh
SIMCTL_CHILD_PLOZZ_JELLYFIN_ONBOARDING_BROKER="$PLOZZ_JELLYFIN_ONBOARDING_BROKER" \
  xcrun simctl launch "$PLOZZ_SIM_ID" "$host" --first-frame-account
```

For a returning viewer, seed the profile first:

```sh
SIMCTL_CHILD_PLOZZ_JELLYFIN_HOME_BROKER="$PLOZZ_JELLYFIN_HOME_BROKER" \
  xcrun simctl launch "$PLOZZ_SIM_ID" "$host" --first-frame-seed
```

Wait for `seededUs` and `endUs` in the seed report. Keep the broker and
session alive. Start recording before launching the new process:

```sh
xcrun simctl terminate "$PLOZZ_SIM_ID" "$host"
SIMCTL_CHILD_PLOZZ_JELLYFIN_HOME_BROKER="$PLOZZ_JELLYFIN_HOME_BROKER" \
  xcrun simctl launch "$PLOZZ_SIM_ID" "$host" --first-frame-profile
```

Read `$data/Library/Caches/first-frame-<PID>.json` for each launch. Reject
`failure`, missing `endUs` or missing timing anchors. Align the first yellow
marker approximately with `referenceTargetUs` using video presentation
timestamps. Inspect pixels outside the strip: from `authSuccessUs` to library
selection for account sign-in, or from `gateUs` to shell and populated Home
separately for profile selection. Report `contentFocusUs` separately if present.
