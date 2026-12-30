# Watchlist

**Goal:** Save a title for later and remove it from the intended list.

**Route:** On Home, find an unsaved movie in the hero. Note the active profile
and enabled Watchlist destinations. Choose **Add to Watchlist**.

**Check:** Open Watchlist and find the same movie. Reopen its details and
choose **Remove from Watchlist**. Refresh and check membership after each
change, both in Plozz and at each intended writable destination.

**Distinguish failures:** If the hero action fails, check for error feedback
and the option to retry. A local save can still have pending remote writes.
For a title supplied only by one connected list, compare a failed refresh
(keep the last result for that viewer) with a successful empty refresh
(remove it). Never carry cached titles into a different viewer's list.

**Focused check:** `PlozziOSInteractionTests/TouchFeedbackInteractionTests/testHeroWatchlistAcknowledgesImmediatelyAndOnlyFailureAddsFeedback`
checks [mobile feedback](../testing-policy.md#run-only-what-matters), not
successful removal. The [WebDAV journey](../live-checks.md#live-webdav-watchlist-journeys)
checks local persistence and profile isolation, not remote writes.
