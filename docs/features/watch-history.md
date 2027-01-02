# Watch History

Keep your place across movies and episodes. Your watch history tells
[Continue Watching](continue-watching.md) where to resume and Next Up
which episode comes next.

## Sub-features

- `history-resume` Stop partway through a title and come back to your saved position.
- `history-mark` Mark a title watched or unwatched, or catch up through a particular episode.
- `history-servers` Share watched status and progress across matching server copies.
- `history-trackers` Use supported tracker history instead of server history for this profile.

## How to get to it (user POV)

Open a title’s menu: hold Select on Apple TV, touch and hold on iPhone
or iPad, or right-click on Mac. Choose **Mark as Watched** or **Mark as
Unwatched** where available. In a show’s episode list, **Mark Watched Up
to Here** includes earlier episodes. On Apple TV, hold Select on a season
to change the watched status of the whole season.

In **Settings → [Trackers](trackers-and-ratings.md)**, choose how to keep
your place:

- **Sync across servers** updates matching copies when you watch in Plozz.
- **Use only trackers for watch history** replaces server history for this
  [profile](profiles.md). Libraries still supply the video, but Plozz
  doesn’t send playback progress to media servers.

## Driving it with Plozz

Preconditions: Use [test accounts](README.md#live-test-setup) and matched
titles. Mute playback. Check each service separately before combining them.

- **Server history:** With **Sync across servers** off, mark a movie
  watched. Check that only the selected server changed. Mark it unwatched,
  turn sync on and repeat. Both matching copies should now change.
- **Trakt, Simkl, WeTrakr, MDBList, PublicMetaDB:** Give a playable title
  different server and tracker positions. Enable tracker-only history and
  refresh Home. Resume at the tracker position. Advance and exit; check the
  server stayed unchanged and verify the tracker write where supported.
- **AniList, MyAnimeList:** Use a verified anime episode match. Check watched
  episodes and the next suggestion, not a made-up timestamp.
- **Manual edits:** Mark a matched episode watched with two trackers enabled.
  Check each tracker separately. Where **Mark as Unwatched** is available,
  undo it and verify unrelated plays and other profiles stay untouched.
- **Switch back:** Turn tracker-only history off. Server history and the
  prior **Sync across servers** choice should return without copying
  tracker-only plays to the server.
- **Refresh:** Compare time to a usable row, complete results and request
  counts with one tracker, several and one slow response. Existing cards
  should stay usable during refresh.

## Gotchas

- Tracker-only history is experimental. A newer pause beats completion;
  completion wins a tie. Slow, empty or failed tracker results shouldn’t
  bring back server progress. On first load, expect a placeholder while
  matching. Switching profiles or trackers should clear stale cards.
- If Trakt reports inconsistent totals or an unreadable entry, Home can use
  the other verified watches and pauses. Relaunch within 15 minutes and
  check that unchanged history needs only a live activity check. A changed
  pause should update without rereading all watches. **Retry loading tracker history**
  remains available. Until a complete read succeeds, check that you can
  resume but not remove a Trakt pause or mark a title unwatched.
- **Remove from Continue Watching** isn’t **Mark as Unwatched**. In
  tracker-only mode, dismissal hides the movie or series for this profile
  and tracker set on this device until newer playback. Only a matching
  Trakt pause is removed remotely. Other cards and watched history should
  stay intact, and a failed removal should allow retry.
- Tracker-only unwatch needs a verified match and support from the
  affected services. A list count alone can’t identify a play to remove.
