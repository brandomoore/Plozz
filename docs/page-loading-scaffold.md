# Page loading scaffold

## Start work in the model

Publish the subject as soon as it's ready. Start independent metadata and
related-title requests alongside child loading, not on scroll. Keep
[ownership and cancellation](state-management.md) with the page model.

For series, fetch the server resume episode alongside the seasons. Use
the [series selection rules](feature-home/detail-and-playback.md#series).
Let the model load the opening season as soon as it can choose it. Don't
wait for a view pass or start a second request from the rail.

Use `Fanout.run` for multi-account reads. Merge in source order rather than
arrival order. Choose `.completeOnly` if partial results would mislead.
`isComplete` means no requests remain, not that they succeeded. Inspect
`failures` before treating an empty result as authoritative.

Bound caches by device memory and worst-case page size. Restore just the
opening season up to `ItemDetailViewModel.maxRestoredEpisodesPerSeason`.
Let the live fetch fill the rest. Convert provider HTML with
`HTMLText.plainText(from:)` at display time, before measuring truncation.

## Reserve space

`tools/ui-state-guard.py` checks for timer-driven skeletons and loading
branches that drop reserved space. Use `PlozzReservedPlaceholder`:

- `isPending` reserves the final content height. `revealsPlaceholder`
  controls whether the viewer sees the skeleton. Drive both from data.
- Size rails with `PlozzPlaceholderCapacity.cards(forWidth:cardWidth:spacing:)`.
  Don't reserve a rail for optional recommendations of unknown size.
- Keep a visible poster placeholder behind the first image as it fades
  in, even when scrolling or filling a tvOS grid cell from prefetch.
  Show warm first frames, quality upgrades and offscreen posters immediately.
  Reduce Motion skips the fade. Don't delay focus or loading.

## Hero stages

Reserve the hero height up front. Let large text grow the header without
stretching the artwork. Hide the native top scroll-edge effect where the
page draws its own scrim. Follow [hero continuity](swiftui-guidelines.md#hero-continuity)
for the title and actions.

- Home's displayed bitmap is a placeholder, not proof that the destination's
  artwork source is ready. Match the subject, profile and effective policy.
  Only compact portrait detail can reuse portrait art.
- On mobile, native navigation is the entrance. Don't animate text, controls
  or rows a second time. Use one image for the backdrop and reflections.
  Fade them together only if still missing at entry and arriving while
  visible. Skip that fade on return, quality changes and Reduce Motion.
  Crossfade the Play label without shrinking its reserved width.
- On Mac, start the detail hero's entrance once the details, next episode and
  logo are ready. Everything fades in and rises together with `MacHeroEntrance`, a quicker
  version of Apple TV's motion. After 0.4 seconds show what's there. Text and buttons that arrive
  later make the same move; artwork fades into its reserved space. Person, unowned title and
  downloaded title pages use it too, through `MacPageEntrance`.
  Hold cast placeholders until the online credits settle, for up to 2 seconds, so a late
  director never moves people already on screen. Never hide the group again for a later refresh.
  Show the hero's stars and director together from those same credits. Once its title,
  description and genres show, a later refresh only fills gaps. Play never waits for either.
  Look credits up on their own, without waiting for ratings. Swap placeholder cards for
  loaded ones in place: only art and text fade, so shapes and headings never move.
- On every device, fade in scores and formats that arrive after the hero with
  `heroFactArrivals`. Don't hold the hero for online scores.
- On Mac, keep Home's hero height, top crop and action inset on push and
  Back, even without a seed. An episode opening its series may pass known
  parent art, never the still. Wait for the detail lookup before choosing a
  replacement. Scroll the picture, reflection and controls together. Align
  visible heroes through the dissolve without changing scroll offsets.
  Skip alignment offscreen and transitions under Reduce Motion.

For a new stage include a monotonic `t=` in the opt-in `PLZXFAN_STDOUT=1`
trace. Keep titles, identifiers and URLs out of these public log fields.
Cover the workload in the [performance lab](performance-lab.md).
