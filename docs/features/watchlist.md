# Watchlist

**Goal:** Save a title for later. The Watchlist row on Home previews the
same list as the dedicated **Watchlist** page in [navigation](navigation.md).
Following a [list from MDBList](mdblist.md#add-a-list-to-home) on Home
doesn't add its titles to Watchlist. [Watchlist sync](mdblist.md#connect-and-choose-what-to-share)
is a separate choice.

**Route:** On Home, find an unsaved movie in the hero. Note the active profile
and enabled Watchlist destinations. Choose **Add to Watchlist**.

**Check:** Open **Watchlist** from navigation. If the Home row offers
**See All**, open it that way too. Clear any filters and find the movie
from each route. Reopen its details and choose **Remove from Watchlist**.
After each change, refresh and check membership both in Plozz and at each
intended writable destination.
A short Home preview can omit a saved title; absence there isn't proof of removal.

**Distinguish failures:** If the hero action fails, check for error feedback
and the option to retry. A local save can still have pending remote writes.
For a title supplied only by one connected list, compare a failed refresh
(keep the last result for that viewer) with a successful empty refresh
(remove it). Never carry cached titles into a different viewer's list.

**Focused check:** In the [Mac test host](../../.github/skills/plozz-verification/mac.md),
return from details to **See All**. A rejected removal should keep the
movie; a confirmed removal should drop only the selected server's copy.

```bash
tools/xcbuild.sh macos -scheme PlozzMac test \
  -only-testing:PlozzMacTests/MacHomeBrowseTests/testWatchlistSeeAllReconcilesOnlyConfirmedRemovalOnBack
```

This uses test servers. The [WebDAV journey](../live-checks.md#live-webdav-watchlist-journeys)
checks local persistence and profile isolation, not remote writes.
