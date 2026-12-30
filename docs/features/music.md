# Music

Play a song, album or playlist from your library. Keep listening while
you browse or open **Now Playing** for the full player.

## Sub-features

- `music-browse` Pick from Music Home or browse by category.
- `music-playback` Play a song, album or playlist, shuffle, skip or repeat.
- `music-player` Return to Now Playing from the dock or Apple TV card.
- `music-search` [Search](search.md) for a song, album or artist.
- `music-queue` Change what plays next.
- `music-lyrics` Follow the words or jump to a verse.
- `music-feedback` Rate a song or mark it as a favorite.
- `music-history` See recent plays or share listens with Last.fm.
- `music-appearance` Change the full player's background.
- `music-shortcuts` Start music with Siri, Shortcuts or CarPlay.
- `music-sources` [Connect a music server](#connect-a-music-server).

## How to get to it (user POV)

### Start listening

1. Open the **Music** tab. On Mac, choose a music library in the sidebar.
2. Pick from **Recently Played**, **Playlists**, **Albums** or **Artists**
   on Music Home. You can also browse **Genres** on Apple TV, iPhone and
   iPad or **Songs** on Mac.
3. Select a song or choose **Play** or **Shuffle** on an album or playlist.
   On Apple TV, **Play** takes focus when tracks become available.

### Keep browsing or open the full player

- **iPhone and iPad:** Tap the current song in the bottom dock to expand
  **Now Playing**. Drag down to keep browsing.
- **Mac:** Click the artwork in the bottom dock to expand the player.
  Click **X** to keep browsing.
- **Apple TV:** Songs open full screen. Press **Back** to browse.
  Instead of a dock, each Music page shows a **Now Playing** card
  when a song is active. Select it to return to the full player.

### While you listen

- **Lyrics:** Follow synced lyrics. On iPhone, iPad and Mac, select a
  timed line to jump to that verse. Plain lyrics are Mac-only.
- **Queue:** On iPhone, iPad and Mac, scroll above the current song for
  **History**. Clear history or rearrange upcoming songs without editing
  the playlist. On Mac, right-click for **Play Next** or **Add to Queue**.
- **Ratings and favorites:** On iPhone and iPad, rate a Plex song out of
  five stars or favorite a song on Jellyfin, Emby or Navidrome.
- **Appearance:** Find **Music player** in Settings to change the full
  player's background without changing the dock.
- **Last.fm:** Connect in **Settings → Trackers** to share listens from
  Apple TV and Mac.

### Other ways to start music

Use [Search](search.md) on Apple TV, iPhone or iPad, or **Search music**
inside a Mac library. Ask Siri to “Play music in Plozz,” choose **Play
Music in Plozz** in Shortcuts or open **Music** in CarPlay.

### Connect a music server

Use your [profile's](profiles.md) existing Plex, Jellyfin or Emby music
library. For Navidrome or another Subsonic/OpenSubsonic server, choose
**Navidrome (Subsonic)** during setup or in **Settings → Sources**, then
add the **Music** library to your profile.

### Identify a song in a movie or show

Enable **Settings → Playback → Identify songs**. Select a Shazam match
in the [video player's Info tab](video-player.md#player-tabs) or click
the cover beside the title on Mac.

## Driving it with Plozz

Preconditions: Use a [test profile](README.md#live-test-setup) with a
music library, muted output and no active song.

1. Open **Music**. Pick an album from Music Home or browse **Albums**.
   Start the first of several songs and note its title and elapsed time.
2. Browse to another artist without starting another song. The dock
   (Apple TV: the page's Now Playing card) should show the original song.
3. Open the full player from the dock or card. The same song should be
   further along, not back at the start. Skip and check that the dock or
   card updates when you go back.

For server setup and playback transitions, see the
[live Navidrome check](../performance-lab.md#authorized-real-music-transitions).

## Gotchas

- **Music missing?** Check [navigation](navigation.md) and profile access.
  Music on iPhone and iPad requires a development or TestFlight build.
  Adding Navidrome requires one of those builds on Apple TV, iPhone and
  iPad, or a Debug build on Mac.
- **Navidrome:** Recently Played shows albums only. Browse **Playlists**
  rather than searching by name. [Playlists are read-only](../../Sources/ProviderSubsonic/README.md#contracts).
- **Lyrics:** Online lookup shares song metadata with LRCLIB. Navidrome
  needs it for synced lyrics. On Mac, **Look up synced lyrics** applies
  to all profiles.
- **Mac:** After watching video or Live TV, choose **Resume Music** to
  continue where you left off. Music doesn't restart automatically.
