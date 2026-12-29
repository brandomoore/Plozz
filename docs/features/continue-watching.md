# Continue Watching

**Goal:** Resume movies, TV shows and anime from one row across connected
libraries. **Include Next Up** adds suggested episodes, even if not started.
Removing a card from Continue Watching doesn't mark it watched.

The active profile's [Watch History](watch-history.md) settings determine
which progress and watched episodes feed this row.

**Route:** Home → Continue Watching → a partially watched title. **Open details**
is the default card action; for an episode it opens the series with that
episode selected. **Play** on the TV remote skips details. Choose **Resume** if prompted.
In the player's Continue Watching panel, choosing another title should save
the current position and resume that title in place.

**Customize:** Settings → Edit Home → Continue Watching. Choose landscape
[Artwork + logo](artwork-and-logos.md), **Thumbnail** (episode still or movie
artwork), or a portrait **Poster**. **Detailed** overlays play, progress and
time. **Progress only** uses a bar instead. [Card Appearance](card-appearance.md)
controls labels and whether that bar appears.

**Compare:** Switch styles on the same paused title. Check Home, library rows
and the player panel where available. The chosen style and labels should
follow the profile without changing the titles, resume point or tap action.

**Check:** Find a paused movie, TV episode and anime together in the row.
Confirm the episode and position, resume, advance and exit. Refresh Home and
reopen the same copy. Separately choose **Remove from Continue Watching** and
check that completion did not change.

**iPhone fixtures:**

- Movies: `ContinueWatchingDetailsInteractionTests/testDefaultContinueWatchingOpensMovieDetails`
- TV shows: `ContinueWatchingDetailsInteractionTests/testDefaultContinueWatchingOpensSeriesWithCurrentResumeForBothProvidersAndLayouts`
- Styles: `SettingsInteractionTests/testContinueWatchingOffersThreeStablePresentationChoices`
- Independent controls: `SettingsInteractionTests/testContinueWatchingGroupedControlsKeepSelectionsIndependent`

**Watch for:** Jellyfin Next Up dismissal can be local. See
[shared row policy](../../Sources/CoreModels/ContinueWatchingPolicy.swift)
and [watch actions](../feature-home/refresh-and-watch-state.md#continue-watching-watch-actions).
