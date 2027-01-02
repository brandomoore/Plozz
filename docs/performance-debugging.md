# Diagnosing hangs, stutter and memory growth

Find the first thing that stopped making progress. Did the app receive the
input? Did focus move? Did the screen update? Did playback advance? Keep the
app running if the problem took time to develop.

| Symptom | Start with |
| --- | --- |
| The whole UI stops responding | [Main-thread stacks](#a-hung-or-busy-ui) during the gap |
| Input works but movement stutters | [Frame evidence](#presented-frame-hitch-measurements) alongside the input timeline |
| A second remote press restores focus | [The actual focus owner](#missing-or-late-focus-on-tvos) |
| Memory climbs after each visit | [Object lifetimes](#memory-growth) after leaving the screen |
| Video freezes but controls respond | [Playback and server events](#playback-stops-after-starting) for the same session |

Use the [performance lab](performance-lab.md) for workloads and comparisons.
For hardware access and launch variables, follow
[physical device checks](physical-device-checks.md). Set `RUN` to a fresh
private directory. Keep raw traces, memory graphs and logs out of Git and
public reports.

## A hung or busy UI

If the app is still hung, pause in the debugger and inspect all threads.
For an intermittent hang, [capture stacks](#capture-the-running-app) across
the action and the recovery. Compare the affected interval with idle time.

- **Main thread waiting:** Follow the lock or synchronous call to its owner.
  Check file access, database close and writes as well as explicit saves.
  A suspended `await` alone doesn't block the main thread. If the run loop
  is idle, trace the missing result or UI publication instead.
- **Main thread running:** Find the app caller above the expensive operation.
  `Task {}` created in a main-actor context can still run synchronous work
  there. Debouncing changes when the work starts, not where it runs.
- **Repeated SwiftUI updates:** In stacks with `AG::Graph`, `Attribute.init`
  or glass effects, group samples by the enclosing app view. Work at rest
  suggests a clock or repeated state write. Spikes only on movement suggest
  focus or layout invalidation. Check which view reads the changing value.
  On iOS 18, reproduce navigation loops in the real tab shell. Capturing the
  whole parent view in a Home row or downloaded episode destination can
  repeat updates that a standalone stack misses.
- **Workers busy after leaving:** Trace which action started the work and
  when it actually returned. Cancelling a waiter need not stop the producer.
  For example, the shared artwork deadline releases waiters and requests
  cancellation. It doesn't prove a network file read has ended.

For a termination on suspension with `RUNNINGBOARD / 0xdead10cc`, check file
locks rather than the last idle stack. An idle SQLite WAL connection can hold
a shared lock even with no transaction and a successful checkpoint. Probe
exclusive access before and after closing the connection.

### Capture the running app

With the affected app visible on Apple TV, iPhone or iPad, set `DEVICE` to
the device name or ID and `BUNDLE` to the installed bundle ID.

```sh
tools/trace-device.sh --device "$DEVICE" --bundle-id "$BUNDLE" --time-limit 90s
```

The helper locks the device and identifies the running process without
relaunching it. For a Release build without the Debug badge, add
`--no-indicator`. Don't use that flag to bypass a failed Debug acknowledgement.

1. At `READY`, confirm the person reproducing the issue is ready. Run the
   exact `notifyutil -p …` command printed for this attempt in another shell.
2. Wait for `RECORDING ACTIVE` before the gesture. Note when the symptom
   starts and ends. Allow up to ten minutes for saving and verification.
3. In the printed evidence directory, check `report.json` for `verified`,
   the PID and `captureWindowTraceSeconds`. The default Time Profiler
   recording includes other processes and preparation time. The report's
   thread counts and five-second bins filter both out; `cpu-samples.xml`
   still needs those filters. A verified recording doesn't prove the
   problem occurred.

### Read the stacks

In Instruments, separate running threads from waiting threads. Waiting
stacks can identify a dependency, but their sample weights aren't CPU time
or measured wait durations. In exported `time-profile` XML, resolve `id` and
`ref` before counting. The first frame is the leaf. Group by thread and leaf
for cost, then follow callers for ownership. Keep unresolved samples separate.

If symbols are missing, match the dSYM UUID to the recorded binary, not
the Git revision. Set `TRACE` to the saved trace and `DSYM` to the matching
dSYM. Write a new copy:

```sh
xcrun xctrace symbolicate --input "$TRACE" --dsym "$DSYM" --output "$RUN/resolved.trace"
xcrun xctrace export --input "$RUN/resolved.trace" --toc
```

If Instruments lost the image mappings, Debug captures can supply
`Library/Caches/Plozz/diagnostic-images-finished.json` (or the `preparing`
or `failed` snapshot). Match the PID, build and image UUID. Load addresses
from another launch are invalid.

### Relate a delay to app work

For a fresh reproduction, choose the launch variables that answer the question:

- `PLZSTALL=1` with `PLZBOOT_STDOUT=1` prints `PLZBOOT STALL` when a 100 ms
  main-actor sleep resumes at least 150 ms late. The line appears **after**
  the delay. Scheduling contention can also cause it.
- On tvOS, `PLZXMEM=1` writes footprint, player counts and share activity
  to `Library/Caches/plzxmem.log`. Copy it before the next enabled run.
  Zero active share scans doesn't rule out other background work.
- Add `PLZIO=1` to `PLZXMEM=1` for synchronous cache, persistence and poster
  work. Align `startUptimeMs` and `ms` with the gap, not the order of log
  lines. Output is asynchronous and `dropped` counts omitted records.
  Inspect `main=1` spans and their nested phases without adding them
  together. `home.hero.save` can return successfully after catching an
  error. Check `home.hero.write` before concluding the file was written.

For a Sentry report, inspect `performance_operations` alongside the hang
stack. `startedOnMain` describes only the start. Elapsed time includes
waiting. `dropped` counts lost diagnostic records, not failed operations.
The timeline belongs to the current reporting-consent session. Fatal events
omit it rather than attaching the next launch's activity. On iPhone and iPad,
`homeUI` samples scheduling delays on active, visible Home in Debug and
TestFlight. It can miss short interactions between samples.

## Missing or late focus on tvOS

Use `PLZHFOCUS_STDOUT=1` to compare the requested target with the actual
`UIFocusSystem.focusedItem` and the visible highlight. Check that the item
is attached, enabled and visible. Search and the outgoing page can occupy
the same rectangle; check controller ownership, not coordinates alone.

UIKit can ignore a request from a destination that doesn't contain current
focus. Inspect the shared host's request and the new page's first render.
If each move is slow even after data loads, look for focus-map and occlusion
work. A lazy SwiftUI layout doesn't guarantee a small native focus search.

## Interaction response

Target **p95 ≤ 50 ms** from input to the first displayed frame that responds
to it. For example, time Select to visible feedback on Play, then separately
time Select to the first video frame. Confirm the right title actually plays.

Use a recording showing both input and display, or a trace with both events
on one clock. Compare the same action, device, refresh rate and load before
and after. Keep cold and warm runs separate. Report the sample count, p95
and p99 (one-based rank `ceil(n × percentile / 100)` in ascending order).
With fewer than 100 samples, p99 is just the maximum. Investigate outliers
and count dropped inputs as failures, not missing samples.

If the endpoints or timing resolution can't establish the target, say so.
Neither probe command duration nor [lab](performance-lab.md) workload medians
measure input latency.
Check motion separately at the display's refresh rate.

## Home scan calibration

`tools/with-sim.py tvos -- python3 tools/scan-navigation.py` compares five
Showcase Hero round trips per launch, idle/scan/scan/idle. It uses the real
scanner and SQLite with synthetic 60 ms listings. Both listings and committed
assets must advance throughout navigation and stay at zero when idle.
Older listing-only traces cannot verify writes. The default `--work-ms 4`
adds serial parser work per directory on the simulator only. On an M1 Max
this approximated the first-gen 4K's scan rate during remote navigation,
not its GPU, memory limits or remote latency. Use `--work-ms 0` for the
unthrottled comparison. Recheck listings/s before comparing changes.
`firstFrameMS` samples layer motion, not HDMI presentation. On the same
Showcase route, scanning p95 was 47 ms on the calibrated simulator versus
82 ms on the first-gen TV (20 transitions each). Use the simulator to spot
regressions, not to certify a hardware latency budget.

On an idle, leased TV, install the [optimized host and runner](physical-device-checks.md#frame-by-frame-subtitles).
Use the same hardware UDID for `PLOZZ_HOME_DEVICE_ID` and `PLOZZ_HOME_ROWS_FIRST`,
set `PLOZZ_HOME_RELEASE_APP_INSTALLED=1` and
`PLOZZ_HOME_APP_BUNDLE_ID=com.thatcube.Plozz.FocusHost`, and run
`tools/run-physical-home-rows-first.sh` with `PLOZZ_GRID_ARM`:

- `--check-grid`: `boundary-idle` and `boundary-scan` for the simulator route.
- `--measure-grid`: `scan-control` (known stalls), `idle` and `scan` for
  60 directional inputs, including XCTest's warmup. Compare native hitch
  metrics separately from event-to-focus and display-link callback timings.

## Presented-frame hitch measurements

Separate remote command time, app receipt, focus change and visible movement.
XCTest calls include driver overhead. Accessibility queries can delay the
first input past startup. Check the actual input time against the app's launch
and refresh activity before attributing a hitch to startup.

On tvOS, `PLZPERF_STDOUT=1` samples display-link callbacks from Home, including
while a library is pushed over it. Match `gapStartUptimeMs` and `gapEndUptimeMs`
to the work above. `hitch/s` counts callback gaps, not presented-frame hitches.

For native `XCTHitchMetric` results, check the measured executable and retain
duration, count and ratio in their reported units. Missing data isn't zero.
If every result is zero, verify the collector with known stalls. The FocusHost
Home fixture accepts `--home-hitch-positive-control`. For a directional
metric in `tools/run-physical-home-rows-first.sh`, set
`PLOZZ_HOME_APP_BUNDLE_ID=com.thatcube.Plozz.FocusHost` and
`PLOZZ_HOME_EXPECT_HITCHES=1` to reject a silent control. Check that the
executable name matches the bundle ID suffix.

### Actual library poster comparisons

For `NativeLibraryPosterRemoteTests`, check the running optimized app's PID
before and after runner activation. Use the same populated TV Shows grid
with All watch states and Name sorting. Counts and progress affect rendering.
Calibration warms the 19-poster path; this isn't a first-open result.

`PLOZZ_LIBRARY_TRAVERSAL_RECORDING=1` on the app records native focus.
Check the timing attachments for actual movement along the calibrated path
and return to the starting item. A held press can cover different distances
in different runs. Compare the input window, measurement boundary calls and
`XCTClockMetric` separately. Don't divide hitch counts by the planned input
duration or subtract a busy idle scan from a quiet scroll.

## Memory growth

Repeat the same open, play and dismiss sequence in one process. Compare
the settled footprint after each return, not just peaks. In Playback
Diagnostics, **Instances** counts live `PlayerViewModel` objects (Players)
and `NativeVideoEngine` wrappers (Native engines), not `AVPlayer` objects.

- **Counts stay high:** Open Xcode's Memory Graph after dismissal. Select
  an old instance and follow incoming strong references to the retaining
  owner. Look for an unfinished task, observer or closure before calling it
  a cycle. Compare the same instance's `vm LIFECYCLE` init and deinit in
  the [playback log](#playback-stops-after-starting).
- **Counts spike then fall:** Use Allocations to find repeated construction.
  Inspect sheet and cover builders. SwiftUI can evaluate a fresh model
  initializer even when the view keeps its original state.
- **Counts settle but footprint grows:** Mark generations in Allocations
  across visits and inspect surviving allocations. Compare VM regions if
  heap growth doesn't explain the footprint. On tvOS, the `browse` samples
  in `plzxmem.log` separate decoded artwork from response-cache bytes.

## Playback stops after starting

Debug builds rotate a local playback journal. Copy it after the reproduction:

```sh
xcrun devicectl device copy from --device "$DEVICE" --domain-type appDataContainer \
  --domain-identifier "$BUNDLE" --source Library/Caches/Plozz/playback-trace.log \
  --destination "$RUN/playback-trace.log" --timeout 30
```

For console output without the Debug journal, launch with `PLZXHAND_STDOUT=1`.
Inspect `native LIFECYCLE` for time control, buffer state and errors after
the item became ready.

An FFmpeg `[q] command received` doesn't identify the caller. Match server
requests to `PLZXHAND session` timestamps and session fingerprints (the first
eight bytes of the session ID's SHA-256 digest, in hexadecimal). Separate
playback reports (`REPORT_BEGIN`) from encoder deletion (`ENCODING_STOP_BEGIN`).
Check the acknowledgement or failure and the earlier `STOP_INTENT` or
`RELEASE_INTENT`. On Jellyfin, `resume-convergence-fallback` can send a stop
when the resume endpoint returns not found. That isn't a viewer pressing Stop.
