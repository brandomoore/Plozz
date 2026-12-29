# Watch History

**Goal:** Every enabled video tracker should contribute the history it supports
to the same [Continue Watching](continue-watching.md) row and Next Up. Equivalent
progress should produce the same result regardless of tracker.

**Route:** Settings → Trackers → **Use only trackers for watch history**.
With this option on, trackers replace server history for the active [profile](profiles.md).
Libraries still supply playable matches. Plozz doesn't send playback progress
to media servers in this mode.

**Check:** Use [test accounts](README.md#live-test-setup) with one tracker at
a time, then combine them. Check each supported operation separately.

- **Trakt, Simkl, WeTrakr, MDBList, PublicMetaDB:** Give a playable title
  different server and tracker positions. Enable tracker-only history and
  refresh Home. Resume at the tracker position. Advance and exit; check the
  server stayed unchanged and verify the tracker write where supported.
- **AniList, MyAnimeList:** Use a verified anime episode match. Check watched
  episodes and the next suggestion, not a made-up timestamp.
- **First launch:** Delay the first tracker response. Don't show a final empty
  row or server progress while history and playable matches are pending.
- **Removal:** Check local dismissal and the remote pause separately. On
  `main`, Plozz hides the movie or series on this device for the current
  profile and tracker connections until newer playback. Only a matching
  Trakt pause has a remote removal path. A failed removal should leave the
  card available to retry. Don't infer another tracker's API limits from
  what Plozz implements.
- **Combined:** A newer pause beats completion; completion wins a tie.
  Empty or failed tracker history must not bring back server progress.
  Turn the option off and check server history and the prior **Sync across
  servers** choice return without copying tracker-only plays to the server.

**Performance:** With the same library, compare time to a usable row, complete
results and request counts with one tracker and several. Repeat with one slow
tracker. Check that existing cards stay usable during refresh.
