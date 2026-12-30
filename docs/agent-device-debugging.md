# Agent device and simulator debugging

## Warm UI sessions

`tools/ui-probe.py` builds once and drives a fixture, not the installed app.
Use an owned, booted simulator UUID, never `booted` or a physical device.
Mac runs offscreen without a simulator. Its accessibility actions don't
test pointer hits, hover, keyboard focus or composited glass.

```sh
tools/ui-probe.py start --sim-id "$TV" tv 'focus handoff-page-home' left 'focus Home' jpeg
tools/ui-probe.py start --sim-id "$PHONE" iphone 'tap settings-category-appearance' 'wait appearance-cards' jpeg
tools/ui-probe.py start --xctest --sim-id "$DUO" duo 'tap settings-category-appearance' 'wait appearance-cards' shot
tools/ui-probe.py start mac 'toggle show-username' 'tile show-username'
```

Put `--regen` after `start` when project inputs change. Use `--fixture NAME`
before `tv`, `iphone`, `ipad`, `duo` or `mac`. See [fixture choices](../tools/ui-probe.py)
and [standalone views](feature-review.md). Check the destination after input
using a unique accessibility identifier or exact label.

### Fast commands

Direct simulator input needs Xcode's SimulatorKit/CoreSimulator interfaces
and Homebrew `jpeg-turbo` 3 (`PLOZZ_JPEG_PREFIX` overrides
`/opt/homebrew/opt/jpeg-turbo`). Keep private APIs out of fixture hosts and
app targets. Mac uses the fast client without these dependencies.

| Target | Commands |
| --- | --- |
| TV | `left`, `right`, `up`, `down`, `select`, `menu`, `focus`, `focus NAME`, `wait NAME`, `tile` |
| Mobile | `tap NAME`, `wait NAME`, `read NAME`, `toggle NAME`, `tile NAME` |
| Mac | `press NAME` instead of `tap NAME`, plus `tree` and `shot` |

TV uses keyboard HID. `right until NAME` and other directions stop at
the target within zero to five presses. Use `focus NAME` for asynchronous
handoffs. On mobile, `wait NAME` rechecks after navigation settles.
`toggle` verifies a switch changed. `jpeg` captures the view and `tile`
crops to the control (current focus on TV). Neither waits for animations.

For interactive use start without actions. In another shell use the printed
client path. The first command attaches automatically. With `--stream` send
one command per line and read one JSON reply per command. EOF disconnects;
`quit` ends the session.

```sh
tools/ui-probe.py start --sim-id "$TV" --fixture rails tv
# Second shell, with CLIENT set to the printed path:
printf '%s\n' down 'focus Row 0 Item 0' 'right until Row 0 Item 2' tile quit | "$CLIENT" --stream
```

### XCTest sessions

Use `--xctest` for remote semantics, mobile swipes, Duo taps, rotated or
windowed mobile fixtures, or unavailable simulator interfaces. Direct mobile
touches and cropping require full-screen portrait. Simulator batches with
`tree`, `shot`, TV `read` or mobile `swipe` select XCTest before launch.
Don't mix these with `jpeg`, `tile`, `toggle` or directional `until` guards.

```sh
tools/ui-probe.py start --xctest --sim-id "$TV" tv
# Second shell, using session from the ready JSON:
tools/ui-probe.py send "$SESSION" tree focus
tools/ui-probe.py send "$SESSION" left 'focus Home' shot quit
```

Batches quit automatically. Wait for the owner's final result. Never replay
uncertain input. Inspect replies and captures in `.build/ui-probes/<session>/`
before sharing. Command timings aren't frame latency. Shut down only
simulators you started.

## Simulator capture outside the probe

For the running app, start capture before the action and stop with Ctrl-C.
Keep output private. Use `--display=1` for the active panel when needed.

```sh
xcrun simctl spawn "$PLOZZ_SIM_ID" log stream --style compact --predicate 'category == "fanout"'
xcrun simctl io "$PLOZZ_SIM_ID" recordVideo --codec=h264 "$RUN/transition.mp4"
```

Use [physical checks](physical-device-checks.md) for hardware and the
[performance lab](performance-lab.md) for benchmarks.
