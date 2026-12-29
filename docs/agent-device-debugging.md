# Agent device and simulator debugging

A repeatable route for an agent (or a contributor) to observe app behaviour and
capture evidence **without asking the user to drive the app**, and to know exactly
which parts still need a human. Written from the Home/hero flicker investigation,
where the difference between guesswork and a fix came down to getting
millisecond-accurate state transitions rather than screenshots.

Read [performance-debugging.md](performance-debugging.md) for profiling and
[testing-policy.md](testing-policy.md) for which checks a change needs. This file
covers observation and capture only.

## Rules that apply everywhere

- **Never prompt for passive read-only diagnostics, and don't ask step-by-step
  once a device is targeted.** Reading installed-app info, container logs/caches
  (`devicectl device info`, `devicectl device copy from`), and local or tracker
  watch-history state is passive observation and never requires permission
  prompts (keep personal media titles and account details out of committed repo
  files and public GitHub posts, not out of local debugging with the device
  owner). Unprompted device installation, credential/signing changes, merging,
  or distribution still require standing local test-device authorization or the
  user targeting that device in the session (once targeted, complete the full
  diagnose, diagnostic-relaunch, and fix-redeploy loop without step-by-step
  prompts). Serialize concurrent physical-device runs through
  `tools/lib/physical-device-lock.py`. See `AGENTS.md`.
- **Keep the phone unlocked and awake.** `devicectl` refuses launches while the
  device is locked (`FBSOpenApplicationErrorDomain error 7`, "Locked"), and every
  capture then silently records nothing. Set **Settings → Display & Brightness →
  Auto-Lock → Never** for the session and verify with a screenshot probe before
  trusting any later result.
- **Never hide a transient state behind a timer.** Gating a skeleton on
  `Task.sleep` produces measurements that cannot be reproduced. Gate on data
  (`hasPersistedSnapshot`, `isRestoringSnapshot`, `hasExplicitSeasonSelection`)
  so a capture can prove the behaviour.
- **A screenshot burst is not a measurement.** `devicectl` costs ~2.4 s per
  screenshot and screen recording is unavailable on current iPhones. Use
  in-app telemetry for timing questions and screenshots only for appearance.

## Warm UI sessions

Use `tools/ui-probe.py` for several interactions with **one running fixture**.
It builds once through `tools/xcbuild.sh`, not once per action. It does not
attach to an installed Plozz app.
Use an explicitly owned, booted simulator UUID (never `booted` or a physical
device), or the unhosted Mac test. Mac renders standalone SwiftUI views in
an invisible, nonactivating panel. `press` invokes the control's accessibility
action in process. It never moves the pointer, types into the desktop, launches
the Mac app or captures the screen. This does not test real pointer hit testing,
hover, keyboard focus or composited glass.

```bash
# Use --regen once if the generated project predates the probe targets.
tools/ui-probe.py start --regen --sim-id "$TV" tv \
  'focus handoff-page-home' left 'focus Home' 'down until Settings' \
  select 'focus handoff-page-settings' jpeg
tools/ui-probe.py start --sim-id "$PHONE" iphone 'tap settings-category-appearance' 'wait appearance-cards' jpeg
tools/ui-probe.py start --sim-id "$PAD" ipad 'tap settings-category-appearance' 'wait appearance-cards' 'toggle Gradient Backgrounds'
tools/ui-probe.py start mac 'toggle show-username' 'tile show-username'
```

Supply `--fixture NAME` before the platform to switch scenarios:

| Platform | Fixtures (default first) | Input and focus |
| --- | --- | --- |
| `tv` | `navigation`, `rails`, `showcase`, `detail`, `appearance`, `cards`, `playback` | `left`, `right`, `up`, `down`, `select`, `menu`, `focus`, `focus NAME`, `wait NAME` |
| `iphone`, `ipad`, `duo` | `settings`, `navigation`, `detail`, `appearance`, `cards`, `playback` | `tap NAME`, `toggle NAME`, `read NAME`, `wait NAME`, `tile NAME`, `jpeg` |
| `mac` | `controls` (test switch and shared connection status), `view.NAME` | `press NAME`, `toggle NAME`, `read NAME`, `wait NAME`, `tile NAME`, `jpeg`, `tree`, `shot` |

