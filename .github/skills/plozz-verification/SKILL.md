---
name: plozz-verification
description: Verify a Plozz user journey on iPhone, iPad, Apple TV or Mac, or check whether a feature-map entry still matches the running app.
---

# Verify Plozz

Read one [feature](../../../docs/features/README.md). Name the claim, entry
point, initial state and observable failure before running anything. Check
the current implementation and available controls; old instructions and
passing test names aren't specifications. Record the checkout revision.
Use the entry and the relevant procedure first, not whole module guides.
Check claims against that revision, not a different branch or a later build.
If they conflict, cite the decision in code and a distinguishing observation.
Separate stale instructions, missing test setup and suspected product bugs.

## Launch and check readiness

Run from the repository root with [build prerequisites](../../../.github/CONTRIBUTING.md#building--running).
Choose the [platform driver](../../../docs/agent-device-debugging.md#warm-ui-sessions)
or [hosted test](../../../docs/testing-policy.md#run-only-what-matters).
Verify the target, build and expected starting control before input.
Use a dedicated profile for [live checks](../../../docs/live-checks.md).
Mute playback. Never drive a shared instance concurrently.

For hosted tests, check `xcodebuild -version` and `xcrun simctl list runtimes`.
Prefer a supported stable Xcode over a beta. Set `DEVELOPER_DIR` for the
whole run, including simulator creation. Booted doesn't mean XCTest connected:
check that the selected test started and inspect its result. If the runner
hangs **before** connecting, keep the log, check the toolchain and retry once
on a fresh owned simulator. If still blocked, report no app verdict.

Unless checking Continue Watching, skip to [evidence and cleanup](#evidence-and-cleanup).

## Continue Watching pilot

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

Check **Include Next Up** in the actual Settings UI with an isolated library.
The empty Settings host doesn't supply the needed Home rows. The probe builds
and launches the presentation host, waits for Edit Home and checks each toggle.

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
The direct probe couldn't locate the sheet's Close button. Don't infer
reopen behavior from a second read in the same sheet.
For those, follow [the full journey](../../../docs/features/continue-watching.md)
in a configured app and compare independent destination reads before and after.

### Home card menus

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

## Evidence and cleanup

For hosted tests, retain the printed `.xcresult` and check the selected cases
actually ran. For probes, keep `.build/ui-probes/run-…/` private. Check `source.json`
and numbered command replies after shell exit, plus any [visual evidence](../../../docs/feature-review.md).
The batch quits automatically. Confirm the simulator is gone and evidence remains.
For live runs restore disposable state and stop only owned sessions and brokers.
Report platform, OS, source, steps, expected vs observed outcome and evidence
location. Separate failed, blocked and untested paths from passed ones.

If a step surprises you, stop and check readiness again before further input.
Never blindly retry a write. Distinguish stale instructions from missing
automation and a product regression. Correct and rerun broken recipes; don't
change expectations to match a bug. For a map audit, check each requested
feature live and report any entry points not exercised.
