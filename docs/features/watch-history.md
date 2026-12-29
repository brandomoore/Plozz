# Watch History

**Goal:** Choose where a [profile](profiles.md) gets watched status and
resume positions for [Continue Watching](continue-watching.md) and Next Up.

**Route:** Settings → Trackers → **Use only trackers for watch history**.
Normally, servers supply history. With this option on, enabled trackers such
as Trakt and Simkl supply it instead. Libraries still supply playable matches.
Plozz doesn't send playback progress to media servers in this mode.

**Check:** With a test account, pause the same movie at different positions
on the server and a tracker that supports pauses. Enable tracker-only history
and refresh Home. Resume from the tracker's position, advance and exit.
Verify the tracker updated and the server position didn't. Turn the option
off: server history and the previous **Sync across servers** choice should
return without copying tracker-only plays to the server.

**iPhone fixture:** `SettingsInteractionTests/testTrackerOnlySwitchPreservesTheHiddenCrossServerPreference`

**Watch for:** Empty or failed tracker history never falls back to server
progress. Across trackers, a newer pause beats completion; completion wins
a tie. Trackers without pause positions can still inform Next Up through
watched episodes. See [history feed tests](../../Tests/CoreModelsTests/TrackerHistoryFeedTests.swift).
