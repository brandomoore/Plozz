# Continue Watching checks

Follow [Verify Plozz](SKILL.md) for setup and evidence. Pick one path.

## Include Next Up

Use the [mobile setup](mobile.md) for the chosen device.
The populated Settings host supplies Home rows; the empty host doesn't.

**iPhone:** Use the [direct probe](../../../docs/agent-device-debugging.md#fast-commands).

```bash
tools/ui-probe.py start --sim-id "$PLOZZ_SIM_ID" --fixture home-settings iphone \
  'read settings-category-editHome' 'tap settings-category-editHome' \
  'wait home-edit-home-continueWatching' 'tap home-edit-home-continueWatching' \
  'wait home-merge-next-up' 'read home-merge-next-up' \
  'toggle home-merge-next-up' 'read home-merge-next-up' \
  'toggle home-merge-next-up' 'read home-merge-next-up'
```

**iPad:** The sheet can expose the switch to accessibility before it is
hittable. Scroll it into view with XCTest, then read back each tap.

```bash
tools/ui-probe.py start --xctest --sim-id "$PLOZZ_SIM_ID" --fixture home-settings ipad \
  'read settings-category-editHome' 'tap settings-category-editHome' \
  'wait home-edit-home-continueWatching' 'tap home-edit-home-continueWatching' \
  'wait home-merge-next-up' 'swipe up' 'read home-merge-next-up' \
  'tap home-merge-next-up' 'read home-merge-next-up' \
  'tap home-merge-next-up' 'read home-merge-next-up'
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

- **iPhone and iPad:** With [mobile setup](mobile.md), check that **Go to
  Show** and **Go to Movie** open the right details. This covers fully
  visible cards, not the clipped case.

```bash
tools/xcbuild.sh ios -scheme PlozziOSInteractionTests test \
  -only-testing:PlozziOSInteractionTests/ContinueWatchingDetailsInteractionTests/testHomeContinueWatchingMenusReopenOnTheSelectedCard
```

- **Apple TV:** With [FocusHost](tv.md), Back should restore focus to the
  same card. Short Select follows the preference; Play/Pause targets the
  focused movie, not the hero. This checks the action, not the resume time.

```bash
tools/xcbuild.sh tvos -scheme PlozzHomeFixtureTests test \
  -only-testing:PlozzHomeRemoteTests/ProductionHomeNavigationTests/testContinueWatchingContextMenuAcrossCardAndFocusStyles \
  -only-testing:PlozzHomeRemoteTests/ProductionHomeNavigationTests/testContinueWatchingEpisodeContextMenuAcrossLayoutsAndFocusStyles \
  -only-testing:PlozzHomeRemoteTests/ProductionHomeNavigationTests/testContinueWatchingPlayPauseAlwaysPlaysWhileSelectFollowsPreference
```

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
