# Subtitles

**Goal:** Select a subtitle track, adjust timing and turn captions off.

**Route:** Play a title with a selectable text track and a known line.
Show player controls and choose **Subtitles**. On iPhone and iPad, open
**Playback options** first unless the player is wider than it is tall.

**Check:** Select the track and confirm the line appears. With only the
primary track on, adjust timing, close the menu and reopen it:

- **iPhone and iPad:** Subtitles → **Advanced…** → **Subtitle Delay**.
  Audio → **Audio Sync…** is separate. Try a route supporting only one.
- **Apple TV:** Use the **Subtitle Sync** clock when Plozz draws the track.
- **Mac:** Subtitles → **Subtitle Timing** → **Earlier** or **Later**.

Check the retained value, then replay the line against the same visual cue.
Restore the delay, choose **Off** and replay. Burned-in text won't disappear.

**Focused check:** `PlayerLayoutInteractionTests/testSubtitleAndAudioTimingRespectIndependentCapabilities`
checks [mobile controls](../testing-policy.md#run-only-what-matters) and
subtitle delay after reopening, not rendered text or timing.
