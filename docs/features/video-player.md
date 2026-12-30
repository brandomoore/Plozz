# Video player

Press **Play** or **Resume** on a movie or episode. While you watch,
bring up the controls to jump ahead, see who's on screen or change how
the video looks and sounds without leaving the player.

## Sub-features

- `player-start` Choose a copy or version, start from the beginning or resume.
- `player-controls` Pause, skip, scrub the timeline or change playback speed.
- `player-tabs` Show or hide the tabs you use while watching.
- `player-info` Read about the title, check playback details or identify a song.
- `player-chapters` Jump to a scene by chapter.
- `player-cast` Select an actor to learn more about them.
- `player-switch` Choose another episode, playlist entry or unfinished title.
- `player-subtitles` Change tracks, adjust timing or edit the subtitle style over the video.
- `player-audio` Switch soundtracks, adjust volume or bring dialogue back in sync.
- `player-picture` Change zoom, light the black bars or warm and dim the picture.
- `player-stream` Switch versions or adjust streaming quality.
- `player-skip` Skip a recap, intro or credits, by hand or automatically.
- `player-next` Start the next video early or let it play automatically.

## How to get to it (user POV)

### Start watching

Choose **Play** on a [movie or episode](movie-and-show-details.md), resume
from [Continue Watching](continue-watching.md) or start a video from a
[playlist](libraries.md). If Plozz offers several copies, choose the source
and version you want. If trailers play first, **Next Trailer** skips one
and **Skip All** goes straight to your video.

- **Apple TV:** Press Play/Pause on the remote. Use the timeline to seek,
  press **Up** for controls or **Down** for the tabs below the timeline.
- **iPhone and iPad:** Tap the video to show the controls and bottom tabs.
  Drag the timeline to seek. Double-tap the left or right side to skip
  back or ahead. Swipe along the tabs if they don't all fit. In full
  screen, swipe up or down on the left for brightness or right for volume.
- **Mac:** Move the pointer to show controls. Click the video to pause or
  resume, double-click for full screen and click the **title** to open
  the tabs. In a narrow window, the tabs can become a menu.

### Player tabs

**Info** stays available for movies and episodes. The other five tabs
appear only when there's something to show. In **Settings → Playback**,
find **Player tabs** under **Player**. All five start on. You can hide
tabs for your profile, but you can't reorder them.

| Tab | What you can do |
| --- | --- |
| **Info** | Read the synopsis, see format details or restart. On Apple TV, iPhone and iPad, open **Playback Info** for technical details. |
| **Chapters** | See the current chapter and jump to another. The server or file must supply chapter times. Pictures are optional. |
| **Cast** | Select a face to see the person's details when cast information is available. |
| **Episodes** | Browse the series and play a different episode without going back to the show page. |
| **Playlist** | When you started from a video playlist, jump to another entry in its saved order. |
| **Continue Watching** | Resume another eligible title without going Home. Plozz saves your place in the video you're leaving. |

Heard a song you like? Turn on [Identify songs](music.md#identify-a-song-in-a-movie-or-show).
When Plozz finds a match, look beside **Info** or next to the title on Mac.

### Edit subtitles while watching

Open **Subtitles** and choose a text track. For the full style editor, choose
**Style** on Apple TV, **Advanced… → Style** on iPhone or iPad, or
**Customize subtitle style** on Mac. Change the font, size, color,
background or position and see the result against the video. Image
subtitles keep their own lettering. See [Subtitles](subtitles.md) for
timing, downloads and two languages at once.

### Audio and picture

On Apple TV, open **Audio** or **More (…)**. On iPhone and iPad, look
under **…** for playback options. In landscape, **Audio** and **Subtitles**
can sit beside it. On Mac, use **Audio** and **Playback options** in the
control bar.

- **Audio:** Choose a language or another mix. On Apple TV, iPhone and
  iPad, look for **Enhance Dialogue**, **Volume Boost** or **Audio Sync**
  when supported. If you hear words before the lips move, delay the audio.
- **Speed:** Slow down or speed up playback.
- **Version** switches to another file. **Quality** changes how the server
  streams it, when supported. On mobile, changing quality here doesn't
  change the default for your network.

On Apple TV, iPhone and iPad, the same **…** menu also lets you adjust
the picture as you watch:

- **Zoom Mode** (**Zoom** on mobile): **Normal** shows the whole frame.
  **Crop** fills the screen by trimming edges. **Stretch** changes the
  proportions. **Custom** lets you zoom in or out. **Auto-crop black bars**
  detects borders in the video. Plozz remembers your choice for that
  movie or series separately on each device type.
- **Ambient Mode** lights the black bars with colors from the video
  without cropping the picture.
- **Upscaling** can sharpen lower-resolution video where supported.
- **Circadian Mode:** Choose **On** to adjust the schedule, warmth and
  dimness. Use sunset to sunrise, set your own hours or choose **Always On**.
  **Off** keeps your adjustments. On Mac, go to
  **Settings → Appearance → Circadian Mode** instead.

### Skip ahead or keep watching

Choose **Skip Intro**, **Skip Recap** or **Skip Credits** when offered.
In **Settings → Playback → Skip intros, credits & more**, choose when
Plozz should offer a button or skip automatically.

Near the end, select **Up Next** to start the next video early. A playlist
follows its saved order, even when the next entry isn't the next episode.
**Show Up Next card**, **Autoplay next episode** and **Autoplay next
playlist item** are separate settings. Hiding a tab doesn't change them.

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

This Mac check covers playlist order and autoplay with the tab hidden:

```bash
tools/xcbuild.sh macos -scheme PlozzMac test \
  -only-testing:PlozzMacTests/MacPlayerChromeTests/testPlaylistKeepsDuplicateSlotsAndAdvancesIndependentlyOfTabVisibility
```

## Gotchas

- Opening a movie from its own page doesn't start a playlist just because
  the movie belongs to one. Start it from the playlist to see that tab.
- Circadian Mode can be on without tinting the picture outside scheduled
  hours. The schedule is specific to the profile and device.
- [Live TV](live-tv.md), trailers and external players have different
  controls. A missing option there doesn't mean your profile hid it.
