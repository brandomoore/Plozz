# System entry points

Start from outside Plozz to find a title, resume a show or jump straight
to an episode. What opens depends on the action and the active [profile](profiles.md).

## Sub-features

- `system-voice` Ask Siri or use Shortcuts to search, play, control playback or update your Watchlist.
- `system-server-remote` Control a playing movie or episode from your server's dashboard or a remote app.
- `system-links` Open details or play a particular movie, show, season, episode or library copy.
- `system-widgets` Pick up a video or check release dates from a widget.
- `system-top-shelf` Browse Continue Watching and Recently Added on the Apple TV Home Screen.
- `system-carplay` Open Plozz from a connected iPhone in CarPlay.

## How to get to it (user POV)

- **Siri and Shortcuts:** Try “Search Plozz” or “Play a title in Plozz”
  and give the title when prompted. You can also ask for a trailer,
  [music](music.md) or [Live TV](live-tv.md). In Shortcuts, look for
  Plozz actions to seek to a time in seconds, set volume by percentage
  or edit your [Watchlist](watchlist.md).
- **Server remotes:** Start a movie or episode, then pause, seek or stop it
  from your Jellyfin, Emby, Plex or Silo dashboard, or from an app that
  controls those servers. There is nothing to turn on.
- **Links:** Open a [Plozz link](../feature-home/library-browsing.md#open-a-title-with-a-link)
  from another app or automation. A TMDB or IMDb link in `plozz://`
  format opens details by default. Add `?play` to request playback.
- **iPhone, iPad and Mac:** Load Home, then add a Plozz widget.
  [Continue Watching](continue-watching.md) follows your play or details
  preference. [Upcoming](upcoming.md) opens the selected release.
- **Apple TV:** Put Plozz in the top row and focus it. Choose **More Info**
  or **Play** on a Top Shelf card. Adjust the shelf in **Settings →
  Everyone → Top Shelf**.
- **CarPlay:** Open Plozz and choose **Music** where available. On iOS
  26.4 or later, look for **Home**, **Library**, **Search** and eligible
  **Live TV** sources. Video needs a compatible car that permits it while
  parked. Otherwise you may get audio only.

## Driving it with Plozz

Preconditions: Choose a [test profile](README.md#live-test-setup) with
a playable episode that isn’t the show’s next suggestion. Mute playback.

Open the episode link using the show’s TMDB ID, season and episode.
Check the episode number and that playback hasn’t started. Open the same
link with `?play`. The requested episode should play, not the suggested
one. A link to a missing episode shouldn’t start another one.

Start a movie from Jellyfin. Pause, resume, seek and stop it from the
Jellyfin dashboard. The player should follow each command, and Stop should
return to the page you came from with your place saved. Leave it paused for
six minutes, then resume it from the dashboard.

## Gotchas

- Server remotes can't start a title, and don't cover music, Live TV or
  network shares. A phone that suspends Plozz in the background can't
  respond. Mac can't change episodes this way. Nothing connects while
  watch history goes only to trackers.
- Music shortcuts on iPhone and iPad need a development or TestFlight build.
- A link doesn’t grant library access. A saved shortcut can stop working
  after a profile switch.
- A PIN prompt on return to Apple TV doesn’t hide cards already on Top
  Shelf. Turn off **Show Top Shelf** to keep them private.
