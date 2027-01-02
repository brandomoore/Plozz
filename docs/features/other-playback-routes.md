# Other playback routes

Open a file on your Mac, send a video to another player or keep watching
while you use another app.

## Sub-features

- `playback-file` Open a local file on Mac without adding a library.
- `playback-external` Choose another player for one video or make it the device default.
- `playback-pip` Keep a supported video playing in a floating window.
- `playback-output` Choose an AirPlay receiver or use a connected display.

## How to get to it (user POV)

### Choose a player

On Apple TV, iPhone or iPad, hold **Play** on a supported title and choose
**Play in**. On Mac, choose **Play With** on the title’s details, or use
**File → Open File…** (Command-O) for a file on your Mac.

To change the default for everyone on this device, open **Settings →
Playback → Advanced**. Look for **External player** on TV and mobile or
**Default player** on Mac. Options include Infuse, VLC and a custom player,
plus Native Player on Apple TV.

### Keep watching

- **iPhone and iPad:** In the [player](video-player.md), choose **Picture
  in Picture** or **AirPlay** when available. With a wired display, you can
  keep the controls on your device and watch on the other screen.
  **Settings → Playback → Player → Start Picture in Picture automatically**
  controls what happens when you leave the app during playback.
- **Mac:** Start **Picture in Picture** from the video controls. For
  [music](music.md), choose **AirPlay** when available.

## Driving it with Plozz

Preconditions: Use a supported server movie, a trusted installed player
and Plozz as the default. Mute both apps.

Choose the other app for one play. Check that the movie actually plays
there, not just that the app opens. Stop it, return to the same title and
use ordinary **Play**. It should open in Plozz again.

On iPhone and iPad, open **AirPlay** while playing a video or a supported
live channel. Wait past the controls’ auto-hide delay. The picker and
controls should stay open. Dismiss without switching outputs and check
that the controls hide again after the usual delay.

## Gotchas

- Only choose an app you trust. It may receive a link containing server
  credentials. Incompatible sources can still play in Plozz.
- Infuse 8.4.7 or later on TV and mobile and Native Player on Apple TV
  can return progress. VLC, custom players and all external players on
  Mac don’t. Switching back doesn’t mean you finished.
- Live TV stays in Plozz, as do downloads on iPhone and iPad. Plozz’s
  skip markers and autoplay don’t follow you into another player.
- Check [subtitles](subtitles.md) on the screen showing the video.
  An overlay in Plozz may not appear there.
