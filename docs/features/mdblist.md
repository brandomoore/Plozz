# MDBList

Turn a public movie or TV list into a [Home](home.md) row without signing
in. Connect MDBList to use your own lists, see scores from more critics
and audiences on a title's page, or leave a rating of your own.

## Sub-features

- `mdblist-public` Add a public list by link without connecting an account.
- `mdblist-account` Connect MDBList to the current [profile](profiles.md), browse your lists and liked lists, or search public lists.
- `mdblist-rows` Follow a list in its original order or show just the titles you can play.
- `mdblist-scores` Compare individual sources and MDBList's combined score alongside library ratings.
- `mdblist-rate` Rate a movie, show or episode, change your score or remove it.
- `mdblist-playback` Choose whether to send progress and watched changes to MDBList.
- `mdblist-history` Review watched movies and episodes before importing or exporting history.
- `mdblist-watchlist` Edit your MDBList watchlist directly or sync it with Plozz.

## How to get to it (user POV)

### Add a list to Home

Open the [Home editor](home.md#edit-home) and choose **Add row → Custom
row**, or open **Sources** in an existing custom row. On Mac, click
**Choose Sources…**. Pick **MDBList**.

- **Public link:** Paste the list's page address into **MDBList URL** and
  choose **Use link**. If it offers separate movie and TV lists, pick one.
  Using a link while signed out doesn't turn on tracking or sync.
- **Connected account:** Pick from **My Lists** or **Liked Lists**.
  Choose private lists here, not by sharing a private link. If the profile
  allows discovery, enter a list name and choose **Search** to find public lists.

**In my libraries** keeps only verified matches for this viewer. **All
titles**, where allowed, includes missing titles too. Open one to check
availability or [request it](seerr-requests.md). Opening it never sends a request.

Keep **Source order** to follow the list's ranking. Preview the row and
save it to Home. Change the [layout, filters or sort](home.md#build-a-custom-row)
in Plozz; edit the list itself on [mdblist.com](https://mdblist.com/).
Home refreshes lists automatically. To see a recent change sooner after
connecting, use **Settings → Trackers → MDBList → Refresh lists**.

### Connect and choose what to share

Open **Settings → Trackers → MDBList**, choose **Connect MDBList** and
approve the device code on MDBList. Check the account shown when you return.

- **Track playback** starts on connection or reconnection. Turn it off if
  another app already reports playback or you only want lists and scores.
  Choosing which [watch history](watch-history.md) to use for resuming
  is a separate decision.
- With tracking on and tracker-only history off, use **Compare watch history**
  to review imports from MDBList or **Export server history** to review what
  you'll send, where supported. Select titles, review the changes and
  confirm. You can export up to 50 titles at a time.
- **Sync watchlist** stays off until you confirm **Enable sync**. This
  includes titles already added to your [Plozz Watchlist](watchlist.md).
  Changes then go both ways. This is separate from following a list on Home.

### Compare scores and rate a title

Open [movie or show details](movie-and-show-details.md). MDBList can fill
gaps with scores from individual services and its own combined score.
It doesn't replace a score your server already supplies for the same source.

In **Settings → Ratings & spoilers → Rating sources**, choose and order
sources for movies, TV shows or anime. **Maximum ratings shown** limits
the header, not the full **Ratings** section further down the page. Choose
**Unlimited** to show all eligible header scores. Home and details share
the source preferences, but you can show or hide ratings on each separately.

Choose **Rate** or your existing score in the title's actions. On Mac,
open **More actions** on the detail page; Discover can show the star directly.
Give a movie, show or individual episode **1–10** in half steps. Choose
**Remove rating** to clear it. For movies and shows, the same menu lets you
edit MDBList's watchlist even when **Sync watchlist** is off.

## Driving it with Plozz

Preconditions: Use a [test profile](README.md#live-test-setup) that allows
discovery. Pick a public list with two known titles near the top, only one
playable. For scores, use an authorized test account and a movie or show
with a known score missing from the server. Check spoiler settings first.

- **List:** While disconnected, add the link with **All titles** and
  **Source order**. Reopen Home and compare both titles with the original
  list. Switch to **In my libraries**. Only the playable match should remain
  in the preview, saved row and expanded grid. The original list stays intact.
- **Scores:** Note the title's existing scores. Connect, enable the known
  source and reopen the title.
  Check the source name and value, not just the number of badges. With two
  available scores and the header limit set to one, expect one in the header
  and both in **Ratings**. Restore the previous preferences.
- **Personal rating:** With permission to write, set a half-step rating,
  verify it on MDBList and restore the original value. Confirm that neither
  the published scores nor Watchlist membership changed.

The [Mac host](../../.github/skills/plozz-verification/mac.md) checks
public-row isolation, supplemental scores, rating a Discover movie and
removing a show's rating via **More actions**. These use test responses,
not live account approval or writes.

```bash
tools/xcbuild.sh macos -scheme PlozzMac test \
  -only-testing:PlozzMacTests/MacTrackerTests/testSignedOutMDBListPickerSavesAPublicRowAndRetiresItOnProfileSwitch \
  -only-testing:PlozzMacTests/MacHeroBadgeTests/testDetailInformationRendersConnectedRatingsWithoutRequiringServerScores \
  -only-testing:PlozzMacTests/MacTrackerTests/testUnmatchedDiscoverDetailRatesAndUpdatesOnlyTheDirectWatchlistThenRetires \
  -only-testing:PlozzMacTests/MacTrackerTests/testSeriesDetailOffersMDBListWithoutPlaybackOptionsAndRemovesTheShowRating
```

## Gotchas

- A public row doesn't connect an account or unlock extra ratings.
  Switching profiles shouldn't expose another viewer's private lists or scores.
- Missing or conflicting TMDb IDs can prevent rating a title. Spoiler
  protection can hide scores. Some servers manage their own ratings exclusively.
- Episode scores require verified numbering and MDBList Supporter access.
  A show average isn't an episode score. Rating an episode yourself needs
  its own TMDb ID, not a Supporter subscription.
