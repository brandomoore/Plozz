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
- `search-availability` Tell playable titles from missing ones. With Seerr, see what you can request and what's pending.
- `search-return` Open a result and go back to the same query and results.
- `search-recents` Reopen a title or person, or clear this profile's recent selections on this device.
- `search-recovery` Change a search while results arrive, clear it or retry after a failure.

## How to get to it (user POV)

- **iPhone and iPad:** Open the Search tab or sidebar item (check **More**
  on iPhone). Tap the field or reselect the iPhone tab. Clearing text keeps
  you in search; **Cancel** takes you back to browsing.
- **Apple TV:** Open Search in navigation. Browse below the keyboard or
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

Preconditions: Use an online [test profile](README.md#live-test-setup).
For Discover, use a non-kids profile with **Show Discover in Search** on.
For the server check, pick two enabled libraries on different servers.

- **Find a movie across servers.** Choose three movies matching one query:
  one only on server A, one only on B and one on both. In **Movies**, find
  each once. Open the shared movie's server picker (Mac: **More actions →
  Server**) and switch between A and B. Hide B's library and repeat. Only
  A's copies should be playable. Restore the library.
- **Browse for something new.** Hide watched titles and check that a known
  watched card disappears. Open an unowned title: it must not play. With
  Seerr, look for a clock on a pending request and a plus on a requestable
  title. A partly owned show can offer **More Seasons** on the same card.
- **Narrow a search.** Try an exact title, part of it, a misspelling and a
  year. Check the year and episode number before opening a result. Search a
  director, open their portrait under **Cast & Crew**, then go back. The
  query remains. Where supported, try a studio name absent from the title.
- **Find music.** Compare artist, album, playlist and song artwork with
  the signed-in library. Open the artist, album and playlist, going back
  between selections. In unified Search try the song title and artist in
  either order. Play it muted and check the track and artist in Now Playing.
- **Revisit a result.** Open **Recently Searched** where available. Expect
  opened titles and people, not typed queries or songs. Clear the list and
  check another profile is unaffected.
- **Recover.** Replace a slow query; late results must not replace the new
  ones. With Discover off, compare a miss with one unavailable source
  (keep other hits) and all sources failing (show an error). Reconnect and retry.

<details>
<summary>Run the platform checks with simulated libraries</summary>

Use the [platform driver](../../.github/skills/plozz-verification/SKILL.md#choose-drivers).
These checks don't use the live accounts above.

### iPhone and iPad

Clearing text keeps the keyboard up; Cancel restores the active filter.
Returning from a person or filtering to Movies keeps the query. Results
stack on a compact phone and sit side by side on a full-width 11-inch
iPad. This checks the filter control, not exclusion of watched titles.

```bash
tools/xcbuild.sh ios -scheme PlozziOSInteractionTests test \
  -only-testing:PlozziOSInteractionTests/SearchKeyboardInteractionTests/testClearingRestoresBrowseFiltersWithoutDuplicateChrome \
  -only-testing:PlozziOSInteractionTests/SearchKeyboardInteractionTests/testPersonResultOpensFromCastFilterAndKeepsQueryOnReturn \
  -only-testing:PlozziOSInteractionTests/SearchKeyboardInteractionTests/testMixedResultsShowTypeYearAndEpisodeAndKeepQueryWhenFiltered
```

### Apple TV

Move from the keyboard across the category row. The focused filter stays
visible and changes the results. Move down to a result and back up; the
same category stays selected.

```bash
tools/xcbuild.sh tvos -scheme PlozzHomeFixtureTests test \
  -only-testing:PlozzHomeRemoteTests/NativeSidebarHandoffTests/testSearchCategoryRowScrollsAndFiltersWithTheRemote
```

### Mac

Check Discover before typing, pending status on detail and returning to
a result after switching sidebar destinations. A studio query renders
three posters for four copies and retains both sources of the shared film.
Music shows artwork for all four result types, restores the query after
visiting an artist and album, and queues the matching songs.

```bash
tools/xcbuild.sh macos -scheme PlozzMac test \
  -only-testing:PlozzMacTests/MacDiscoveryTests/testMountedSearchShowsVerifiedDiscoveryRailAndRequestStatus \
  -only-testing:PlozzMacTests/MacBrowsePolishTests/testKeyboardSearchKeepsResultsAcrossDetailAndSidebarAndRechecksHiddenLibraries \
  -only-testing:PlozzMacTests/MacBrowsePolishTests/testStudioSearchShowsFastMoviesMergesOwnersAndRejectsLateAndDeniedResults \
  -only-testing:PlozzMacTests/MacMediaPolishTests/testMusicSearchPagesScopedCatalogAndRestoresResultsAfterArtistAndAlbum
```

</details>

## Gotchas

- A catalog result can remain after hiding a library. A Play button alone
  doesn't identify the copy. The [live Mac indexed search](../../Sources/AppShellMac/README.md#live-mac-playback)
  checks source IDs without a window; it can't prove one visible card.
- Changing server users, library access or Discover can hide recent items
  without clearing them. A miss shouldn't bring back Discover suggestions.
- In unified Search, Plex, Jellyfin and Emby support audio playlists.
  Subsonic/Navidrome returns artists, albums and songs. CarPlay video
  search doesn't include studio lookup.