See [feature review](screenshots.md#feature-review) for standalone `view.NAME`
fixtures, one-off routes and silent video. Use `duo`, not `iphone`, for the
iPhone Duo simulator. Direct touches can miss on Duo. Use `--xctest` for
Duo taps; feature review selects XCTest for those routes before launch.
Always confirm the destination, not just the input.

### Fast commands

TV and mobile probes use a direct simulator connection by default. This
requires Xcode's private SimulatorKit/CoreSimulator interfaces and Homebrew
`jpeg-turbo` 3 (`PLOZZ_JPEG_PREFIX` overrides `/opt/homebrew/opt/jpeg-turbo`).
The adapter is compiled for the Mac **only**; no private APIs are linked into
the app or fixture hosts. The Mac probe uses an unhosted XCTest with the
same fast client and needs no simulator or `jpeg-turbo`. Use the `client`
executable printed after preparation:

```bash
tools/ui-probe.py start --sim-id "$TV" --fixture rails tv
# In a second shell, set TV_CLIENT to the printed client path.
"$TV_CLIENT" attach
"$TV_CLIENT" down 'focus Row 0 Item 0' right
"$TV_CLIENT" 'right until Row 0 Item 2' 'left until Row 0 Item 0'
"$TV_CLIENT" jpeg tile
"$TV_CLIENT" quit
```

Keep the client process alive with `--stream` for scripted scenarios. Write
one command per line, and read one JSON reply for each. This avoids spawning
a new process per step, particularly when several builds are running. EOF
disconnects the client; `quit` finishes the owner. For example:

```bash
tools/ui-probe.py start --sim-id "$PHONE" iphone
# In a second shell, use the printed client path:
printf '%s\n' attach 'tap settings-category-appearance' 'wait appearance-cards' \
  'toggle Gradient Backgrounds' 'read Gradient Backgrounds' \
  'tile Gradient Backgrounds' jpeg quit | "$PHONE_CLIENT" --stream
```

On iPhone and iPad, `tap NAME` sends a digitizer contact at the control's
live accessibility activation point. `wait NAME` after a push checks that
the target exists, UIKit navigation has settled, and the target still exists.
`toggle NAME` on mobile or Mac verifies a binary switch changed and returns
both values. Use a unique accessibility identifier or an exact label.
`jpeg` captures the simulator framebuffer or offscreen Mac view; `tile NAME`
captures the named control clipped to the view. Neither waits for cosmetic
animations. Direct mobile input and cropping require full-screen portrait.

The first command attaches automatically. A direction returns previous and
current focus; `DIRECTION until NAME` stops on the matching identifier or
label (including zero presses), with a hard limit of five. A failed guard
ends the session before the next action. Use `focus NAME` to wait for an
asynchronous handoff. `jpeg` captures the current simulator framebuffer;
`tile` crops to the focused element's visible accessibility frame before
encoding. An input delta is not a guarantee that an animation has settled.
No macOS input events, window activation or desktop recording are used.
The launcher temporarily enables application accessibility on the **owned
simulator** if necessary and restores the original settings on exit. It
never changes Mac accessibility settings.

Direct TV mode uses simulator keyboard HID (arrows, Return, Escape), not a
physical remote. Use `--xctest` for `XCUIRemote` semantics or if the selected
Xcode cannot expose the required interfaces. Keep the existing hosted
regressions for held buttons and focus bounce.
TV batches containing `tree`, `read` or `shot`, and mobile batches
containing `tree`, `swipe` or `shot`, select XCTest **before** launch.
Use `--xctest` for those commands in interactive sessions, for rotated or
windowed mobile fixtures, or for the original Mac transport. Do not mix
simulator XCTest commands with direct-only guards or JPEG commands. Without
`jpeg-turbo`, ordinary commands use XCTest with a diagnostic. Failures after
launch never trigger a replay on another backend.

### Measuring warm sessions

```bash
python3 tools/tests/benchmark_ui_probe.py tv --sim-id "$TV"       # 4K
python3 tools/tests/benchmark_ui_probe.py iphone --sim-id "$PHONE" --stream
python3 tools/tests/benchmark_ui_probe.py ipad --sim-id "$PAD" --stream
python3 tools/tests/benchmark_ui_probe.py mac --stream
```

Each run measures five fresh sessions, five iterations per session. Default
timings include a new client process per command. With `--stream`, client
startup is charged to attach, and each subsequent command includes the full
pipe round trip and any JPEG write. Simulator attach opens HID, accessibility
and display on an existing device connection and verifies the initial scene.
Mac attach connects to the prepared offscreen test and reads a live control.
Preparation (build, install and fixture launch, or offscreen test setup) is
reported separately. The benchmark checks actual control state changes and
image dimensions; a failed assertion is not a timing sample. These are
harness timings, not app frame times. Python `send` works too but pays
Python startup overhead.

### XCTest sessions

These support `tree` (accessibility hierarchy), `read NAME` (one control's
state), `wait NAME` (existence), and `shot` (fixture PNG). Prefer a unique
accessibility identifier to an exact label or title. Use explicit postconditions
to prove an interaction worked.

For exploration, leave the first command running with **no actions**. After
the `ready` JSON line, use its `session` value in another shell in this checkout:

```bash
tools/ui-probe.py start --xctest --sim-id "$TV" tv
# Second shell:
tools/ui-probe.py send "$SESSION" tree focus
tools/ui-probe.py send "$SESSION" left 'focus Home' shot
tools/ui-probe.py send "$SESSION" quit
```

Batches quit automatically. The owner reports `passed` only after the chosen
runner finishes. A failed command ends the test; never replay an uncertain input.
Limits: two minutes idle, ten minutes after readiness, 500 commands including
`quit`. Each simulator session reserves only its own probe destination.
Direct mode releases the checkout/SDK build lane after install; XCTest
holds it through the test. Other worktrees can use different simulators.
The caller still owns simulator shutdown and disposal.

In XCTest mode, `startup_ms` includes build and test setup; `launch_ms`
measures fixture launch through readiness. `elapsed_ms` is the command
round trip between the controller and runner, not frame latency. XCTest
`client_ms` also includes the interactive handoff. Logs, replies and requested
captures stay in `.build/ui-probes/<session>/`; XCTest's `build.log` names
the retained `.xcresult`. Inspect captures before sharing.
Use the [performance lab](performance-lab.md) for application benchmarks.

## Simulator lanes

Simulators give continuous video and full logs, and cost nothing on the device.

**Build the presentation host** (UI harness):

```bash
PLOZZ_SIM_ID="$UDID" tools/xcbuild.sh ios -scheme PlozziOSProbeTests
```

Use the [incremental build wrapper](../.github/CONTRIBUTING.md#building--running)
for local simulator and Mac builds. Do not allocate per-task output folders.

**Install and launch:**

```bash
xcrun simctl install <UDID> <path>/PlozziOSPresentationHost.app
xcrun simctl launch --terminate-running-process <UDID> \
  com.thatcube.Plozz.PresentationHost --continue-watching-details-fixture
```

Fixtures live in `Tests/iOSPresentationHost/` and `Tests/HomePresentationSupport/`
and are selected by launch arguments (`--detail-selection-fixture
--selection-series`, `--browse-movies`, `--browse-server-films`,
`--detail-route-parity`, …).

**Logs (this is the reliable channel):**

```bash
xcrun simctl spawn <UDID> log stream --style compact \
  --predicate 'category == "fanout"' > /tmp/log.txt &
SIMCTL_CHILD_PLZXFAN_STDOUT=1 xcrun simctl launch ...
```

`SIMCTL_CHILD_`-prefixed variables reach the app. `simctl launch --stdout=` does
not materialise output on this toolchain; the log stream does.

**Continuous video** (the only way to see sub-second transitions):

```bash
xcrun simctl io <UDID> recordVideo --codec=h264 --display=1 --force out.mp4 &
# --display is REQUIRED when more than one display exists (error 22 otherwise)
kill -INT <record pid>          # writes the file on SIGINT
```

Extract frames with AVFoundation (`AVAssetImageGenerator`) — there is no `ffmpeg`
on the build host. Then classify frames rather than eyeballing them: a per-frame
"is the hero band present, and at what y/height" pass distinguishes a slot flap
(band absent) from a metric settling (band resized).

## Real device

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

**Probe first** — a black frame means the device is asleep/locked and nothing that
follows will work:

```bash
xcrun devicectl device capture screenshot --device <UDID> --destination /tmp/p.png
# ~50 KB and uniform black => asleep;  100 KB+ with content => awake
```

**Launch with stdout bridged:**

```bash
xcrun devicectl device process launch --device <UDID> --console \
  --terminate-existing -e '{"PLZXFAN_STDOUT":"1"}' com.thatcube.Plozz.selfbuild
```

`-e` takes a **JSON dictionary**; a bare `KEY=1` corrupts argument parsing
(`DecodingError … not valid JSON`). `--terminate-existing` is a cold launch; omit
it to *activate* an already-running app, which is the foreground-return path.
Note `--terminate-existing` also resets what a "return" measures — for the real
background/foreground lane, launch the app, background it (`process launch
com.apple.Preferences`), then activate it without `--terminate-existing`.

**Install a signed build:**

```bash
tools/install-verified.sh <UDID> <path>/Plozz.app --force
```

Installs need the device awake, and installing mid-measurement invalidates the
run you are in — finish the capture first.

**Installed-app Home timing diff:** the TestFlight app and the self-build are
separate bundle identifiers, so both can stay installed. They emit the same
`PLZBOOT HomeVM`/`HomeAgg` telemetry when launched with `PLZBOOT_STDOUT=1`; the
runner launches each one, timestamps the console stream and writes a Markdown
report plus raw JSON:

```sh
python3 tools/device-timing-diff.py --device <UDID> --runs 3
```

Pass `--self-build-configuration Release` when the self-build is optimized, and
compare like configurations. Wall offsets include CoreDevice launch overhead;
the app-side `HomeAgg`/row milliseconds are the better comparison. Benchmark
reports are intentionally not committed; capture them locally when comparing.

**What is not available:** screen recording (`CoreDeviceError 1001 — Screen
Recording capability not supported`), and `idevicescreenshot` from
libimobiledevice cannot see the device (pairing mismatch). Budget ~2.4 s per
screenshot and design around it.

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

## Automated checks without a user

- **Unit/logic:** use the [package runner](../.github/CONTRIBUTING.md#tests) for the affected targets.
- **UI:** `PLOZZ_SIM_ID="$UDID" tools/xcbuild.sh ios -scheme PlozziOSPresentationTests test`.
  Hosted flows that need `XCUIRemote` or a
  tvOS simulator ≥ 18 cannot run on every host; say so instead of calling a
  focused run a full pass.
- **tvOS compile:** `tools/xcbuild.sh tvos` — a compile check only, not a hosted test pass.
- **Package resolution:** a pin that is only a branch tip upstream cannot be
  fetched by SHA. Fetch the branch and check the package workspace out at the
  commit, or SwiftPM fails with `Couldn't check out revision …`.

## Real device without a tap channel

`idb ui tap` and `idb ui describe-all` are simulator-only. On a physical device
the companion can list, install and launch, but refuses accessibility/HID
commands; `devicectl` has no tap injection either. Do not re-prove that. Drive
the app with the screenshot router, which reaches the same screens a tap does by
file request.

**Arm it.** Launch the self-build with the shots variable set:

```bash
xcrun devicectl device process launch --device <id> --console \
  --terminate-existing \
  -e '{"PLOZZ_SHOTS_NFS_HOST":"localhost","PLZXFAN_STDOUT":"1"}' \
  com.thatcube.Plozz.selfbuild
```

The rig polls `Documents/.plozz-shots-request` and writes
`Documents/.plozz-shots-ack` once the screen has been reached. Move files with
`devicectl device copy to|from --domain-type appDataContainer
--domain-identifier com.thatcube.Plozz.selfbuild`.

Requests are `verb?query`: `detail?title=…`, `play?title=…&at=…&pause=1`,
`tab?name=…`, `rotate?to=landscape`. A `play` title is matched against the
library, so an episode's own name selects that episode.

**Player probes.** A presented player is a full-screen cover, and navigation
requests can be suspended while it is up. For skip/seek checks, add temporary
DEBUG seams in the player view and handle the verbs in the poller rather than the
tab-shell router:

- `skipCurrentSegment` → `viewModel.skipActiveSegment()`
- `seekCurrentPlayback` → `viewModel.requestSeek(to:origin:)`
- `togglePlayback` → `viewModel.togglePlayPause()`
- `describeCurrentSkip` → one line of `pos/button/active/segments`
- `setSkipMode` / `setUpNextEnabled` → mutate and save
  `settings.playback.settings` where the app model is in scope

Verbs: `skip`, `seek?to=`, `resume`, `closeplayer`, `skipstate`,
`skipmode?mode=on|autoInstant|off`, `upnext?on=0|1`. A seek pauses on profiles
with seek-without-pausing off; follow it with `resume` before asserting that
playback advances.

**First-run gate.** A capture launch must decline the iCloud Sync choice or the
root never becomes drivable: call `completeICloudOnboarding(false)` in
`PlozziOSScreenshotSeed.applyIfRequested` when the shots variable is present.

Record the ack text as evidence (`pos=… button=… active=… segments=…`), not a
screenshot alone. Screenshots show layout; the ack shows state.

## Human-in-the-loop checklist

Some paths still need a person: system permission dialogs, signing prompts, and
first-run UI that the capture rig does not seed.

1. Ask the user to unlock the device and set Auto-Lock to Never.
2. Start the console capture **first** (`--console`, 3–4 minutes).
3. Ask for the exact sequence ("open a series, let it settle, press Back, twice").
4. Read the captured lines; if the count is zero, the device was locked or the
   taps did not happen — say that instead of reporting a pass.

Report evidence as it is: command output, line counts, frame classifications.
"A build succeeded" is not "the behaviour is fixed".
