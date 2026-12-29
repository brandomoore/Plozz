# Watchlist

**Goal:** Save a title for later and remove it from the intended list.

**Route:** On Home, find an unsaved movie in the hero. Note the active profile
and enabled Watchlist destinations. Choose **Add to Watchlist**.

**Check:** Open Watchlist and find the same movie. Reopen its details and
choose **Remove from Watchlist**. Refresh and check membership after each
change, both in Plozz and at each intended writable destination. If removal
fails, expect an error and the option to retry removal.

**iPhone fixture:** `TouchFeedbackInteractionTests/testHeroWatchlistAcknowledgesImmediatelyAndOnlyFailureAddsFeedback`

**Watch for:** Immediate feedback confirms the tap, not a completed write.
Check errors and pending retries before declaring success. A readable list
isn't necessarily writable. See [destination capabilities](../../Sources/CoreModels/WatchlistDestination.swift).
