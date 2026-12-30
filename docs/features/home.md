# Home

Pick up where you left off or find something new. Each [Plozz profile](profiles.md)
can follow its servers' suggestions or build its own Home from several libraries.
The layout follows the profile through [iCloud Sync](sync-and-recovery.md).

## Sub-features

- `home-browse` Open a title, browse a whole row, jump into a [library](libraries.md) or tune a [live channel](live-tv.md).
- `home-hero` Choose what gets featured, how often it changes and whether trailers play automatically.
- `home-showcase` On Apple TV, preview the highlighted title with or without a featured carousel above the rows.
- `home-presets` Follow the server's Home layout or start with shared rows across libraries.
- `home-arrange` Add, move, hide and restore rows. Mix rows from different servers in any order.
- `home-custom` Build a row from libraries, collections, video playlists, recommendations or shared feeds like Watchlist.
- `home-lists` Add a list from MDBList and choose whether to include titles outside your libraries.
- `home-upcoming` Give movies, premieres and new episodes their own release rows.
- `home-rotation` Shuffle rows daily, pin favorites in place or rotate the sources within one row.
- `home-cards` Rename a row, change its layout and choose [labels](appearance.md) and [artwork](artwork-and-logos.md).
- `home-watched` Hide watched titles in Recently Added independently of Hero and Discovery.

## How to get to it (user POV)

### Find something to watch

Open **Home** from [navigation](navigation.md). Browse featured titles in
the **Hero**, play an available title or save it to your [Watchlist](watchlist.md).
Below it, resume from [Continue Watching](continue-watching.md), open a
card for [details](movie-and-show-details.md), pick a **Libraries** tile
or select a channel in **Live TV**.

To see more than the preview, choose **See all** at the end of a row on
Apple TV or select the heading with a chevron on iPhone, iPad or Mac.
Not every row expands. **Upcoming** opens the full release calendar.
Sorting or filtering an expanded custom row doesn't rewrite its saved rules.

### Edit Home

- **Apple TV:** Open **Settings → Customize Home**. Select a row to change
  it. In **Edit**, press Select to pick up a row, move it and press Select
  to drop it. Hold Select for **Remove from Home**. Below the rows,
  **Home settings** includes **Hero**, **Row style**, **Card labels** and **Filtering**.
- **iPhone and iPad:** Choose **Edit Home** from the Home profile menu or
  Settings. Tap a preview to edit it, drag to move it or tap minus to hide
  it. **Undo** restores the last removal. For just one row, touch and hold
  its heading on Home and choose **Edit**, even if there's no chevron.
- **Mac:** On Home, choose **View → Edit Home**, right-click the background
  or use the profile menu. **Settings → Edit Home → Customize Home** opens
  the same editor. Click a row to edit it. Drag its handle or focus the
  handle and press **Option-Up/Down**. **Command-Z** undoes a hide.

On iPhone, iPad and Mac, **Add row → Hero** restores a hidden Hero.
Choose **Done** to return to browsing.

### Choose featured titles and previews

The optional **Hero** stays at the top. Select it in the editor or use
**Home options → Customize hero** on iPhone and iPad. Choose Discovery,
Continue Watching, Recently Added, Random from Library, Watchlist or selected
Collections. Set how many items appear, how often they advance and which
ratings to show. For trailer sources and Home autoplay, open **Settings →
Trailers & theme music**.

On Apple TV, **Row style** is independent of Hero. Choose **Classic** for
scrolling rows or **Showcase** for a large preview that follows focus.
With Showcase on and Hero off, you can add a **Discovery row** instead.

### Arrange and build rows

Find **Row preset** in **Customize Home** on Apple TV or **Home options**
on mobile and Mac. New profiles start with **Match server**. It follows
supported server layouts, combining common rows but keeping each server's
recommendations. **Combined rows** starts with cross-library rows even on
one server. Moving or hiding rows switches to **Custom**. Confirming a new
preset replaces the arrangement, not your saved row names or layouts.

- **Add row → Existing row** (**Available rows** on Mac): Bring back a
  hidden row or add one from a particular library or server. Select a row
  to rename it or choose **Posters**, **Landscape** or **Featured** where
  offered. Continue Watching has its own artwork and **Include Next Up** controls.
- **Add row → Custom row:** Pick a source. Use **Sources** to add more
  or change their order. Preview the result, then add it to Home.
  For example, combine a collection and a video playlist, filter to unwatched
  movies and keep **Source order** to interleave them, or sort the whole row.
  Choose **Upcoming** alone to give movies, series premieres, season
  premieres or other episodes their own rows.
- **Custom row → MDBList:** Paste a public list link without signing in, or connect an
  account for your own and liked lists. Choose **In my libraries** to
  limit results to matches, or **All titles** when allowed.

**Rotate daily** shows one source per day within a custom row. **Shuffle
rows** changes the order of whole rows. To keep favorites in place, use
**Shuffle rows → Pin rows** on Apple TV, **Home options → Pinned rows** on
iPhone and iPad, or **Pin** in the Mac row menu.

To hide watched titles in **Recently Added** but keep them in Hero, use
**Filtering** on Apple TV or **Home options** on mobile and Mac. Shows
with unfinished episodes can still appear.

## Driving it with Plozz

Preconditions: Use a [test profile](README.md#live-test-setup) with populated
Continue Watching and Watchlist rows, in that order. Note the preset and
Hero setting. Turn off shuffle.

Move **Watchlist** above **Continue Watching**. Check Home, then reopen
the editor. Both should show Watchlist above Continue Watching, with Hero
unchanged.

For a custom row, choose two sources with different unwatched movies and
a known watched movie. Filter to unwatched movies. Check both sources appear
and the watched movie doesn't, including after reopening Home. Remove the
row and confirm the movies are still in their libraries. Restore the
original order, preset and shuffle setting.

The [touch check](../../.github/skills/plozz-verification/mobile.md) checks
row order after reopening the editor. The [Apple TV check](../../.github/skills/plozz-verification/tv.md#focushost)
checks a saved sort and filter after relaunch. Neither checks live content.

```bash
tools/xcbuild.sh ios -scheme PlozziOSInteractionTests test \
  -only-testing:PlozziOSInteractionTests/SettingsInteractionTests/testHomeRowNativeDragReordersAndPersists
tools/xcbuild.sh tvos -scheme PlozzHomeFixtureTests test \
  -only-testing:PlozzHomeRemoteTests/SettingsWorkspaceRemoteTests/testSavedRowSortAndFilterUseNativeMenusAndSurviveRelaunch
```

## Gotchas

- The editor shows your saved order, even when Home shuffles daily.
  Dismissing an empty message still lets future titles appear. Removing a
  row hides it without deleting the source or changing library access.
- Renaming Watchlist also changes its navigation label and page title.
  Other row names don't rename libraries on the server.
- A collection or playlist stays tied to the server user who selected it.
  If it disappears after switching users, check the active profile's sources.
- Kids profiles can't use Discovery. A Discovery or MDBList card isn't
  proof of a playable copy. Open details to check availability or
  [request a missing title](seerr-requests.md).
