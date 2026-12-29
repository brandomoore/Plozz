# Continue Watching

**Goal:** Resume movies, TV shows and anime from one row across connected
libraries. **Include Next Up** adds suggested episodes, even if not started.
Removing a card from Continue Watching doesn't mark it watched.

**History source:** In Settings → Trackers, **Use only trackers for watch history**
builds this profile's row from enabled trackers such as Trakt and Simkl.
Libraries still supply playable matches, not progress. Empty or failed tracker
history never falls back to server history.

**Route:** Home → Continue Watching → a partially watched title. **Open details**
is the default card action; for an episode it opens the series with that
episode selected. **Play** on the TV remote skips details. Choose **Resume** if prompted.
In the player's Continue Watching panel, choosing another title should save
the current position and resume that title in place.

**Check:** Find a paused movie, TV episode and anime together in the row.
Confirm the episode and position, resume, advance and exit. Refresh Home and
reopen the same copy. Separately choose **Remove from Continue Watching** and
check that completion did not change.

**Tracker-only check:** Use a test title paused at different points on the
tracker and server, plus a title paused only on the server. Expect the tracker
position and no server-only resume. After playback, verify the tracker updated
and the server position stayed unchanged.

**iPhone fixtures:**

- Movies: `ContinueWatchingDetailsInteractionTests/testDefaultContinueWatchingOpensMovieDetails`
- TV shows: `ContinueWatchingDetailsInteractionTests/testDefaultContinueWatchingOpensSeriesWithCurrentResumeForBothProvidersAndLayouts`

**Watch for:** Trackers without pause positions can still inform Next Up.
Jellyfin Next Up dismissal can be local. See [tracker history checks](../../Tests/CoreModelsTests/TrackerHistoryFeedTests.swift),
[shared row policy](../../Sources/CoreModels/ContinueWatchingPolicy.swift)
and [watch actions](../feature-home/refresh-and-watch-state.md#continue-watching-watch-actions).
