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

- **[Settings](settings.md) → Subtitles:** New profiles start with **Show subtitles → On**
  and **Device Default** language. Turn on **Set separately for movies, TV
  shows & anime** to start movies at **Forced Only** and TV and anime at
  **On**. Language and SDH preferences still apply to all three. Customize
  captions here, not in the app's [Appearance](appearance.md) settings.
- **OpenSubtitles:** On Apple TV, iPhone and iPad, look under **Downloading
  subtitles** in those settings. Enable **Use OpenSubtitles** where available.
  Sign in to use your account’s allowance instead of the guest limit.
- **iPhone and iPad:** Show player controls → **Subtitles** (under **Playback
  options** in compact layouts). Choose a track, **Search & Download…** or
  **Advanced…** for delay, style and a second track where available.
- **Apple TV:** Open **Subtitles** for tracks, **Download subtitles…**,
  **Style** or the **Subtitle Sync** clock. **Dual Subtitles** can appear
  directly when Style is unavailable.
- **Mac:** In the player's **Subtitles** menu, select a track or **Open
  Subtitle File…**. Use **Secondary Subtitles**, **Subtitle Timing** and
  **Customize subtitle style**. The file picker isn't an online search.
- On iPhone, iPad and Mac, open [Downloads](downloads-and-offline.md) to refresh saved tracks.
  [Live TV](live-tv.md) has its own player and can use a separate style.

## Driving it with Plozz

Preconditions: Play a muted test episode with text subtitles. Pick a line
that coincides with a visible action.

On Apple TV, keep the interface in English and choose Greek in subtitle
settings. Play an M2TS with a nonzero start timestamp and a matching
Windows-1253 `.el.srt`. Check that Greek text appears at the elapsed time
in the file, not at the stream timestamp. Switch to an embedded track
and check that it still follows the dialogue.

Delay the track by one second (on Mac, **Later** four times). Replay the
action: the line should appear one second later. Reset and replay to see
the original timing. Choose **Off** and replay again: the line should be gone.

- **Authored ASS:** Choose a sign that changes at a hard cut and a moving
  karaoke line. Keep source formatting. When something passes in front of
  the sign, look for lettering or a mask covering it. Pause and seek to
  the first translated picture. Check that the sign appears without resuming.
  Compare placement, sharpness and
  the first and last visible pictures with the
  [Apple TV frame probe](../physical-device-checks.md#frame-by-frame-subtitles).
- **HDR dialogue:** Check that an embedded SRT line stays visible through
  the whole cue, clears in a real pause and returns with the next line.
  Adjacent plain lines should not briefly disappear or stack. Repeat with
  an external file and the [Apple TV network gate](../physical-device-checks.md#apple-tv-4k-subtitle-gate).
- **Two languages:** Swap their placement and change size. Show and hide
  the controls. Both lines should be readable when due and gone in a gap.
- **Up Next:** With **Auto-Move Away from Controls** on, bottom dialogue
  stays above the card as lines change width. Dismiss it to restore the
  saved position. Turn the setting off and confirm captions stay put.
- **Next episode:** With **Remember subtitles per series** on, choose a
  forced track. Advance to an episode with different track numbers. Expect
  the same language and forced passages, not the old number or full dialogue.
  Without a matching forced track, expect no captions.
- **Offline:** Use **Retry Subtitles** or **Update Subtitles** on a completed
  download. Disconnect and play through the same line.

This [Mac](../../.github/skills/plozz-verification/mac.md) check watches
captions change, clear and disappear after **Off**. It doesn't measure delay.

```bash
tools/xcbuild.sh macos -scheme PlozzMac test \
  -only-testing:PlozzMacTests/MacPlaybackTests/testAdvancingHebrewCaptionsChangeDirectionallyAndClear
```

## Gotchas

- Burned-in text can't be turned off. Image subtitles keep their font and
  colors. A style preview isn't a line from the movie. Check AirPlay and
  Picture in Picture separately: the overlay may not travel with the video.
- Server search can work without OpenSubtitles. OpenSubtitles searches
  share the title or release and language with that service. Search alone
  shouldn't spend a download. Check a downloaded track on screen and reopen
  the title to confirm reuse.
- If only regular subtitles exist, **Prefer SDH** can use them; **Only SDH**
  can't. Test defaults on a series without a remembered choice.
- Automatic downloads start off. On iPhone, iPad and Apple TV, enabling
  separate settings lets Plozz look for a missing anime subtitle automatically,
  even with the general download switch off. It doesn't enable OpenSubtitles.
- Live TV on Apple TV and mobile doesn't offer downloads or dual tracks.
