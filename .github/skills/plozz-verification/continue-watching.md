# Continue Watching checks

Follow [Verify Plozz](SKILL.md) for setup and evidence. Pick one path.

## Include Next Up

For the **Include Next Up** settings check, use a fresh
portrait iPhone on iOS 27 with the [direct probe prerequisites](../../../docs/agent-device-debugging.md#fast-commands).
Run these blocks in one Bash shell. The exit trap owns only this new simulator.

```bash
set -eu
sim=$(xcrun simctl create Plozz-Verify com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro com.apple.CoreSimulator.SimRuntime.iOS-27-0)
trap 'xcrun simctl shutdown "$sim" || echo "Check simulator state" >&2; xcrun simctl delete "$sim"' EXIT
python3 tools/run-bounded.py 120 boot -- xcrun simctl bootstatus "$sim" -b
xcrun simctl list devices booted | grep -F "$sim"
```

Use the populated Settings host. The empty host doesn't supply Home rows.

```bash
tools/ui-probe.py start --sim-id "$sim" --fixture home-settings iphone \
  'read settings-category-editHome' 'tap settings-category-editHome' \
  'wait home-edit-home-continueWatching' 'tap home-edit-home-continueWatching' \
  'wait home-merge-next-up' 'read home-merge-next-up' \
  'toggle home-merge-next-up' 'read home-merge-next-up' \
  'toggle home-merge-next-up' 'read home-merge-next-up'
```

Require `ready` on `settings-category-editHome`, the Continue Watching row,
the **Include Next Up** switch reading `1 → 0 → 1` and final `passed: true`.
This proves the control changes and returns to its default **in this sheet**.
It doesn't prove persistence, Home contents, playback or tracker writes.
For row membership, follow [the full journey](../../../docs/features/continue-watching.md)
with separate Resume and Next Up feeds. A combined feed isn't a negative control.

## Home card menus

Use the actual Home row, not a hero, settings preview or player panel.
Start with a paused movie, a paused episode and an untouched Next Up card.
Follow the [gesture for the platform](../../../docs/features/continue-watching.md).
Dismiss, reopen, then use a non-destructive action to identify the destination.
Repeat after scrolling to another card and while the row refreshes. Check the
original card retains focus or position and no ordinary tap or play fires.

- **iPhone and iPad:** With `PLOZZ_SIM_ID` set to each owned simulator, run
  `tools/xcbuild.sh ios -scheme PlozziOSInteractionTests test -only-testing:PlozziOSInteractionTests/ContinueWatchingDetailsInteractionTests/testHomeContinueWatchingMenusReopenOnTheSelectedCard`.
  This covers fully visible movie and episode cards. Separately hold on the
  visible part of a clipped card and on untouched Next Up.
- **Apple TV:** Build `PlozzHomeFixtureTests` and install `PlozzFocusHost.app`
  on the owned simulator before running the two `ProductionHomeNavigationTests`
  Continue Watching context-menu tests. The remote-only scheme lacks the host.
- **Mac:** Right-click the actual row and dismiss with Escape. Repeat on a
  different card. `MacContinueWatchingActionTests` checks actions, not clicks.

Capture the gesture through first visible response and settling. Separate
the system hold threshold from app delay. Menu existence can't prove no flicker.
For [frame measurements](../../../docs/performance-debugging.md#presented-frame-hitch-measurements),
record the build, device, layout, row size and refresh state. Separate
the first Down in a new process from repeated transitions and held reversals.
Record the reached card and frame hitches separately. Compare like workloads;
neither XCTest call duration nor a successful focus assertion measures latency.

For Showcase, use the Showcase route, not the standard row-heading check.
If the first shelf isn't ready or isn't Continue Watching, report the actual
destination. A mixed Home run isn't a Continue Watching benchmark.
