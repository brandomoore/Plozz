# Video player

Watch a movie or episode, look up the cast, switch videos or adjust
the picture, sound and subtitles without leaving the player.

## Sub-features

- `player-start` Choose a copy, play or resume.
- `player-controls` Pause, seek, skip or change speed.
- `player-rotation` Turn or lock a full-screen iPhone video without changing the saved orientation.
- `player-hdr` Choose how to play Dolby Vision Profile 7 and HDR10+ videos.
- `player-tabs` Show or hide player tabs.
- `player-info` Check playback details or [identify a song](music.md#identify-a-song-in-a-movie-or-show).
- `player-chapters` Jump to a chapter.
- `player-cast` Look up an actor.
- `player-switch` Switch episodes, playlist entries or titles.
- `player-subtitles` Change tracks, timing or style.
- `player-audio` Switch soundtracks or adjust dialogue, volume and sync.
- `player-picture` Change zoom, light the black bars or sharpen the picture.
- `player-stream` Switch versions or streaming quality.
- `player-skip` Skip recaps, intros or credits manually or automatically.
- `player-next` Play the next video early or use autoplay.

## How to get to it (user POV)

Play a [movie or episode](movie-and-show-details.md), resume from
[Continue Watching](continue-watching.md) or start a [playlist](libraries.md).
If [trailers play first](trailers-and-theme-music.md), skip one or choose **Skip All**.
For a Blu-ray folder or DVD image, see [Disc playback](disc-playback.md).

- **Apple TV:** Press **Up** for controls or **Down** for the bottom tabs.
- **iPhone and iPad:** Tap for controls and tabs. Double-tap either side
  to skip. Swipe vertically on the left for brightness or right for volume.
- **Mac:** Move the pointer for controls. Click the **title** for tabs
  (a menu in narrow windows). Double-click the video for full screen.

### Player orientation

On iPhone, **Settings → Playback → Player orientation** sets how videos
start. **Follow device orientation** respects the system rotation lock.
**Landscape auto** stays sideways but lets you flip sides. **Portrait**,
**Landscape left** and **Landscape right** keep one orientation.

Tap **Rotate player** beside AirPlay to switch between portrait and
landscape. In **Follow device orientation**, you can still turn the phone
afterward. In other modes the switch lasts until you close the player.
A saved left or right preference still determines which side to use.
Hold **Rotate player** to lock the current orientation, including which
side is up. Tap or hold the lock to resume the previous rotation behavior.
Closing the player clears the lock. Neither action changes Control Center
or your profile. On iPad, rotate the device instead.

In **Settings → Playback → Video**, **Dolby Vision Profile 7** defaults to
**FEL Curves**. **Standard** converts to Profile 8.1 without adjusting scene
brightness from the enhancement layer. **HDR10** uses only the base picture.
On Apple TV, iPhone and iPad, change the mode for the current Profile 7
video in playback options without changing the profile default.

**Convert HDR10+ to Dolby Vision** is off by default on each device. Try it
when the display supports Dolby Vision but the playback setup lacks HDR10+.
It approximates scene brightness, not the original HDR10+ tone curves.

### Player tabs

**Info** is always available for movies and episodes. The other five tabs
start enabled but appear only when there's content. Hide them per profile
in **Settings → Playback → Player tabs**. Their order is fixed.

| Tab | What you can do |
| --- | --- |
| **Info** | Read the synopsis, check formats or restart. **Playback Info** shows technical details on Apple TV, iPhone and iPad. |
| **Chapters** | Jump between chapters supplied by the server or file, with or without thumbnails. |
| **Cast** | Select a face to see the person's details. |
| **Episodes** | Browse the series and play another episode. |
| **Playlist** | Jump to another entry in the playlist's saved order. |
| **Continue Watching** | Resume another title without losing your place in this one. |

### Subtitles

Edit [subtitles](subtitles.md) live over the video. Open **Subtitles**,
then **Style** on Apple TV, **Advanced… → Style** on iPhone and iPad,
or **Customize subtitle style** on Mac.

### Audio and picture

Use **Audio** to switch tracks and **…** (**Playback options** on Mac)
for speed, version and quality where available. On iPhone and iPad,
**Audio** and **Subtitles** can also be inside **…**.

On Apple TV, iPhone and iPad, look for these in-player controls:

- **Audio:** Enhance Dialogue, Volume Boost and Audio Sync where supported.
- **Zoom Mode** (**Zoom** on mobile): Normal, Crop, Stretch, Custom or
  Auto-crop black bars. Plozz remembers the choice per movie or series
  for each device type. On direct MKV playback, Normal respects the file's
  crop when available. Auto-crop looks for remaining bars inside that area.
- **Ambient Mode** lights the black bars. **Upscaling** sharpens supported video.
- [Circadian Mode](appearance.md#circadian-mode) changes the whole app,
  even after you leave the player.

### Versions and streaming quality

**Version** chooses a file or edition. In **Settings → Playback →
Version selection**, ask every time, let Plozz choose automatically or
use the first version from the server. **Remember series version choices**
can carry a matching preference to the next episode, including on another
device using [iCloud Sync](sync-and-recovery.md). Plozz matches the format,
not the previous episode's file ID.

**Quality** changes how the server streams that file. On iPhone, iPad
and Mac, set separate local and remote limits in **Settings → Playback**.
Mobile also has a cellular limit. Changing quality in the player affects
this video, not those defaults. A network share plays the original file.

### Skip ahead or keep watching

In **Settings → Playback**, choose when to skip automatically, show
**Up Next** or autoplay episodes and playlist items. Playlist order takes
priority over episode order. Hiding a tab doesn't change playback.

**Up Next** appears at the start of final credits or at the configured
minimum lead time, whichever comes first. While the player checks for a
next item, it keeps **Skip Credits** hidden. If there's no next item or
**Up Next** is off, **Skip Credits** works as usual.
On Apple TV, Select plays the next item or opens its version choices.
Dismiss **Up Next** to skip to a post-credits scene instead. Automatic
skips still follow your settings.

## Driving it with Plozz

Preconditions: Use a muted [test profile](README.md#live-test-setup), a
video with chapters and text subtitles, and another without chapters.

1. Enable **Chapters**. Play the first video, open **Chapters** and pick
   a later scene. Check that the picture and clock jump to that chapter.
2. Change subtitle size in the player. Check a line of actual dialogue
   with the controls hidden, then restore the original style.
3. Hide **Chapters** and reopen the same video. **Info** should remain
   but **Chapters** should be gone. Turn it back on. The tab should return
   for the first video but stay absent for the second.
4. Enable manual **Skip Credits** and **Up Next**. Let an episode reach
   its final credits. Delay the next item and check that **Skip Credits**
   never flashes. Only **Up Next** should appear and take remote
   focus on Apple TV. Dismiss it while credits are still playing and use
   **Skip Credits**. With no next item, only the skip should appear.

On iPhone, show and hide the controls. Close should fade with AirPlay.
Tap **Rotate player** twice without moving the phone. Check that the video
turns both ways without restarting, then reopen it to check the saved mode.
With **Follow device orientation**, hold **Rotate player** in landscape.
Check for **Orientation locked**, turn the phone to the other side and
then upright. The picture should stay put. Hold the lock again and check
that rotation follows the phone. Repeat, this time tapping to unlock.

On a Dolby Vision display, switch a Profile 7 movie to HDR10 and back.
Check the display mode and playback position. With HDMI passthrough off,
open an HDR10+ movie without native Dolby Vision before and after enabling
conversion. Check the display's signal information, not just the file badge.

Compare a direct MKV with and without top and bottom crop flags in Normal
and Auto-crop. In landscape, check that the excluded rows disappear exactly
once, faces retain their shape and subtitles follow the picture. Repeat with
SDR and Dolby Vision. Return to the unflagged copy to check for a stale crop.

With **Ask every time**, start a title with two versions while holding
the device sideways. The chooser stays portrait on iPhone and follows
the iPad's orientation. Selecting a copy or cancelling an Up Next choice
returns to the playback orientation. Open **Version** during playback
and check the same orientation behavior. On iPhone and iPad, check that
long filenames wrap without a sideways swipe and the current file is
marked. Choose the other file and check its runtime or format.
On a compatible server, lower **Quality** and check
the delivered stream changes without switching editions or saved limits.

With automatic selection and **Remember series version choices** on,
choose a non-default format. Play the next episode on a different device
with the same profile and server. Verify the matching file plays even
though its ID differs. Clear the choice and check automatic selection
returns on the original device.

This Mac check covers playlist order and autoplay with the tab hidden:

```bash
tools/xcbuild.sh macos -scheme PlozzMac test \
  -only-testing:PlozzMacTests/MacPlayerChromeTests/testPlaylistKeepsDuplicateSlotsAndAdvancesIndependentlyOfTabVisibility
```

## Gotchas

- Opening a movie from its own page doesn't start a playlist just because
  the movie belongs to one. Start it from the playlist to see that tab.
- [Live TV](live-tv.md), trailers and [external players](other-playback-routes.md#choose-a-player)
  have different controls. A missing option there doesn't mean your profile hid it.
