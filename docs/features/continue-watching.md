# Continue Watching

**Goal:** Resume a movie or TV episode, start the next episode with **Include
Next Up** enabled, or dismiss a card without marking it watched.

**Route:** Home → Continue Watching → a partially watched title. **Open details**
is the default card action; for an episode it opens the series with that
episode selected. **Play** skips details. Choose **Resume** if prompted.
In the player's Continue Watching panel, choosing another title should save
the current position and resume that title in place.

**Check:** Try a movie and a TV show. For the show, confirm the season and
episode match the card. Note the position, resume, advance without finishing and exit.
Refresh Home and reopen the same copy. Compare the row, resume point and
configured server or tracker. Separately choose **Remove from Continue Watching**
from the card menu; refresh and check that completion did not change.

**iPhone fixtures:**

- Movies: `ContinueWatchingDetailsInteractionTests/testDefaultContinueWatchingOpensMovieDetails`
- TV shows: `ContinueWatchingDetailsInteractionTests/testDefaultContinueWatchingOpensSeriesWithCurrentResumeForBothProvidersAndLayouts`

**Watch for:** A suggestion from Next Up need not have progress. Compare the
same profile, server user and episode when tracker and server positions differ.
A matching Trakt pause alone does not authorize a server write. Jellyfin Next Up
dismissal can be local. See [shared row policy](../../Sources/CoreModels/ContinueWatchingPolicy.swift)
and [watch actions](../feature-home/refresh-and-watch-state.md#continue-watching-watch-actions).
