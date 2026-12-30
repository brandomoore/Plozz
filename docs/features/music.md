# Music

Open **Music**, pick something from the home page or browse by category,
then press **Play**. Keep listening while you browse or open **Now Playing**
for the full player.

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
2. Pick something from **Recently Played**, **Playlists**, **Albums** or
   **Artists** on Music Home. Or browse a whole category, including
   **Genres** on Apple TV, iPhone and iPad or **Songs** on Mac.
3. Select a song to play it. For an album or playlist, choose **Play**,
   **Shuffle** or the song you want to start with.

### Keep browsing or open the full player

**iPhone, iPad and Mac:** The current song appears in a dock at the bottom.
Tap the dock on iPhone or iPad, or click the artwork on Mac, to expand
**Now Playing**. Drag down on iPhone or iPad, or click **X** on Mac, to
go back to browsing. The song keeps playing.

**Apple TV:** Selecting a song opens **Now Playing** full screen. Press
**Back** to keep browsing. Instead of a bottom dock, each Music page
shows a small card with the current song. Select the card to return to
the full player. When there's no active song, there's no card.

### While you listen

- **Lyrics:** Open **Lyrics** to follow the highlighted line. On iPhone,
  iPad and Mac, select a timed line to jump to that verse. Mac can also
  show plain lyrics you scroll yourself.
- **Queue:** On iPhone, iPad and Mac, open **Queue** to move songs up or
  down without changing the playlist. On Mac, right-click a song to
  **Play Next** or choose **Add to Queue** to put it at the end.
- **Ratings and favorites:** On iPhone and iPad, rate a Plex song out of
  five stars or favorite a song on Jellyfin, Emby or Navidrome.
- **Appearance:** Find **Music player** in Settings to change the full
  player's background. The dock keeps the app theme.
- **Last.fm:** Connect it in **Settings → Trackers** to share listens
  from Apple TV and Mac, independently of your server's history.

### Other ways to start music

Use [Search](search.md) on Apple TV, iPhone or iPad, or **Search music**
inside a Mac library. Ask Siri to “Play music in Plozz,” choose **Play
Music in Plozz** in Shortcuts or open **Music** in CarPlay.

### Connect a music server

If your [profile](profiles.md) has access to a **Plex**, **Jellyfin** or
**Emby** music library, you're ready to listen. No extra sign-in is needed.

For **Navidrome** or another Subsonic/OpenSubsonic server, choose
**Navidrome (Subsonic)** during setup or in **Settings → Sources**.
Enter the server address, username and password or supported API key.
Choose **Sign In** and include the **Music** library in your profile.

### Identify a song in a movie or show

This is a [video player feature](../../Sources/FeaturePlayback/README.md#responsibility).
Turn on **Settings → Playback → Identify songs**. When Shazam recognizes
a song in the video, select it in **Info** or click the cover beside the
title on Mac to choose a music service.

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
- **Lyrics:** Apple TV, iPhone and iPad need timed lyrics. Online lookup
  can send title, artist, album and duration to LRCLIB. Navidrome relies
  on this lookup. On Mac, **Settings → Music player → Look up synced
  lyrics** applies to all profiles.
- **Mac:** After watching video or Live TV, choose **Resume Music** to
  continue where you left off. Music doesn't restart automatically.
