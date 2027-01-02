# Home

Each [Plozz profile](profiles.md) can follow its servers' suggestions or build
its own Home. Choose how to browse the page, which rows appear and what goes
in each one. Two rows can draw from the same library but show different
titles in different layouts. The arrangement follows the profile through
[iCloud Sync](sync-and-recovery.md).

## Sub-features

- `home-browse` Open a title, jump into a [library](libraries.md) or tune a [live channel](live-tv.md).
- `home-refresh` See new arrivals on return without waiting for unrelated rows.
- `home-actions` Act on a single title without editing the row.
- `home-see-all` Browse past a row's preview, sort or filter the full row and return to your place on Home.
- `home-hero` Choose what gets featured, how often it changes and whether trailers play automatically.
- `home-showcase` On Apple TV, browse Classic rows or see a large Showcase preview as you move between cards.
- `home-presets` Follow the profile's sources automatically or start with just the shared rows.
- `home-arrange` Add, move, hide and restore rows. Mix rows from different servers in any order.
- `home-custom` Build a row from libraries, collections, video playlists, recommendations or shared feeds like Watchlist.
- `home-query` Preview a mix of sources, filter by media and watch status, and save the order titles appear in.
- `home-lists` Follow a list from [MDBList](mdblist.md) and choose whether to include titles outside your libraries.
- `home-upcoming` Give movies, premieres and new episodes their own release rows.
- `home-rotation` Shuffle rows daily, pin favorites in place or rotate the sources within one row.
- `home-cards` Give each row a name and a look: portrait posters, landscape artwork or large Featured cards.
- `home-watched` Hide watched titles in Recently Added independently of Hero and Discovery.

## How to get to it (user POV)

### Find something to watch

Open **Home** from [navigation](navigation.md). Browse featured titles in
the **Hero**, play an available title or save it to your [Watchlist](watchlist.md).
Below it, resume from [Continue Watching](continue-watching.md), open a
card for [details](movie-and-show-details.md), pick a **Libraries** tile
or select a channel in **Live TV**.

