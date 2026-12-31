# Search

Open **Search** to find something to watch or listen to. Browse Discover
without typing, or search across the libraries your profile can use. You
don't have to remember which server has the movie.

## Sub-features

- `search-discover` Browse trending, popular and upcoming titles. Hide watched titles or show what's available now.
- `search-video` Find movies, TV shows, anime and individual episodes. Use the year to tell remakes apart.
- `search-sources` See one result for matching video copies across servers, with the available sources intact.
- `search-music` Find artists, albums, playlists and songs. Open an artist, album or playlist, or play a song.
- `search-artwork` Recognize results by their posters, episode stills, portraits and cover art.
- `search-credits` Open a person's filmography or find a studio's movies.
- `search-ranking` Start with Top Results, then narrow by type without retyping.
- `search-availability` Tell playable titles from missing ones. With [Requests](seerr-requests.md), see what you can request and what's pending.
- `search-return` Open a result and go back to the same query and results.
- `search-recents` Reopen a title or person, or clear this profile's recent selections on this device.
- `search-recovery` Change a search while results arrive, clear it or retry after a failure.

## How to get to it (user POV)

Open **Search** from your [navigation](navigation.md). Browse Discover
before typing, or enter a title, artist or name. You don't need Seerr to
browse Discover. Already looking at a movie or show? Explore related titles
or follow a cast member from [Movie & Show Details](movie-and-show-details.md).

For **Show Discover in Search**, open **Settings → Screens & Navigation →
Search** on Apple TV or **Settings → App navigation** on mobile and Mac.
In Discover, choose **Available now** or **Not in Your Library**. Either
works with **Hide watched**. **Available now** also hides upcoming rows.

- **iPhone and iPad:** Tap the field or reselect the iPhone tab. Clearing text keeps
  you in search; **Cancel** takes you back to browsing.
- **Apple TV:** Browse below the keyboard or
  dictate a title with the Siri Remote where supported. A voice **Search**
  opens results; **Play** is a different action.
- **Music:** On Apple TV and Music-enabled iPhone/iPad builds, use the
  same field. Choose **Music** in mixed results to see more than the preview.
  Music-only matches appear directly.
- **Mac:** Choose **Search** in the sidebar for video and people. For music,
  open a music library and use **Search music**. Choose **Continue Searching**
  if there are more pages. This searches that library, not every music account.

Search in [Live TV](live-tv.md) finds channels and programs. Settings search
finds controls. CarPlay video has its own search.

## Driving it with Plozz

Preconditions: Use an online [test profile](README.md#live-test-setup)
with the libraries needed for the path you're checking.

- **Discover:** With **Show Discover in Search** on for a non-kids viewer,
  hide watched titles. A known watched card should disappear. A missing
  movie shouldn't play. With Seerr or Silo, distinguish a pending request (clock)
  from a title you can request (plus).
- **Across servers:** Pick one query matching a movie only on A, one only
  on B and one on both. In **Movies**, find each once. Switch between
  both copies of the shared movie (Mac: **More actions → Server**). Disable
  B's library, not just its shortcut. Only A's copies should remain playable.
  Restore access.
- **Music:** Compare artist, album, playlist and song artwork with the
  library. Open a result, return to the same query, then play a song
  muted. Check the artist and track in Now Playing.
- **Filtering:** On [Apple TV](../../.github/skills/plozz-verification/tv.md),
  move across the categories, down to a result and back. The focused filter
  should stay visible and the selection should stick. This remote check
  uses simulated results, not live servers.

```bash
tools/xcbuild.sh tvos -scheme PlozzHomeFixtureTests test \
  -only-testing:PlozzHomeRemoteTests/NativeSidebarHandoffTests/testSearchCategoryRowScrollsAndFiltersWithTheRemote
```

## Gotchas

- A catalog result can remain after disabling a library. A Play button alone
  doesn't identify the copy. The [live Mac indexed search](../../Sources/AppShellMac/README.md#live-mac-playback)
  checks source IDs without a window; it can't prove one visible card.
- **Recently Searched** contains opened titles and people, not typed queries
  or songs. Changing server users, library access or Discover can hide items
  without clearing them.
- Late results shouldn't replace a newer query. A miss isn't a network
  error: keep hits from working sources, and offer retry if all fail.
- In unified Search, Plex, Jellyfin and Emby support audio playlists.
  Subsonic/Navidrome returns artists, albums and songs. CarPlay video
  search doesn't include studio lookup.
