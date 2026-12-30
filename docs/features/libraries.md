# Libraries

Explore one video library or browse several together without knowing
which server has a title. You can change how you browse without changing
what anyone else sees on the server.

## Sub-features

- `libraries-access` Choose which sources and libraries a [profile](profiles.md) can use.
- `libraries-open` Open one library from [Home](home.md) or give it a shortcut in [navigation](navigation.md).
- `libraries-all` Browse **All Libraries** and choose among matching copies of a title.
- `libraries-recommended` Find recent additions, unfinished titles and recommendations from just this library.
- `libraries-browse` Sort titles and combine filters by watch status, format, genre or year.
- `libraries-layout` On Apple TV, switch between a grid and a list with a preview, or jump by letter.
- `libraries-tags` Follow a tag from a movie or show to related titles across libraries.
- `libraries-collections` Open a collection to browse its members or change how its cover appears.
- `libraries-playlists` Browse video playlists and play through them in their saved order.
- `libraries-folders` Explore a server's folder structure or browse files on a network share.
- `libraries-customize` Arrange tabs across libraries, then personalize the rows inside one library.

## How to get to it (user POV)

### Open one library or all of them

Choose libraries during [profile setup](profiles.md#set-up-a-profile) or
open **Settings → Sources** and select the source to change what's included.
On **Home → Libraries**, choose a tile. If two servers both call a library
Movies, check the source before opening it.

For a shortcut, look in Apple TV navigation, the iPhone tabs or **More**,
the iPad tabs or sidebar, or the Mac sidebar. On mobile, add a missing shortcut
in **Settings → App navigation → Add tab**. On Mac, use **Settings → App Navigation**.

With more than one eligible video library, choose **All Libraries** in
navigation for one combined view. Matching copies share a card. Open
[details](movie-and-show-details.md) to see the available sources.
This doesn't merge the libraries on the servers or rearrange Home.

To explore one topic across libraries, select a **tag** on a movie or
show's details while online. Back returns to that title.

### Browse within a library

- **Recommended** shows rows for this library, such as Continue Watching
  and Recently Added. [See all on Home](home.md#see-all-titles-in-a-row)
  expands just the selected row. Choose **Browse** for the library's catalog.
- **Browse:** Use **Sort** and **Filter** (**Sort and Filter** on Mac).
  Where supported, find duplicates or unmatched titles, sort by rating
  or last played, or combine **Unwatched** or **HDR** with genre and year.
  In a TV library, **Last Episode Date Added** finds shows with newly added
  episodes, even old ones. **Date Added** uses the show's own date.
- **Apple TV:** Choose **List** for a preview beside the selected title or
  **Grid** for more covers. This choice also applies to expanded Home rows
  and Watchlist. Scroll down in a large name-sorted grid with an alphabet
  index to jump by letter.
- **Collections:** Select a cover, then a title. Some servers also group
  movies into collections in **Browse** with **All** and **Name** selected.
- **Playlists:** Open a video playlist and play a member. A playlist spanning
  libraries can appear in each one and still open in full playlist order.
  **Settings → Playback → Autoplay next playlist item** is separate from
  episode autoplay.
- **Folders:** In an Emby Mixed Content library, **Browse** shows movies
  and series together. **Folders** follows the server's hierarchy. On an
  indexed network share, use **Browse Files** to explore the actual directories.

### Customize a library

Set the order and visibility of [library tabs](navigation.md#library-tabs)
for the whole profile. To change just one library's **Recommended** rows
or **Collection covers**, choose that library:

- **Apple TV:** **Settings → Screens & Navigation → Libraries**. Select
  the library, not **Library Navigation**. Use **Reset Rows** to restore
  its recommendations. **Recommended Page** controls the Showcase preview
  independently of Home.
- **iPhone and iPad:** Choose **Edit library** in the library toolbar or
  its profile menu. You can also tap the library's name in **App navigation**
  or use **Settings → Sources → Edit library**, even without a shortcut.

Move or hide recommendations here. **Auto**, **Posters** and **Landscape**
change collection covers, not the titles inside. On Mac, **Settings →
Libraries** controls [card labels](appearance.md), not the row order.

## Driving it with Plozz

Preconditions: Use a [test profile](README.md#live-test-setup) with two
movie libraries and no active filters. Pick a movie unique to each and one
available in both.

Open each library's **Browse** tab. Check its own movie and copy of the
shared movie. In **All Libraries**, find both unique movies and one card
for the shared movie. Open that card and verify both sources are available.
Hiding a shortcut should leave both copies available. Restore the shortcut.

On Apple TV, iPhone or iPad, start with two libraries using poster-shaped
collection covers. Change one library's **Collection covers** to
**Landscape**. Open **Collections** in both. Only the first library's
covers should change. Open a collection and select a title well past the
first screen. Check that its details match the selected poster. Restore
the original cover choice.

The [mobile check](../../.github/skills/plozz-verification/mobile.md) compares
the saved choices, not the artwork. The [Apple TV check](../../.github/skills/plozz-verification/tv.md#focushost)
opens a later collection member with the remote. The [Mac check](../../.github/skills/plozz-verification/mac.md)
checks which libraries contribute copies and what happens when access changes,
not playback or hidden shortcuts.

```bash
tools/xcbuild.sh ios -scheme PlozziOSInteractionTests test \
  -only-testing:PlozziOSInteractionTests/SettingsInteractionTests/testSourcesCanEditLibraryCoversWithoutPinningTheLibrary
tools/xcbuild.sh tvos -scheme PlozzHomeFixtureTests test \
  -only-testing:PlozzHomeRemoteTests/LibraryHeldScrollTests/testNativeCollectionModeAndPagedMemberNavigation
tools/xcbuild.sh macos -scheme PlozzMac test \
  -only-testing:PlozzMacTests/MacCustomRowContentTests/testAllLibrariesMergesCopiesButKeepsSourceControlsIndependent
```

## Gotchas

- Hiding a shortcut, a Home row or a library tab doesn't revoke access.
  Home's library tiles follow navigation order but can still show a library
  with a hidden shortcut. Change the profile's source selection to exclude it.
- Tabs depend on the library and source. **Browse** stays available if
  every supported tab is hidden. Plex, Jellyfin and Emby support video
  playlists; music playlists and [Live TV](live-tv.md) are separate.
- Apple TV, iPhone and iPad remember sort and filter choices separately
  by profile, account, library and tab. Clear filters before assuming a
  library is empty.
  If a server is offline, **All Libraries** can still show other sources.
  Retry the missing source before treating a title as absent.
