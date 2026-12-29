# Agent device and simulator debugging

For [physical devices](physical-device-checks.md), [visual review](feature-review.md)
or [performance](performance-debugging.md), use the dedicated procedure.
Use the [testing policy](testing-policy.md#which-check) to choose the runtime.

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
| `iphone`, `ipad`, `duo` | `settings`, `home-settings` (includes a library), `navigation`, `detail`, `appearance`, `cards`, `playback` | `tap NAME`, `toggle NAME`, `read NAME`, `wait NAME`, `tile NAME`, `jpeg` |
| `mac` | `controls` (test switch and shared connection status), `view.NAME` | `press NAME`, `toggle NAME`, `read NAME`, `wait NAME`, `tile NAME`, `jpeg`, `tree`, `shot` |

See [feature review](feature-review.md) for standalone `view.NAME`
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

## Simulator capture outside the probe

For a running app on an owned simulator, start the relevant command before
the action. Stop with Ctrl-C after the result. Keep the output private.

```bash
xcrun simctl spawn "$PLOZZ_SIM_ID" log stream --style compact --predicate 'category == "fanout"'
xcrun simctl io "$PLOZZ_SIM_ID" recordVideo --codec=h264 "$RUN/transition.mp4"
```

Select `--display=1` for the active panel on a multi-display simulator.
Use [in-app events](physical-device-checks.md#in-app-telemetry-is-the-measurement-of-record)
for timing. A routed screen or offscreen view doesn't establish how a user got there.
