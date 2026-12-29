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
- **First launch:** Delay the first tracker response. Expect a placeholder,
  not an empty result or server progress, until history and library matching
  finish. Switching profiles or tracker connections must withdraw stale cards.
- **Removal:** Dismiss a matched movie or episode. Neighbours should stay
  visible. The movie or series stays hidden on this device for this profile
  and tracker set until newer playback, even without a pause to delete.
  Only a matching Trakt pause is removed remotely. Verify watched history
  stays intact and failed removal leaves the card available to retry.
- **Combined:** A newer pause beats completion; completion wins a tie.
  Empty or failed tracker history must not bring back server progress.
  Turn the option off and check server history and the prior **Sync across
  servers** choice return without copying tracker-only plays to the server.

**Performance:** With the same library, compare time to a usable row, complete
results and request counts with one tracker and several. Repeat with one slow
tracker. Check that existing cards stay usable during refresh.
