# Subtitles

Follow dialogue and sound cues in the right language, at the right time.
Choose what comes on automatically, then change it without leaving the video.

## Sub-features

- `subtitles-auto` Choose a language, full dialogue or forced passages, and a preference for sound cues (SDH).
- `subtitles-tracks` Select embedded or external tracks, distinguish similar names or turn captions off.
- `subtitles-series` Remember the primary language and whether it was forced, or keep subtitles off for a series.
- `subtitles-download` Find missing tracks through the server or OpenSubtitles.
- `subtitles-dual` Read two languages together and place the second above or below the first.
- `subtitles-style` Customize font, size, color, background, formatting and placement or follow device style where supported.
- `subtitles-sync` Shift subtitle timing independently of audio.
- `subtitles-live` Choose available live captions and optionally use a separate Live TV style.
- `subtitles-offline` Retry missing subtitles or update saved tracks on completed downloads.

## How to get to it (user POV)

- **Settings → Subtitles:** New profiles start with **Show subtitles → On**
  and **Device Default** language. Turn on **Set separately for movies, TV
  shows & anime** to start movies at **Forced Only** and TV and anime at
  **On**. Language and SDH preferences still apply to all three.
- **iPhone and iPad:** Show player controls → **Subtitles** (under **Playback
  options** in compact layouts). Choose a track, **Search & Download…** or
  **Advanced…** for delay, style and a second track where available.
- **Apple TV:** Open **Subtitles** for tracks, **Download subtitles…**,
  **Style** or the **Subtitle Sync** clock. **Dual Subtitles** can appear
  directly when Style is unavailable.
- **Mac:** In the player's **Subtitles** menu, select a track or **Open
  Subtitle File…**. Use **Secondary Subtitles**, **Subtitle Timing** and
  **Customize subtitle style**. The file picker isn't an online search.
- On iPhone, iPad and Mac, open **Downloads** to refresh saved tracks.
  [Live TV](live-tv.md) has its own player and can use a separate style.

## Driving it with Plozz

Preconditions: Play a muted test episode with two text tracks. Pick a line
that coincides with a visible action and note when it disappears. Use a
second episode with different track numbers.

- **Read and adjust.** Select both languages. Swap their placement and
  change size. Show and hide the controls, then seek into a gap. Both lines
  should be readable when due and gone in the gap. Changing only the Live
  TV style shouldn't change this video.
- **Correct the timing.** With one text track, delay it by one second
  (on Mac, **Later** four times). Replay the action: the line should appear
  one second later. Reset and replay to see the original timing. Choose
  **Off** and replay again: the line should be gone.
- **Continue a series.** With **Remember subtitles per series** on, choose
  a forced track. Advance to the renumbered episode. Expect the same language
  and forced passages, not the old number or full dialogue. If there's no
  matching forced track, expect no captions. Repeat with **Off**.
- **Check defaults.** Use a series without a remembered choice. When only
  regular subtitles exist, **Prefer SDH** can use them; **Only SDH** can't.
  Compare a movie before and after enabling separate settings.
- **Find a missing track.** Where offered, enable **Downloading subtitles →
  OpenSubtitles** on a [test profile](README.md#live-test-setup). Search,
  then select a matching release. Check language and timing on screen.
  Reopen the title to check reuse. Search alone shouldn't spend a download.
- **Watch offline.** Use **Retry Subtitles** on a completed download with
  missing tracks or **Update Subtitles** on one with saved tracks. After
  the update, disconnect and play through the same line.

<details>
<summary>Run the platform checks for controls and rendered captions</summary>

Use the [platform driver](../../.github/skills/plozz-verification/SKILL.md#choose-drivers).
The mobile and TV checks below exercise controls, not the timing of visible lines.

### iPhone and iPad

Pick Spanish and restore Device Default. Change **Subtitle Delay** and reopen
Advanced. The value should persist. **Audio → Audio Sync…** is independent;
check each when the other is absent.

```bash
tools/xcbuild.sh ios -scheme PlozziOSInteractionTests test \
  -only-testing:PlozziOSInteractionTests/SettingsInteractionTests/testSubtitleLanguagePickerSelectsAPresetAndRestoresDeviceDefault \
  -only-testing:PlozziOSInteractionTests/PlayerLayoutInteractionTests/testSubtitleAndAudioTimingRespectIndependentCapabilities
```

### Apple TV

In **Subtitle Sync**, Right advances 50 ms. Reset clears the offset and
returns focus to the adjustment control. Reopen at zero; Back returns to Subtitles.

```bash
tools/xcbuild.sh tvos -scheme PlozzHomeFixtureTests test \
  -only-testing:PlozzHomeRemoteTests/PlaybackOptionsRemoteTests/testSubtitleSyncResetAndBack
```

### Mac

During uninterrupted playback, inspect the caption overlay at 3, 5, 7,
9 and 10 seconds: the text or image changes, clears, returns, then
disappears after **Off**. Separately check the order of two paused lines
and the primary forced track across episodes. These checks don't measure
a manually applied delay.

```bash
tools/xcbuild.sh macos -scheme PlozzMac test \
  -only-testing:PlozzMacTests/MacPlaybackTests/testAdvancingHebrewCaptionsChangeDirectionallyAndClear \
  -only-testing:PlozzMacTests/MacPlaybackTests/testAdvancingPrimaryPGSChangesPositionAndClears \
  -only-testing:PlozzMacTests/MacSetupPresentationTests/testPlayerShowsBothSubtitleFilesAndReordersThemWhilePaused \
  -only-testing:PlozzMacTests/MacSetupPresentationTests/testSeriesSubtitlesFollowPrimaryRoleNotStreamNumber
```

</details>

## Gotchas

- Burned-in text can't be turned off. Image subtitles keep their font and
  colors. A style preview isn't a line from the movie. Check AirPlay and
  Picture in Picture separately: the overlay may not travel with the video.
- Server search can work without OpenSubtitles. OpenSubtitles searches
  share the title or release and language with that service.
- Automatic downloads start off. On iPhone, iPad and Apple TV, enabling
  separate settings lets Plozz look for a missing anime subtitle automatically,
  even with the general download switch off. It doesn't enable OpenSubtitles.
- Live TV on Apple TV and mobile doesn't offer downloads or dual tracks.
