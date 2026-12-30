# Music

Play your own music while browsing Plozz. Pick an album, start a
playlist or find a song, then open Now Playing to follow the lyrics
or change what plays next. Heard a song in a movie instead?
[Identify songs](#identify-a-song-in-a-movie-or-show) works in the video player.

## Sub-features

- `music-sources` Connect Navidrome or use the music libraries your profile can access.
- `music-browse` Return to Recently Played or browse artists, albums and playlists.
- `music-search` Find a song, check its artist and album, and play the right recording.
- `music-playback` Play in order or shuffle, seek, skip, repeat and change output.
- `music-player` Move between the small player and Now Playing without restarting the song.
- `music-queue` Play a song next, add it to the end or rearrange upcoming songs.
- `music-lyrics` Match timed lyrics to a recording, follow the current line and jump to a verse.
- `music-feedback` Rate a song or mark it as a favorite on its server.
- `music-history` Keep server listening activity and optional Last.fm reporting distinct.
- `music-appearance` Change the expanded player's background without changing the rest of Plozz.
- `music-shortcuts` Start music from Siri, Shortcuts or CarPlay where available.

## How to get to it (user POV)

### Connect a music server

Already connected to **Plex**, **Jellyfin** or **Emby**? Give the
[profile](profiles.md) access to a music library on that account.
You don't need a separate music sign-in.

For **Navidrome** or another compatible **Subsonic/OpenSubsonic** server:

1. During setup or when adding a source in **Settings → Sources**, choose
   **Navidrome (Subsonic)**. This choice is available in development and
   TestFlight on Apple TV, iPhone and iPad, and in Debug on Mac.
2. Enter the server address, including any path after the hostname, and
   your username. Enter a password or choose **API Key** if the server
   supports it. On Mac, turn on **Use API key** instead.
3. Choose **Sign In** and include the account's **Music** library in the
   profile. It supplies one music library, not movie, show or Live TV pages.

### Find something to play

- **Apple TV, iPhone and iPad:** Open **Music** in [navigation](navigation.md).
  On iPhone and iPad the Music experience itself requires a development
  or TestFlight build, even for Plex. Browse **Playlists**, **Albums**,
  **Artists** or **Genres**. Music can show results from several accounts
  together. Opening an album keeps you on the account that supplied it.
- **Mac:** Open a music library in the sidebar. Start on its **Home**
  page or choose **Albums**, **Artists**, **Songs** or **Playlists**.
  **Search music** searches that library. Use **Continue Searching** for more.
- **[Search](search.md):** On TV and mobile, enter a song, artist or
  album in the main search field. Choose **Music** in mixed results.
  For a Navidrome playlist, browse **Playlists** instead of searching by name.

Open an artist to see albums. Open an album or playlist to choose **Play**,
**Shuffle** or a specific track. Selecting the second occurrence of a
repeated song should start there, not at its first appearance.
**Recently Played** can mix songs, albums and playlists. Navidrome supplies
recent albums only.

### Play and keep browsing

On **Apple TV**, selecting a song opens Now Playing. Press Back to
browse without stopping the music. On **iPhone and iPad**, tap the
small player to expand it and drag down to collapse it. On **Mac**,
click the artwork or press **Option-Command-N**. Closing the expanded
view is different from closing the player.

Scrub to a position, pause or skip. **Previous** restarts a song after
three seconds; near the start it goes back a track. **Repeat One** repeats
on a natural ending, not a manual skip. **Repeat All** starts another
pass, reshuffling if Shuffle is on. Use the system playback controls
outside Plozz or choose an output with AirPlay where available.

On mobile and Mac, follow the song's **Go to Album** or **Go to Artist**
link when supplied by the server.

To change just Now Playing, find **Music player** in Settings. On mobile
it's under [Appearance](appearance.md). On Apple TV you can also toggle
**Show album, quality & lyrics source**. On mobile and Mac, choose **Match
App Theme**, **Artwork**, **Black**, **Dark** or **Light**. The small
player keeps the app theme.

### Change what plays next

On Mac, right-click a song. **Play Next** puts it immediately after the
current song; **Add to Queue** puts it at the end. Both keep the current
song playing and require the same account. On mobile and Mac, open
**Queue** in Now Playing to jump to a song, reorder upcoming songs or
clear history separately from what's next. On Mac, drag or use
**Option-Up/Down**. Apple TV's player doesn't have the same queue editor.

Editing playback order doesn't rewrite a server playlist. Turning off
Shuffle returns to the original order with additions and removals intact.
Moving a song while shuffled changes just that shuffle.

### Find and follow lyrics

Open **Lyrics** in Now Playing. Plozz looks for lyrics for the current
recording. Online matching uses song metadata, including artist, title
and duration, to help distinguish versions such as a radio edit and an
album mix. It doesn't listen through the microphone.

- **Apple TV:** Synced lyrics scroll and highlight as the song plays.
  When no timed match is available the player returns to centered artwork.
- **iPhone and iPad:** Tap a timed line to seek. If the controls have
  faded away, the first tap brings them back. Tap again to jump.
- **Mac:** **Option-Command-L** opens Lyrics. Click a timed line to seek
  or scroll plain lyrics manually. **Settings → Music player → Look up
  synced lyrics** allows LRCLIB lookup when the server lacks timed lyrics.
  That setting applies to all profiles on this Mac.

TV and mobile can check the server and LRCLIB in parallel when online
lookup is enabled. LRCLIB can receive the title, artist, album and
duration. TV and mobile need timed lyrics. Plozz doesn't currently read
lyrics from Navidrome's server API, so an online match matters there.

### Ratings, favorites and listening history

In the mobile player, look for a five-star rating on Plex or a favorite
on Jellyfin, Emby and Navidrome. These change the song on that account.
An unavailable control isn't a zero rating. A failed save should return
to the previous value.

Server play reporting is separate from **Settings → Trackers → Last.fm**.
On Apple TV and Mac, a connected Last.fm account can receive qualifying
listens. Mobile doesn't currently send them to Last.fm. Skipping to the
end of a song isn't proof of a listen.

### Other ways to start music

Ask Siri to “Play music in Plozz” or, in Shortcuts, choose
**Play Music in Plozz**, then a song, artist, album
or playlist. Specify an artist or source to disambiguate. Choose **Play
Now**, **Shuffle**, **Play Next** or **Add to Queue**. A saved shortcut
doesn't grant access to another profile's library. On supported CarPlay
setups, open **Music** for Recently Played, Artists, Albums and Playlists,
or return to **Now Playing**.

### Identify a song in a movie or show

Turn on **Settings → Playback → Identify songs**. During an eligible
movie or episode, open **Info** and select the song card when a match
appears. On Mac, click the album cover beside the title. This uses Shazam
with the playing video's audio, not the microphone or your music library.
It needs an internet connection. Seeking clears the previous match.
Not every [video playback route](../../Sources/FeaturePlayback/README.md#responsibility)
supplies audio for recognition.

Apple Music opens the matched track when a link is available. Spotify,
YouTube Music, Amazon Music, Deezer and TIDAL search by song and artist.
Apple TV can show a QR code if it can't open the service directly.
Identifying a song doesn't add it to your library or queue.

## Driving it with Plozz

Preconditions: Use an authorized [test profile](README.md#live-test-setup),
muted output, a playlist with a repeated song and a track with known
timed lyrics. Note the source, viewer and starting favorite or rating.

- **Connect and play:** Sign in to Navidrome. Open an album, start a
  song and return to browsing. Reopen Now Playing. Check the same artist,
  cover and advancing position. The [live music check](../performance-lab.md#authorized-real-music-transitions)
  covers sign-in, artwork, favorite restoration and muted transitions.
- **Queue (mobile and Mac):** With Shuffle off, start at the second copy
  of a song and check which track follows it. Move a different track to
  the front of the upcoming queue.
  The current song and position should stay put. Skip and confirm the
  moved song plays. Reopen the playlist and check its order hasn't changed.
- **Lyrics:** Jump to a known verse on mobile or Mac. The clock and
  highlighted line should agree. Switch to another recording before
  lookup finishes; the previous song's words must not appear.
- **Identification:** Use a known soundtrack passage, then seek to
  dialogue. Check that the old match disappears. A sample card alone
  doesn't prove [recognition](../performance-lab.md#song-recognition).

## Gotchas

- A hidden Music shortcut, an inaccessible library and a failed refresh
  are different. Check the build and profile before reconnecting. Retry
  a failed source without discarding results from working sources.
- Navidrome playlists are read-only in Plozz. API keys depend on server
  support; older servers requiring plaintext password authentication
  aren't supported. If a song appears but won't play, check whether the
  [server can stream or transcode its format](../../Sources/ProviderSubsonic/README.md#contracts).
- On Mac, leaving video or Live TV doesn't restart music automatically.
  Choose **Resume Music**. Closing the music bar, switching profiles or
  losing access to a queued library discards the queue.
