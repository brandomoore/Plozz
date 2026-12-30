# Subtitles

Follow dialogue and sound cues in the right language, at the right time,
with captions you can read.

## Sub-features

- `subtitles-auto` Choose defaults by content, language, forced passages and SDH (hearing-accessible captions).
- `subtitles-tracks` Select embedded or external tracks, distinguish similar names or turn captions off.
- `subtitles-series` Remember a choice across episodes, including Off.
- `subtitles-download` Find missing tracks through the server or OpenSubtitles; opt into automatic downloads separately.
- `subtitles-dual` Read two compatible tracks at once and adjust their appearance.
- `subtitles-style` Customize font, size, color, background, formatting and placement or follow device style where supported.
- `subtitles-sync` Shift subtitle timing independently of audio.
- `subtitles-live` Choose available live captions and optionally use a separate Live TV style.
- `subtitles-offline` Retry missing subtitles or update saved tracks on completed downloads.

## How to get to it (user POV)

- Open **Settings → Subtitles** for defaults, appearance and download options.
  Settings search can jump to individual controls. Under **Downloading
  subtitles → OpenSubtitles**, opt in to share title/release and language.
  Use guest access or sign in for a personal allowance; disconnect after testing.
- During playback show controls → **Subtitles**. On iPhone/iPad open
  **Playback options** first unless the player is wider than it is tall.
  Use **Advanced…** for timing, appearance and secondary tracks where offered,
  or **Search & Download…** for missing tracks.
- On Apple TV use the track list, **Download subtitles…**, **Style** or the
  **Subtitle Sync** clock. **Dual Subtitles** can appear directly when Style
  is unavailable. On Mac use **Open Subtitle File…**, **Secondary
  Subtitles** or **Subtitle Timing** in the Subtitles menu.
- Also check downloaded video and [Live TV](live-tv.md) in their own players.

## Driving it with Plozz

Preconditions: Use the [platform driver](../../.github/skills/plozz-verification/SKILL.md#choose-drivers)
for the fixture checks below. For playback use a test series with two text tracks,
a known visual cue and different track numbering in the next episode.

- **Selection:** On a fresh profile compare separate defaults (movies:
  Forced Only; TV and anime: On). Check anime automatic acquisition separately.
  Compare Prefer SDH with Only SDH when only regular text
  exists. With **Remember subtitles per series** on, choose a track and
  advance. Check the language and role, not the track number. Repeat with Off.
- **Reading:** Show both languages. Change size and position, show and hide
  controls and seek. Check both lines remain legible and old cues disappear.
  Change only the separate Live TV style and recheck the movie.
- **Timing:** With one text track on, shift it later (Mac: **Later**),
  replay the same cue and compare onset. Restore the offset, choose Off
  and replay. No selectable captions should remain.
- **Missing track:** Search without downloading, then select one matching
  release on a dedicated account. Check the actual language and timing,
  then reopen the title to distinguish a saved track from a transient result.
- **Offline:** In Downloads compare **Retry Subtitles** on a completed video
  missing subtitles with **Update Subtitles** on a saved one. Retry online,
  then disconnect and verify the cue actually appears.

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

Choose a system font, switch profiles and choose a bundled font. Restore
the session and reopen the menu: each profile retains its own selection.

```bash
tools/xcbuild.sh macos -scheme PlozzMac test \
  -only-testing:PlozzMacTests/MacSettingsPolishTests/testSubtitleFontMenuFollowsProfileAndRestoresOnRelaunch
```

## Gotchas

The hosted checks don't prove rendering or actual timing. Burned-in text
can't be turned off; image subtitles can't be re-fonted. Timing depends on
who draws the track. Saved files shown in Plozz need not appear over AirPlay
or in Picture in Picture. Live TV on Apple TV and mobile doesn't offer
downloads or dual tracks. Server search can work without OpenSubtitles.
