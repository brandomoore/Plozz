# Watchlist

Save movies and shows for later, even before you have a playable copy.
Your [profile](profiles.md) brings your saves and connected Watchlists
together. You don't need a tracker or a media server to save a movie
from a network share.

## Sub-features

- `watchlist-save` Add or remove a movie or a whole show without changing watch progress.
- `watchlist-browse` Find saved titles on Home or open the full list, even with the Home row hidden.
- `watchlist-query` Sort and filter the full list and keep your choices for this profile.
- `watchlist-copies` See one card for copies Plozz can match across lists and libraries.
- `watchlist-availability` Open a saved title's details and see whether a library copy is available.
- `watchlist-sources` Include a server user's Watchlist or Favorites without mixing up household members.
- `watchlist-trackers` Share additions and removals with supported tracker lists.
- `watchlist-recovery` Keep local saves while a connected list is unavailable and catch up after reconnecting.

## How to get to it (user POV)

Choose **Add to Watchlist** on the [Home](home.md) hero, in
[Movie & Show Details](movie-and-show-details.md) or in a card's action
menu. On a saved title the action becomes **Remove from Watchlist**.
Where an episode or season offers the action, it saves the show, not
that episode. On Mac, **Watchlist** in [Continue Watching](continue-watching.md)
can first look up the show. With Shortcuts, use **Add to Plozz Watchlist**
or **Remove from Plozz Watchlist** and give the title.

### Find a save

Open **Watchlist** from [navigation](navigation.md) or browse the Home
row. Renaming one renames both. The row's [See All](home.md#see-all-titles-in-a-row)
shortcut depends on how many titles there are, not how many fit onscreen.

- **Apple TV:** Use the filter and sort controls by the heading. In
  list view, move focus to preview a title; in grid view,
  move between posters.
- **iPhone and iPad:** Use the toolbar above the poster grid. Opening
  the row from Home uses the same sort and filter as the Watchlist page.
- **Mac:** Choose **Watchlist** in the sidebar. **Sort and Filter** appears
  for multiple titles or a saved nondefault choice. Home's chevron opens
  the expanded row. Offline, Watchlist filters your available downloads.

Switch between **All**, **Movies** and **TV Shows**. Sort by **Date Added**
(newest first by default), **Release Date** or **Name**, or reverse the order.
Date Added means added to Watchlist, not to a library. Undated saves come
after dated ones. **Clear Filters** restores hidden titles without adding them again.

### Which lists count?

Titles you save in Plozz go to every connected list that can match them.
Titles found only on a connected list appear in Plozz but aren't copied
to the others. A list that connects or recovers receives your existing
saves and any waiting changes.

- **Servers:** Choose the sources and linked users for this profile.
  Plex uses that viewer's Plex Watchlist, not automatically the server
  owner's, including on a server someone shares with you. When asked who
  you are on a server, choose the user and complete any PIN prompt.
  Declining skips that server's list. Selecting no servers doesn't import
  the household's lists. Jellyfin and Emby use Favorites. Those two and
  Silo need a matching item on that server to change its list.
- **Settings → Trackers:** Supported lists include Trakt's Watchlist,
  Simkl's Plan to Watch, WeTrakr's Planning and, for matching anime,
  AniList's Planning and MyAnimeList's Plan to Watch. Saving an anime
  doesn't reset a different viewing status to Planning.
- **[MDBList](mdblist.md#connect-and-choose-what-to-share):** Confirm
  **Sync watchlist** to include existing saves. Connecting, following a
  list on Home or editing MDBList's own watchlist isn't that permission.
  PublicMetaDB isn't a Watchlist choice here.

Turning off a source withdraws titles supplied only by that source.
It doesn't erase titles you saved in Plozz. **Removing a title** is
different: the change can reach other connected lists. A confirmed
removal from a synced list can also remove a Plozz save.
[iCloud](sync-and-recovery.md) carries profile changes between devices;
it doesn't turn every connected service into a synced Watchlist.

## Driving it with Plozz

Preconditions: Use a [test profile](README.md#live-test-setup) with a
saved show and an unsaved movie. Note the connected lists and server users.

- **Save and find:** Add the movie from the hero. Open Watchlist, choose
  **TV Shows** and check that only the show remains. Reopen the page,
  clear filters and find the movie once, even if two lists supply it.
  Check Home's expanded row too, if offered.
- **Remove:** Open the movie's details, remove it and go back. The show
  should remain. Reopen the movie: it should offer **Add to Watchlist**.
  A failed local removal should leave **Remove from Watchlist** available.
- **Connected lists:** After each change, check the actual list as each
  intended user and a different user's unchanged list. Reopen Plozz
  after reconnecting. A stale copy shouldn't undo a removal; a new
  addition on the service can bring the title back.

The [Mac host](../../.github/skills/plozz-verification/mac.md) compares
rejected and confirmed removals on return to **See All** using test servers.

```bash
tools/xcbuild.sh macos -scheme PlozzMac test \
  -only-testing:PlozzMacTests/MacHomeBrowseTests/testWatchlistSeeAllReconcilesOnlyConfirmedRemovalOnBack
```

## Gotchas

- Absence from a short preview or filtered grid isn't proof of removal.
  A saved catalog poster isn't proof of playback, a download or a
  [request](seerr-requests.md).
- A rejected sign-in hides titles supplied only by that list until you
  reconnect. If a shared Plex server was linked before build 79.4, sign in
  to Plex again once.
- Other failed refreshes can retain that viewer's previous titles. A successful
  empty refresh should drop titles supplied only by that list. Neither
  should show one viewer's cached list to another.
- A title missing from a list within 30 seconds of Plozz saving it there
  isn't treated as removed, unless that list has already shown it.
- Local confirmation doesn't mean every service accepted the change.
  Temporary failures retry automatically; a disconnected account needs
  reconnecting and an unmatched title needs a match. The
  [WebDAV journey](../live-checks.md#live-webdav-watchlist-journeys)
  checks local persistence and profile isolation, not remote delivery.
