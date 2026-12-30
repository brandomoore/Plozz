# Search

Find something to watch or listen to across your servers, whether you know
the title or want suggestions.

## Sub-features

- `search-discover` Browse and filter Discover before typing.
- `search-video` Find movies, TV shows, anime and episodes by title or year.
- `search-credits` Find people, explore their work or find movies by studio.
- `search-music` Find artists, albums, playlists and songs, including by title plus artist.
- `search-sources` Combine enabled libraries, grouping matching video copies without merging remakes.
- `search-ranking` Compare Top Results and type filters; try partial names and misspellings.
- `search-artwork` Recognize results by poster, episode image, portrait or cover.
- `search-availability` Distinguish playable, missing, requestable and pending titles.
- `search-return` Open a result and return to the same search.
- `search-recents` Revisit opened titles and people, not typed queries or music; clear the profile's history.
- `search-recovery` Replace a query in flight, clear it or retry a failed search.

## How to get to it (user POV)

- Open **Search** in the tab bar, sidebar or TV navigation; check **More** on
  iPhone if it overflows. Select the field or tap the active iPhone Search
  tab again to start typing.
- Where supported, dictate a search even from another screen. Expect results,
  not the immediate playback of a voice **Play** action.
- Apple TV and Music-enabled iPhone/iPad builds include enabled music
  libraries. On Mac use **Music → Search music** for those results.
- CarPlay video has a separate Search surface. [Live TV](live-tv.md) searches
  channels and programs; Settings searches controls.

## Driving it with Plozz

Preconditions: Use the [platform driver](../../.github/skills/plozz-verification/SKILL.md#choose-drivers)
for the fixture checks below. For live checks start online with a non-kids test
profile, **Show Discover in Search** on and two enabled servers.

- **Browse:** Set **Hide watched**, type a query and clear it. Editing
  continues; **Cancel search** restores the filter menu with an active filter.
  Separately check the actual switch and exclusion of a known watched title.
- **Credits:** Find a director, filter to **Cast & Crew**, open the portrait
  and go back. The query remains and hidden credits stay out.
- **Servers:** Search a term matching one unique title on each server and a
  movie both carry. Find both unique hits and one movie with both sources.
  Hide one library and repeat. Its copy must no longer be playable. Check
  availability on a Discover-only result, then turn Discover off and retry.
  With Seerr connected, compare a complete show with one that has requestable
  seasons. Look for **More Seasons** on the latter, not a second missing show.
- **Matching:** Compare an exact title with a partial match, then add a year
  to distinguish remakes. On a supporting library, enter a studio absent
  from a credited movie's title. Look in Top Results and Movies.
- **Music and images:** Search a song with its artist in either order. Open
  an artist, album and playlist, then play the song muted. Compare artwork
  on each hit with its source, including signed-in libraries and video results.
- **Recovery:** Replace a slow query before it finishes. Only the new results
  should remain. With Discover off, take one test server offline: keep the
  other's hits. Compare a genuine miss with all libraries failing; reconnect
  and retry the failure. Reopen a recent title, clear recents and check that
  another profile is unaffected.

### iPhone and iPad

Check filter restoration and returning from a person's page. Filter mixed
results to Movies without losing the query. In portrait, results stack on
a compact phone and sit side by side on a full-width 11-inch iPad. The
unwatched flag stays visible.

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

Use the keyboard to enter Search, open a result and switch away via the
sidebar. Returning restores the detail. Hidden libraries must stop contributing.

```bash
tools/xcbuild.sh macos -scheme PlozzMac test \
  -only-testing:PlozzMacTests/MacBrowsePolishTests/testKeyboardSearchKeepsResultsAcrossDetailAndSidebarAndRechecksHiddenLibraries
```

## Gotchas

The hosted checks don't query real servers. A Play button alone doesn't
identify the source. Changing server users, library access or Discover can
hide recents without clearing them. Kids profiles don't get Discover. Plex, Jellyfin and
Emby support audio playlist search; Subsonic/Navidrome returns artists,
albums and songs. Don't expect studio lookup in CarPlay video search.
