# Physical device checks

Use [device authorization and privacy rules](../AGENTS.md#protect-users-and-other-work).
Serialize access with `tools/lib/physical-device-lock.py` or a runner that
already holds the lock. Use the actual installed bundle ID. Mute playback.
Set `DEVICE` to the CoreDevice identifier and `BUNDLE` to the verified bundle ID.
Use a fresh private `RUN` directory. For hardware XCTest use the hardware UDID.
If a locked device or permission prompt prevents observation, don't infer a result.

## Apple TV wake

**Wake a headless Apple TV before a cold foreground test.** On an explicitly
authorized, developer-paired TV, build the playback artifacts first, then run:

```bash
PLOZZ_HOME_DEVICE_ID="$TV_HARDWARE_UDID" PLOZZ_APPROVED_WAKE_DEVICE="$TV_HARDWARE_UDID" \
  bash tools/run-physical-home-rows-first.sh --wake
```

The unbound XCTest runner presses Home once via `XCUIRemote`; it neither
launches Plozz nor needs a separate remote pairing or an HDMI picture. Home
can interrupt foreground playback, so never use it during a measurement or a
warm-state test. Start the intended workload immediately and verify its actual
output. A connected developer tunnel or successful button call is not proof
that a foreground app can display frames. Do not loop on a failed launch.

## Capture and launch

Check for the expected foreground content, not file size.
If capture is unavailable or blank, confirm readiness independently.

```bash
xcrun devicectl device capture screenshot --device "$DEVICE" --destination "$RUN/foreground.png" --timeout 30
```

**Launch with stdout bridged:**

```bash
python3 tools/run-bounded.py 180 console -- xcrun devicectl device process launch \
  --device "$DEVICE" --console --terminate-existing -e '{"PLZXFAN_STDOUT":"1"}' "$BUNDLE"
```

`-e` takes a **JSON dictionary**; a bare `KEY=1` corrupts argument parsing
(`DecodingError … not valid JSON`). `--terminate-existing` is a cold launch; omit
it to *activate* an already-running app, which is the foreground-return path.
Note `--terminate-existing` also resets what a "return" measures — for the real
background/foreground lane, launch the app, background it (`process launch
com.apple.Preferences`), then activate it without `--terminate-existing`.

**Install a signed build:**

```bash
tools/install-verified.sh "$DEVICE" "$SIGNED_APP"
```

Installs need the device awake, and installing mid-measurement invalidates the
run you are in — finish the capture first.

**Installed-app Home timing diff:** the TestFlight app and the self-build are
separate bundle identifiers, so both can stay installed. They emit the same
`PLZBOOT HomeVM`/`HomeAgg` telemetry when launched with `PLZBOOT_STDOUT=1`; the
runner launches each one, timestamps the console stream and writes a Markdown
report plus raw JSON:

```sh
python3 tools/device-timing-diff.py --device "$DEVICE" --runs 3 --output "$RUN/home.md"
```

Pass `--self-build-configuration Release` when the self-build is optimized, and
compare like configurations. Wall offsets include CoreDevice launch overhead;
the app-side `HomeAgg`/row milliseconds are the better comparison. Benchmark
reports are intentionally not committed; capture them locally when comparing.

## In-app telemetry is the measurement of record

Presentation timing questions are answered inside the app, not from frames.
Diagnostics are silent unless the process is launched with `PLZXFAN_STDOUT=1`
(`FanoutDiagnostics`), and the lines carry counts, kinds and hashes — never
titles, ids or URLs.

| line | answers |
|---|---|
| `HOMESEED` | what the launch snapshot offered: hero count, CW count, store present |
| `HOMEFRAME` | Home presentation state transitions with `t=` monotonic ms |
| `HEROFRAME` | the carried hero set changed (hash + count) |
| `HOMECAROUSEL` | the *filtered* carousel set changed, and which slide is selected |
| `HEROARTREF` | the displayed slide's artwork references changed |
| `HOMECW` / `HOMECWLOADING` | Continue Watching row count and placeholder state |
| `DETAILVIEW` / `DETAILRAIL` / `DETAILRETURN` | detail open, rail skeleton state, return refresh |

Use the timestamps to prove duration ("the skeleton was painted for 1.8 s"), not
to infer it from frame counts. If a question cannot be answered by an existing
line, add one at the state transition that decides it — that is cheaper than
another build/capture cycle.

## Muted tvOS stream timing probe

On an authorized TV, install the Debug `PlozzFocusHost` from `PlozzTVProbeTests`,
not the shipping app. Supply a credential-free HTTP range URL for a movie
longer than 21 minutes with an embedded, non-forced subtitle track and dialogue
around 10:00 and 20:00. Keep authentication on a temporary, TV-restricted
relay and close it after the run. Never put server credentials in launch arguments.

```sh
DEVICECTL_CHILD_PLOZZ_SYNC_STREAM="$RELAY_URL" xcrun devicectl device process launch \
  --device "$DEVICE" --console --terminate-existing --timeout 145 \
  com.thatcube.Plozz.FocusHost --stream-sync-probe
```

Capture `SYNC` lines only. Stop the console after `SYNC finished` or `SYNC failed`.
The probe plays muted from 10:00, seeks to 20:00 after 35 seconds and stops at
65 seconds including seek time. Compare the same source unshaped and with
120 ms per request, a shared 34 Mbps cap and delivery suspended from seconds
5–24 after `SYNC selected`. Check for a stationary playhead and subsequent
progress rather than assuming a network pause exhausted the buffer.

Compare cue starts and ends with the subtitle layer's downsampled alpha pixel
count. A change at a fixed playhead can reveal an old bitmap replaced after a
seek. Sampling roughly every 40 ms can miss short flashes; it does not capture
the final HDMI image. `frameMS` measures decoded video relative to the native
item clock when available, and `muxMS` is the producer's audio restart gap.
Neither measures audible lip sync. This direct-stream test bypasses provider
negotiation, watch reporting and server transcoding.

### Frame-by-frame subtitles

For a short muted run, pass `PLOZZ_SYNC_FRAMES=1` and, for HDR styling,
`PLOZZ_SYNC_HDR=1` to the child using the same devicectl prefix as above.
This starts at zero, without the seek. Each `SYNC refresh` samples the
displayed subtitle buffer (or the overlay layer for untimed captions) and a **new** AVPlayer video frame's
item PTS (`-1` means no new buffer). A software route with no native samples
cannot pass this comparison.

For unmarked dialogue, compare the same interval with embedded captions
and `PLOZZ_SYNC_SIDECAR=1` (serve a sibling `.srt` with the same stem).
Set `PLOZZ_SYNC_SYSTEM_STYLE=1` for the device caption style. Run
`python3 tools/subtitle-frame-probe.py capture.log --continuity` on each
normal-speed log. It flags interior blanks with zero or one new video
picture, not leading or trailing silence. `min_peak_alpha` distinguishes a
faint sample (1–32) from a clear (0) or older log (-1). Compare flagged
fades against the authored track. Check the reported range, frame
coverage and original cue times. A flag can be an authored gap or missing
video samples; longer dropouts need separate inspection. `start` and `end`
are model cue times, not the sample layer's display deadlines.

Use a private zero-based 16:9 clip up to 75 seconds long. For a 1920×1080
ASS script, add a green marker that moves once per source picture. Retain
the original font attachments and interleave packets in timestamp order.
Run from an ignored directory, with `ROOT` pointing at the checkout:

```sh
python3 "$ROOT/tools/subtitle-frame-probe.py" clip.mkv --mark original.ass > marked.ass
ffmpeg -i clip.mkv -i marked.ass -map 0:v:0 -map 0:a:0 -map 1:s:0 -map '0:t?' \
  -c copy -max_interleave_delta 0 marked.mkv
```

Serve `marked.mkv` from the TV-only relay. Save the `SYNC` lines as `capture.log`.
Use `python3 "$ROOT/tools/subtitle-frame-probe.py" marked.mkv --compare capture.log`.
If the muxer shifts timestamps, supply the independently measured item-minus-source
seconds with `--item-shift`. Check the reported frame range: a short run
doesn't prove coverage of a later effect. A gap isn't a successful sample.

Don't apply a delay based on offscreen pixels alone. The synchronized layer
can sample ahead of the compositor. Check actual screen pixels independently:
set `PLOZZ_HOME_DEVICE_ID` to the approved hardware UDID, build and install
the optimized FocusHost, then capture the marked clip.

```sh
tools/run-physical-home-rows-first.sh --build-grid-fixture
python3 tools/install-verified.py --no-launch --force "$PLOZZ_HOME_DEVICE_ID" \
  build/physical-home-paging-release-derived/Build/Products/Debug-appletvos/PlozzFocusHost.app
tools/run-physical-home-rows-first.sh --build-runner
PLOZZ_SYNC_STREAM="$RELAY_URL" tools/run-physical-home-rows-first.sh --capture-subtitles
python3 tools/subtitle-frame-probe.py "$CLIP" --screens "$RUN/frames"
```

Use the marked file as `CLIP` and the printed artifacts directory as `RUN`.
Pillow and NumPy match horizontal and vertical edges independently of the
marker. Disagreement or repeated pictures are inconclusive. Compare unmarked
playback too. Screenshots sample the screen, not every refresh or HDMI.

Screenshot runs leave the per-refresh readback off. For a short occlusion,
set `PLOZZ_SYNC_RATE=0.25`, `PLOZZ_SYNC_FIRST_MS=29000`,
`PLOZZ_SYNC_INTERVAL_MS=1000` and `PLOZZ_SYNC_COUNT=12` to sample around
eight seconds into the clip. Requests start after the host confirms advancing
video, not at app launch. Find the picture itself in the reference. Capturing
a 4K screen can take nearly a second; a shorter interval cannot force it
to finish faster. Repeat at normal speed.

For near-identical anime pictures, make a **separate 1080p SDR diagnostic
copy** with two white boxes in different bands of the video. One can be
obscured by an authored mask. All readable boxes must line up horizontally
with the green subtitle marker in every screenshot. This re-encodes the video,
so never use it as the remux, HDR or performance check.

```sh
filter=$(python3 "$ROOT/tools/subtitle-frame-probe.py" marked.mkv --witness-filter)
ffmpeg -i marked.mkv -map 0 -map_chapters -1 -vf "$filter" -c copy -c:v libx265 \
  -preset ultrafast -crf 15 -fps_mode:v passthrough -max_interleave_delta 0 witness.mkv
```

Serve `witness.mkv` and repeat the screenshot run. Check the requested count
and run `python3 tools/subtitle-frame-probe.py "$RUN/frames" --witness-screens`.
The marker repeats every 28 pictures; inspect the actual scene too.

For 16:9 simulator captures, start `xcrun simctl io "$PLOZZ_SIM_ID" recordVideo capture.mov`
before launch. `python3 tools/subtitle-frame-probe.py capture.mov --witness-recording`
uses FFmpeg and NumPy to flag missing or mismatched markers and video jumps
on every captured refresh, including preroll. A recording gap cannot prove a decoder stall.

Replace the track with one PGS set per picture. Use the two-box check on
`witness.mkv`, or `--screens` on original UHD video with up to 200 ms preroll.

```sh
python3 "$ROOT/tools/subtitle-frame-probe.py" witness.mkv --mark-pgs > marker.sup
ffmpeg -copyts -i witness.mkv -i marker.sup -map 0:v:0 -map 0:a:0 -map 1:s -c copy \
  -avoid_negative_ts disabled -max_interleave_delta 0 bitmap.mkv
```

Repeat `--mark-pgs` and `--mark-text` with `--on-picture` on millisecond MKVs
to test exact cue boundaries. Verify the muxed cue and video PTS agree.
Use default TV styling on SDR. Alternating widths detect odd-frame shifts
only. Repeat with `-c:s webvtt` instead of `-c:s copy` for embedded WebVTT.

```sh
python3 "$ROOT/tools/subtitle-frame-probe.py" clip.mkv --mark-text > marker.srt
filter=$(python3 "$ROOT/tools/subtitle-frame-probe.py" clip.mkv --witness-filter --text)
ffmpeg -i clip.mkv -i marker.srt -map 0:v:0 -map 0:a:0 -map 1:s -vf "$filter" \
  -c:v libx264 -c:a copy -c:s copy -fps_mode:v passthrough -max_interleave_delta 0 text.mkv
# After capturing text.mkv:
python3 "$ROOT/tools/subtitle-frame-probe.py" "$RUN/frames" --witness-screens --text
```

### Apple TV 4K subtitle gate

Use the [optimized host and runner](#frame-by-frame-subtitles) on a physical
AppleTV6,2. Set `PLOZZ_HOME_DEVICE_ID` and its LAN IPv4 `TV_IP`. The locked
runner serves only this TV. It tests direct streams, not Emby negotiation or transcodes.
Use private 42–75 second, zero-based, 23.976 fps MKVs with one non-forced track:
UHD PQ with embedded SRT and matching sibling `.srt`, UHD PQ with DVD subtitles
(five long lines and real pauses in seconds 1–40), plus marked ASS and its witness.

```sh
failed=0
gate() { python3 tools/run-subtitle-gate.py --tv "$TV_IP" "$@" || failed=1; }
for track in off dialogue sidecar; do
  for link in clean remote outage; do gate "$FILM" --case "$track" --link "$link"; done
done
for link in clean remote; do
  gate "$BITMAP" --case bitmap --link "$link"
  gate "$MARKED" --case animation --link "$link"
done
for clip in "$WITNESS" "$PGS_WITNESS" "$SRT_WITNESS" "$VTT_WITNESS"; do
  gate "$clip" --case witness --link remote
done
gate "$FILM" --case dialogue --link clean --delay 1
gate "$FILM" --case dialogue --link clean --delay -1
test "$failed" = 0
```

`remote` adds 120 ms per request and caps aggregate delivery at 34 Mbps.
`outage` also interrupts delivery for 19 seconds after five seconds of
playback. Require one actual 1–30 s freeze, stable ink and continuous picture
timestamps through recovery. Compare bytes against Off. Only an earlier
offset may exceed the embedded SRT budget of 125% of the clip's size.

The gate requires at least 920 native pictures in seconds 1–40, no missing
picture timestamps, p95 new-picture interval ≤51 ms (three 59.94 Hz refreshes),
and no unexpected stalls or sampling holes over 100 ms. Dialogue checks
look for brief clears, missing ink and stuck lines outside a 150 ms boundary
margin. Animation checks require real artwork and ordered marker changes.
Readback can lead the compositor: only `witness` compares the two markers
on screen. All three launches must independently match 24 screenshots across
at least eight positions. For these rapid SDR markers, `paired` must stay
on for local HLS and off for software. Check routes in `result.json`.
Keep `.build/subtitle-runs` evidence, including failures.

## Apple TV grid

For the shared System grid, `see-all-grid-scroll` checks a complete simulator
traversal, not display timing. On an approved physical TV, use
`tools/run-physical-home-rows-first.sh` with the isolated, optimized
`com.thatcube.Plozz.FocusHost` (`--build-grid-fixture`, verified install,
then `--build-runner`). `--check-grid` exercises held and repeated inputs,
the alphabet rail in both focus paths, delayed pages and detail return.
`--measure-grid` with `PLOZZ_GRID_ARM=control` must register the injected
stalls before comparing `swiftui` and `native`. Alternate the order of paired
runs. Compare median `XCTHitchMetric` milliseconds per second only for complete
14-row routes at 700 ms per input. The 168 titles share cached art to isolate
scrolling; this does not measure provider latency or cold image decoding.

For paged Browse, alternate `PLOZZ_GRID_ARM=hold500` and `hold500k` with
`--measure-grid`. Each arm generates only requested pages, warms up once and
measures four continuous four-second Down holds from the first row. Compare
rows traveled, scroll offsets, loaded titles, sampled resident cells, physical
memory and native hitch metrics together. Reversing direction must take one
press. `--check-grid` also jumps to item 250,000 in the larger catalog, opens
and returns from detail, crosses the letter boundary and holds Down again.
This tests sparse indexing, not loading half a million images or traversing
the entire catalog.