Hold Select on Apple TV, touch and hold on mobile or right-click on Mac
for a card’s menu. Depending on the source and title, change its
[watched status](watch-history.md), save it, refresh metadata or
[drop a show](upcoming.md#hide-a-title-or-drop-a-show).

**Refresh Metadata** reads the current Plex, Jellyfin, Emby or Silo record
without changing the server. Replace a poster on the server without changing
its URL, then refresh and check the new image. Network shares read a local
index, so use a share scan instead.

### Check for new arrivals

On Apple TV, iPhone and iPad, leave Home and add a title to a source
that feeds **Recently Added**. Bring the app back. Previously loaded cards
remain usable while the row heading shows a refresh indicator. The new
title should appear without leaving Home again, even if another row is
still loading. If a source is unavailable, open the warning beside the
retained cards for details and retry.

For [network shares](network-shares.md), wait for the scan to find the
change. Pause navigation and stop any trailer; the row should update
without a second scan. An unchanged scan shouldn't disturb your place.

Switch between two populated profiles with different libraries and custom
rows. Only the destination's previews should appear. Navigate while they
refresh. A returning server can replace a preview without moving focus;
a confirmed empty row or lost access must clear its cards. Switch away
before the last row finishes, then switch back. Withdrawn previews must
stay gone, but a title confirmed by another accessible source should remain.
If **See all** is open on a cached Recently Added row, check that withdrawn
titles disappear there too, even while the full list is still loading.

### See all titles in a row

On Apple TV, move past the last card and choose **See all**. On iPhone,
iPad or Mac, select the row heading when it has a chevron. This opens
**that row**, not [Library → Browse](libraries.md#browse-within-a-library).
For example, a row mixing two playlists still shows just their titles.
Scroll for more, or sort and filter the whole row without changing its
saved rules. On Apple TV, **Grid** or **List** carries over from Browse.
Back from a title returns to the row, then Back returns to Home.

- **Apple TV, iPhone and iPad:** A media row expands when there's more
  to browse, not just because it fills the screen. **Recently Added** and
  **Watchlist** preview up to 20 distinct titles. Exactly 20 isn't enough:
  a 21st title must qualify. A duplicate or a watched title hidden from
  Recently Added doesn't count. Custom rows also preview up to 20. They
  can expand with fewer cards if a source still has another page to load.
- **Continue Watching:** The shared row shows the full available queue
  by default, so you can keep scrolling across it without **See all**.
- **Mac:** With 11 or more loaded titles, even a complete media row such
  as Continue Watching gets a chevron. This doesn't shorten the row.
  A custom row can also expand with fewer cards.

**Watchlist** opens your [saved titles](watchlist.md), not a new list.
On Apple TV, iPhone and iPad, it uses the Watchlist page's sort and filters.
[Upcoming](upcoming.md) opens the release calendar even with just one release.
**Libraries** and **Live TV** take you directly to a library or channel.

### Edit Home

- **Apple TV:** Open **Settings → Customize Home**. Select a row to change
  it. In **Edit**, press Select to pick up a row, move it and press Select
  to drop it. Hold Select for **Remove from Home**. Below the rows,
  **Home settings** includes **Hero**, **Row style**, **Card labels** and **Filtering**.
- **iPhone and iPad:** Choose **Edit Home** from the Home profile menu or
  Settings. Home shrinks into previews that wiggle like widgets you can
  rearrange. The fixed Hero stays still. Tap a preview to edit it, hold
  and drag to move it, or tap minus to hide it. **Undo** restores the last
  removal. Reduce Motion stops the wiggle. For just one row, touch and hold
  its heading on Home and choose **Edit**, even if there's no chevron.
- **Mac:** On Home, choose **View → Edit Home**, right-click the background
  or use the profile menu. **Settings → Edit Home → Customize Home** opens
  the same in-place editor. Hover to highlight a preview, click to edit it
  or drag its handle to lift and move the row. With the handle focused,
  press **Option-Up/Down** to move it. **Command-Z** undoes a hide.

On iPhone, iPad and Mac, **Add row → Hero** restores a hidden Hero.
Choose **Done** to return to browsing.

### Choose how Home looks on Apple TV

**Customize Home → Home settings → Row style** changes how you browse the
whole page, not the layout of one row.

- **Classic:** Scroll through rows of cards. Use the artwork and labels to
  pick a title, then open it for the full description.
- **Showcase:** Move across a row. The large backdrop and title information
  above it follow the highlighted card, so you can compare titles without
  opening each one. Choose which ratings to show under **Row style**.

Either style works with or without the **Hero**. With Showcase on and Hero
off, you can add a **Discovery row** instead.

### Choose featured titles

The optional **Hero** stays at the top. Select it in the editor or use
**Home options → Customize hero** on iPhone and iPad. Choose Discovery,
Continue Watching, Recently Added, Random from Library, Watchlist or selected
Collections. Set how many items appear, how often they advance and which
ratings to show. For trailer sources and Home autoplay, see
[Trailers & theme music](trailers-and-theme-music.md).

### Choose a starting layout

Find **Row preset** in **Customize Home** on Apple TV or **Home options**
on mobile and Mac. New profiles start with **Match server**. It adapts
as you add or remove sources from that profile.

- **One media server:** Plozz follows the supported rows in the server's
  order. Plex supplies its promoted rows, not another Plex app's sidebar
  pins. Jellyfin uses the server user's web Home settings. Emby and Silo
  use their Home sections when available.
- **Several sources:** No server takes priority. Shared rows such as
  **Continue Watching** and **Recently Added** can include titles from
  all of them. Each server can still contribute its own recommendations
  and library-specific rows below them.
- **One SMB share:** There's no server Home to copy. Plozz uses its own
  **Continue Watching** and **Watchlist**, plus **Recently Added** for
  each indexed video library as titles become available. With both Plex
  and SMB, you get the shared rows, Plex's own rows and the share's
  library rows.

**Combined rows** starts with just the shared rows, even with one server.
Both presets put **Libraries** last when shown. Moving or hiding rows
switches to **Custom** and stops automatic rearrangement. Renaming a row
doesn't. Choose **Match server** again to resume. Confirming a new preset
replaces the arrangement, not your saved row names or card layouts.

### Arrange rows

**Add row → Existing row** (**Available rows** on Mac) brings back a
hidden row or adds one from a particular library or server. **Shuffle
rows** changes the order of whole rows daily. To keep favorites in place, use
**Shuffle rows → Pin rows** on Apple TV, **Home options → Pinned rows** on
iPhone and iPad, or **Pin** in the Mac row menu.

To hide watched titles in **Recently Added** but keep them in Hero, use
**Filtering** on Apple TV or **Home options** on mobile and Mac. Shows
with unfinished episodes can still appear.

### Build a custom row

In the editor, choose **Add row → Custom row**. On Mac, click **Choose
Sources…** to open the picker. For example, build a row that puts the
shortest unwatched movies from a collection and a video playlist first:

1. Pick the collection and add the playlist under **Sources**. Put them in
   the order you want. You can also use video libraries, server recommendations,
   Watchlist, Continue Watching, Recently Added or
   [lists from MDBList](mdblist.md#add-a-list-to-home).
2. Choose **Combined** to mix titles from both. **Source order** alternates
   between sources while keeping each one's order. **Rotate daily** shows
   one source per day instead. Previewing the next source doesn't advance
   the rotation.
3. Filter to movies and **Unwatched**, then sort by runtime, shortest first.
   You can also show in-progress titles or sort by name, date added or
   release date. A sort applies to the whole row, not just the first cards.
4. Give the row a name, choose its layout and check the preview. Choose
   **Add to Home** on Apple TV, the checkmark on iPhone or iPad, or **Save**
   on Mac. The expanded grid starts with the same sort and filters.

Choose **Upcoming** as the only source to make a release row. Under
**Include**, choose movies, series premieres, season premieres or other
episodes. Make separate rows for different releases without changing the
full calendar. Each row shows the next matching event per title, not
every date. [Upcoming](upcoming.md#home-or-the-full-calendar) explains
when a show moves between this row and Continue Watching.

### Style one row

Select a row in the editor. Changing **Layout** keeps its sources and
filters. Built-in rows that offer **Default** can return to their original
look. [Continue Watching](continue-watching.md) has its own artwork and
**Include Next Up** controls.

| Layout | What you see |
| --- | --- |
| **Posters** | Portrait covers, with room for more titles across the row. |
| **Landscape** | Wide images. Turn **Logo** on to overlay a movie or show wordmark. Episode stills stay unchanged. |
| **Featured** | Larger cards with the title or logo and information on the artwork. |

Apple TV **Showcase** offers Posters and Landscape. It shows a saved
Featured row as posters because the page already has a large preview.
Switch back to **Classic** and the Featured cards return. For captions and
image preferences, see [Appearance](appearance.md) and [Artwork & Logos](artwork-and-logos.md).

## Driving it with Plozz

Preconditions: Use a [test profile](README.md#live-test-setup) with populated
Continue Watching and Watchlist rows, in that order. Note the preset and
Hero setting and turn off shuffle. Use a disposable profile if changing presets.

On a fresh profile with one indexed SMB share, check **Match server** is
selected. Find a newly indexed movie in its library's **Recently Added**
row. Add a media server with a recognizable recommendation. Expect the
library row, the recommendation and a new shared **Recently Added** row.
Choose **Combined rows**: only the shared row should remain of those three.
Switch back to restore the source rows.

Move **Watchlist** above **Continue Watching**. Check Home, then reopen
the editor. Both should show Watchlist above Continue Watching, with Hero
unchanged. On touch devices, dragging should move the preview without
opening its settings. Hide a row and undo: it should return to its slot.

On Apple TV, iPhone or iPad, start with exactly 20 distinct titles in a
test Watchlist. Expect no **See all** or chevron. Save one more. Home
should still show 20 cards. Open the row, clear any filters and find the
title missing from the preview. Remove the extra save and check that the
shortcut disappears. On Mac, compare a Watchlist of 10 with one of 11:
the chevron should appear at 11 even though all 11 cards are on Home.

Combine two playlists with more than 20 distinct unwatched movies between
them and one known watched movie. Filter to unwatched movies and sort by
runtime, shortest first. Open the row and check both playlists contribute
titles, but the watched movie is absent. Reverse the sort: the longest
movie should now come first, even if it wasn't in the preview. Reopen the
row from Home: the shortest should be first again.

On Apple TV, set that row to **Featured** in Classic. Switch to Showcase
and move between two posters. The large preview should follow each title
without opening details. Return to Classic: expect the same titles in the
same order, back on Featured cards. Remove the row and confirm the movies
are still in their libraries. Restore the original settings.

The [touch checks](../../.github/skills/plozz-verification/mobile.md) cover
changing presets, reopening the editor and opening a server row from its
heading. They don't connect a live SMB share.
The [Apple TV check](../../.github/skills/plozz-verification/tv.md#focushost)
checks a saved sort and filter after relaunch. The TV host checks Featured
card sizing and selection in Showcase, not the live preview's content.

```bash
tools/xcbuild.sh ios -scheme PlozziOSInteractionTests test \
  -only-testing:PlozziOSInteractionTests/SettingsInteractionTests/testHomeRowPresetsRequireConfirmationAndKeepRowsEditable \
  -only-testing:PlozziOSInteractionTests/SettingsInteractionTests/testHomeRowNativeDragReordersAndPersists \
  -only-testing:PlozziOSInteractionTests/ContinueWatchingDetailsInteractionTests/testServerFilmsHeaderWithHeroRemainsNavigableAcrossRepeatedPushes
tools/xcbuild.sh tvos -scheme PlozzHomeFixtureTests test \
  -only-testing:PlozzHomeRemoteTests/SettingsWorkspaceRemoteTests/testSavedRowSortAndFilterUseNativeMenusAndSurviveRelaunch
tools/xcbuild.sh tvos -scheme PlozzFocusTests test \
  -only-testing:PlozzFocusTests/HomeRowArrangementHostedTests/testShowcaseAdaptsFeaturedRowsWithoutChangingClassicOrSavedStyle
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
