# Subtitles

**Goal:** Select a subtitle track, adjust timing and turn captions off.

**Route:** Play a title with a selectable subtitle track and a known spoken
line. Show player controls → Subtitles.

**Check:** Select the track and confirm its text appears. If subtitle delay is
available, change it, choose Done and reopen Subtitles. Check the retained
value and replay the line to check timing. Restore the delay, choose Off and
replay the line to confirm the text disappears.

**iPhone fixture:** `PlayerLayoutInteractionTests/testSyncControlsLiveInsideSubtitlesAndRespectCapabilities`

**Watch for:** Audio and subtitle delay are separate capabilities. Burned-in
text cannot be switched off. See [track choices](../../Sources/FeaturePlayback/TrackMenuBuilder.swift).
