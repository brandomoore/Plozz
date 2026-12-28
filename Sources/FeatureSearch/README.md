# FeatureSearch

The federated search view: one search box that queries every active
provider (including Jellyfin, Plex, and Silo) in parallel, deduplicates results, and
ranks them with a shared policy.

## Responsibility

- `SearchView` + `SearchViewModel` — focusable tvOS search UI with
  debounced input, per-section results, and `LoadState`-driven
  loading/empty/failure rendering.
- `SearchSection` — mixed Top Results plus type filters for movies, shows,
  episodes, cast and crew, music, and other supported items. Searching a studio
  such as Pixar returns its credited movies directly in Top Results and Movies,
  even when the studio name isn't in the title. Credits come from the viewer's
  enabled libraries, not from discovery. Studio matches use the same per-account
  result limit as movie-name searches.
  Requestable discovery titles retain their own availability and detail route.
  Search and Discover show “Not in your library” for unowned titles without
  Seerr. With Seerr connected, only the request plus or pending clock appears
  on the poster. “More Seasons” remains a separate cue for partially available shows.
- Search automatically includes enabled music libraries on Apple TV and in
  iPhone/iPad builds with [Music](../FeatureMusic/README.md) enabled.
  Music ranks exact names and titles first, including an album or song title
  with its artist in either order, then prefixes, whole phrases, substrings,
  and related results such as songs from a matching album.
  In mixed Top Results, Music gets its own row. It leads when its best title
  match is stronger than the best video match; otherwise it follows the first
  video row. Single-column layouts preview up to three music hits. The Music
  filter follows Movies and TV Shows and shows all returned music matches.
  Music cards restore protected artwork through the result's own account at
  display time. Albums use the same artwork preference and fallback as album detail.
  Music-only results show the full list directly. Songs start
  the audio player; artists, albums and playlists open on the Search stack.
  Plex, Jellyfin and Emby support audio playlist search; Subsonic/Navidrome
  `search3` returns artists, albums and songs only.
- `SearchDeduplicator` — collapses items that appear on multiple servers
  / accounts (same title + year + content type → one card with merged
  ids) so the federated view never shows obvious duplicates.
- `LibrarySearchQuery` — ranks literal titles before normalized and original
  titles, leading and weaker word matches. For broad searches, movie and series
  word matches precede episode hits. An exact multiword episode title can still
  lead partial title matches; equally strong movie or series matches win the tie.
  A trailing year also searches the
  title stem without discarding the literal query (such as *Blade Runner 2049*).
  For a single word like `Avatar`, library movies and shows matching the whole
  title or the complete first word precede request-only namesakes. A partial
  word or later mention gets no such preference. Multiword and year-specific
  queries keep exact matches first. Library ties keep provider order.
  Seerr can use the popularity already returned with
  a result to break a tie between two equally matching movies or two equally
  matching series. It cannot move a weaker match ahead of a stronger match,
  displace an unscored slot, or turn a trending title into a search hit.
  No LLM, extra popularity lookup, or personal play-count signal is involved.

For display, `spiderman` matches *Spider-Man* as a whole title, *Spider-Man 2*
as a leading phrase, and *Japanese Spiderman* as a later word. Searching the
full show name still puts it first even when it's only available to request.
Internal hyphens, slashes and middle dots between letters can be omitted.
A single compact word can also match complete leading words (*Iron Man*, not
*Iron Mankind*). These comparisons do not change voice actions or merge identity.

Dictated Search shows results rather than starting playback. Separate foreground
App Intents play an exact library title or its trailer, or add/remove a title
from the active viewer's **Plozz** watchlist (not the Apple TV app's watchlist).
Remakes and distinct source copies prompt for a choice; a partial title alone
never starts playback or changes membership. These actions do not request
missing media or expose write actions through public links.

With the 27.3 SDK the app also declares Apple's video actions for movie and
show entities. Each entity identifies a particular viewer, server user, and
library copy. Name lookup and playback both recheck current provider access;
saved entities don't authorize playback or watchlist writes after a profile
switch. The watchlist confirmation names Plozz's list. Plozz doesn't donate
the household catalog or signed artwork URLs to Spotlight.

On iPhone/iPad, closing a Siri-launched player returns to the title’s detail
page without replaying the request. Closing that page returns to the previous tab.
**Review Missing Seasons** takes the show name as text, resolves exact series
matches after profile admission, and opens the existing season picker.
It never submits a Seerr request on its own.
Natural-language custom tools are subject to Apple's Siri AI Developer
Preview availability. tvOS does not expose that preview API.

**27.3 beta 2 limitation:** Apple's [video playback use-case group](https://developer.apple.com/documentation/appintents/app-schema-domain-video)
also requires an `IntentValueQuery` accepting `MediaIntents.VideoSearch`.
In SDK build `27C5035i`, that input lacks the conformance required by
`IntentValueQuery` on both iOS and tvOS. Entity name/ID queries and the
older `PlayVideoIntent` are available; they do not substitute for that system
catalog query. Recheck the public SDK before claiming full Siri AI support.

## Invariants

- Searching a person's name shows credited titles first, then people with round
  portraits. **Cast & Crew** shows just the people and opens the existing person
  page. A library person needs a matching credit in an enabled library; matching
  a character's name alone does not count. Results depend on the provider's credit
  metadata. For a complete multiword name, playable results stay first. Seerr can
  append titles the person is known for, but requestable titles that only mention
  the name stay in the media filters rather than displacing the filmography or
  portrait. **Cast & Crew** sits next to **Top Results** for a full-name match.
  Matching the final word of a multiword name (`Chalamet`, not `Chalam`)
  puts playable credits before catalog credits and incidental title mentions.
  An exact movie or series title still comes first. Given-name matches alone
  retain normal title ranking. Shares use stored credits without starting a scan.
  Search uses Seerr only when already permitted and does not contact a separate
  online people directory.
- A full-name search prefers the first matching library in account order, not
  the fastest response. Refreshes retain the visible person's route when possible.
  Confirmed person IDs (including
  Plex role aliases) join across responses. Without a shared person ID, an exact
  name plus two distinct, matching TMDb film or series credits can link sources.
  Credits from enabled libraries still count when their titles fall outside the
  displayed result limit. A name-only Plex credit stays on the title rather than
  producing a second person row without a working filmography.
  Conflicting person IDs and ambiguous matches stay separate; namesakes show a
  credited title when available. Search-opened pages query matched native handles
  and identified external credits, never a popularity-ranked lookup by name.
- In **Cast & Crew**, exact names come first. Among partial matches, Search uses
  the order from the already-authorized discovery response when available, then
  the number of distinct identified credits, keeping provider order for ties.
  On iPhone and iPad, people appear in a single list with round portraits,
  initials for missing artwork, and separators aligned to the names. The iPad
  movie and show results keep their grid.
- iPhone/iPad mix requestable titles into Top Results, Movies and TV Shows;
  they do not show a separate Not in Your Library filter. Posters stay in full
  color. Requestable titles have a filled plus inset 2 pt from the poster's top
  and trailing edges at standard density. VoiceOver announces “Available to request.” Compact
  posters are 56 × 84 pt at standard density, with a 14 pt circular corner
  (half the 24 pt badge diameter plus its 2 pt inset). The whole row still opens detail.
  An existing request replaces the plus with a clock in the same slot. Both
  use the standard poster card's symbols and artwork gradient. Neither icon is repeated
  beside the type/year; VoiceOver announces “Requested” for the clock.
  The compact unwatched flag is 24 pt at standard density.
  Series and season posters use the standard top-trailing unwatched-count badge
  instead of a watch mark when counts are enabled and positive. It follows the
  profile's attached/floating style; VoiceOver reads the count on the row.
  Individual episodes keep their season/episode code in the metadata. Progress
  stays at the bottom of the poster.
- Apple TV keeps the native search field and keyboard above Discover when the
  query is empty. Typing replaces the feed with results; clearing restores it
  without replacing the search field. Result types share one horizontal row of
  tags above the cards. The row scrolls with focus and fades overflow at its
  leading edge, inside the results pane rather than behind the keyboard.
  Entering the row from the keyboard or a result card lands on the active filter.
  Left and Right then change filters; leaving the row keeps the selection.
  A short press of the Siri Remote's Siri button invokes tvOS in-app dictation
  where supported. Submitting a title opens this same Search page at Top
  Results and leaves video playback; canceling dictation does neither. tvOS
  handles the microphone and supplies text, not audio. The app waits for an
  authorized profile and respects the available navigation destinations.
  Episode cards label the series and show the season/episode code and episode
  title, respecting spoiler settings.
- **Browsing belongs to empty Search.** Discover is on by default for eligible
  adult profiles regardless of Seerr configuration or old tab visibility. The
  opt-out lives in **Settings → Screens & Navigation → Search** and syncs with
  the profile's content preferences when settings sync is enabled.
  Eligible profiles retain Discover's
  feeds and filters; Search doesn't open a second top-level page. Clearing the
  query returns to browsing. A nonempty query with no matches never shows
  unrelated recommendations.
  The browse filter sits beside the first feed heading on Apple TV and in the
  top-trailing Search actions on mobile. Focusing the mobile field replaces
  the browse filter with Cancel; clearing text while editing does not restore
  the filter until editing ends. It does not reserve a separate row.
  When Jellyfin is among the active accounts, Trending can show its first four
  verified cards before the rest of page one. Filters and badges use the same
  ownership checks as the full page. **Not in your library** excludes matches
  verified in the viewer's enabled libraries. It replaces **Available now**;
  either choice can be combined with **Hide watched**. Leaving during that lookup does not advance
  pagination. Returning to a mounted Search retains its loaded rails while
  library matches refresh; ownership is not persisted as a shortcut.
- **Publish one ranked list per search on TV and mobile.** Libraries, studio credits and permitted
  discovery run concurrently. Search stays loading until it can rank their
  combined matches; a slow source can delay the first cards, but cannot reorder
  them after they appear. On-device title and studio lookups skip the network
  debounce. Native Mac opts into progressive results, so a completed local
  account can appear while remote libraries or discovery are pending.
  Season availability badges can update in place without moving cards.
  A same-query refresh keeps the previous list unless access is revoked; stale
  responses cannot replace a newer query.
- **Provider-agnostic.** Search calls go through `MediaProvider`; nothing
  here imports a specific provider.
- **Federated across active accounts.** Fans out over the active
  `[ResolvedAccount]` set from `AppState`, the same way `FeatureHome`
  does.
- **No matches are not an error.** When a library search finishes with no
  matches, Apple TV, iPhone and iPad show the same sad mascot and message
  (`CoreUI.PlozzEmptyStateView`). Idle, loading and failure stay distinct.
- **Compiles without UI.** `SearchPolicy` and `SearchDeduplicator` are
  plain Swift, Linux-portable, and unit-tested in
  `Tests/FeatureSearchCoreTests`.

## Candidate retrieval

Plex uses typed search hubs when supported. Even a short page can contain
episodes and incidental matches but omit the film. For terms of three or more
characters with no whole movie/show title, or competing movie and series
prefixes in the hubs, Search checks a bounded library title page. An exact
title still wins; for equally strong leading titles on that page, films keep
their Plex title order ahead of series. Crowded and legacy feeds retain
separate movie/show lookup budgets. A restricted search excludes
unattributed Plex hits. Jellyfin and Emby retain their ordinary single search
for short pages; on a saturated page, type-scoped requests can recover films
and series without dropping the selected library's `ParentId`. Silo keeps its
library-fair merge order among equally strong candidates.

For a query such as `Time (2021)`, Search tries the literal input first. Each
library and Seerr can make one additional lookup for `Time` if the literal title
and requested edition are both missing. Only exact title or original-title
matches with the requested year are added. Finding `Blade Runner 2049` on the
first request therefore does not trigger a second search for `Blade Runner`.

For a single compact word with no whole movie/show or person hit from any
source, Search can recover an indexed spelling such as `iron man` even when
the server returned weaker results. It checks up to three missing spaces and
256 index records, skips ambiguous or disabled-library spellings, and retries
only that account. The provider must return the whole title again; the index
alone never produces a card. Search keeps the original hits and sends no
library-derived term to discovery. Without an indexed spelling, a title absent
from the provider's page can still be missed.

Server-side search engines are optional candidate sources, not a requirement.
The [Jellyfin Meilisearch plugin](https://github.com/arnesacnussem/jellyfin-plugin-meilisearch)
runs on the server and requires a compatible Jellyfin version and Meilisearch
instance. Plozz continues to use Jellyfin's authenticated item search, not a
direct connection to that index. Plozz orders the combined library and discovery
results regardless of which search engine an individual server uses.

### Misspellings

Only when **all literal results are empty** does the shared Apple TV/iPhone/iPad/Mac
search try a spelling correction. Even a provider's alias or metadata hit keeps
its place; typo results are never mixed into a successful search. The fallback
accepts one inserted, missing, substituted or transposed letter in one word of
at least six letters. Its first two letters and all other words must match.
Years, numbers, short titles and sequel markers are not spelling guesses.

On a miss, Search can consult the current profile's on-device movie/series
membership index. Mac supplies already-loaded, visible Home titles to the
same lookup instead of scanning the catalog. The spelling lookup is built lazily off the main actor per
snapshot; it checks at most 256 records across three length buckets, restricted
to one account and its enabled libraries. Ambiguous indexed spellings are not
retried. If no indexed title is known, the device spelling dictionary may
suggest a word in the current language. Seerr uses only the device dictionary:
private library names are never sent to discovery or to another account.

A suggestion is not a result. Each eligible source gets at most one corrected
search through its usual scoped provider, and only an exact corrected display
or original title is admitted. Show at most three movie/series results total;
never add franchise neighbors just because they appeared on that second page.
No spell service, catalog crawl, or persistent search history is involved. A
cold index, an unknown proper name or a more distant typo can still return no
results. The spelling of the user's query is never changed in the field.

On December 4, 2026, [Apple TV's US Top Results for `beatlejuice`](https://tv.apple.com/us/collection/top-results/uts.col.search.TR?searchTerm=beatlejuice)
listed the sequel, original film and animated series first, then broadened to
other titles. [`Hallowen II`](https://tv.apple.com/us/collection/top-results/uts.col.search.TR?searchTerm=Hallowen+II)
returned two *Halloween II* films first. These are storefront observations, not
Apple's ranking rules. Plozz adopts the recovery, not the related-title expansion.
In [TVmaze's show-only search](https://api.tvmaze.com/search/shows?q=severacne),
`severacne` returned only *Severance* (2022), while `hallwoeen` returned ten
shows led by *Halloween Wars*. That is a useful TV comparison, not a way to
judge whether a movie should rank first in a mixed catalog.
In the frozen US-English discovery replay, the 12-query challenge improved from
8 to 11 top-three hits; the separate three typo controls landed first, and the
three no-match controls returned nothing. The 24 title/year queries retained
22 first-place and 24 top-three hits. This measures relevance, not network latency.

### Local catalog retrieval

Share searches use partial SQLite indexes over the existing catalog: exact
and leading-title candidates get the budget before a literal substring scan.
Typing doesn't schedule a share scan. IPTV VOD similarly uses its existing
per-library title index. These native indexes use SQLite's NOCASE, not full
multilingual tokenization; the shared Swift ranker orders candidates it
actually receives. This is not a full-text index of every remote server.

In a synthetic 100k-file Share catalog, warm host SQLite query p95 for `Time`
dropped from 10.85 ms to 0.38 ms while retaining both exact titles. The two
indexes cost 5.25 MiB and increased median initial insert time from 0.73 s to
0.95 s. This isolates candidate SQL, not device, artwork, hydration or
keystroke-to-visible latency.

## Measuring title relevance

Use the [public reference collector](../../tools/search-relevance.py) to freeze
the first TMDB multi-search page for 24 fixed title/year queries, including an
ordinary bare-title page for year-qualified queries. A separate 12-query
challenge set covers incomplete, misspelled and original-language titles.
Additional typo and no-match controls check recovery and unrelated suggestions.
A separate 12-query compact-title set pins the intended movie or series ID.
In the December 2026 replay, six of those titles were on the first public
page. All six ranked in the top three after compact matching, up from three;
the six absent titles remained absent without a private library index.
This is TMDB data, not an authenticated Seerr library or an Apple TV storefront. Use only a developer
credential intended for the official TMDB API; the collector takes no library
or search-history input. Keep the generated JSON outside Git.

1. With `TMDB_BEARER_TOKEN` set, run `python3 tools/search-relevance.py capture .build/search-corpus.json`.
2. Set `TEST_RUNNER_PLOZZ_SEARCH_REFERENCE="$PWD/.build/search-corpus.json"` for
   an Xcode run of `SeerServiceTests/SearchRelevanceReferenceTests`. The test
   replays those pages through Seerr decoding and the production Search coordinator
   without a network connection. Use a US-English simulator for the English spelling
   controls; the device dictionary may vary by OS. Recapture older snapshots that
   lack the pages for a proposed spelling. Without the opt-in variable it skips.
3. Run `python3 tools/search-relevance.py report <xcodebuild.out> .build/search-corpus.json`.
   Compare the same snapshot with native order, popularity alone, text alone,
   year lookup alone, popularity ties alone, and the combination. Top-one and
   top-three are per-query hits (any predeclared acceptable work); individual
   target positions are emitted as well, so one remake cannot hide another.
   Record candidate misses separately from ranking misses. A small judged
   sample is not a general accuracy estimate.

### Music search measurements

For a controlled size comparison, use the same artist, song, album and
title-plus-artist queries at both sizes. Check the active server inventory
after the run, not just the number of records inserted. Include broad prefixes
and a no-match control, and match songs and albums by artist as well as title.

On a tvOS simulator against loopback Navidrome 0.65.0, 30 artists and 24 recent
chart releases (each searched with and without the artist) ranked first in
all three runs at both sizes. Including eight broad/control queries per run,
median/p95 time from search start to ranked results was 6/10 ms at 250 tracks
and 47/279 ms at one million. The large catalog used generated metadata for
the extra rows and Navidrome's own search index. These are single-server
measurements without typing debounce, UI rendering or artwork. Federated
search on TV and mobile also waits for the slowest participating account.

## Diagnostic submissions

The shared search model records each active account's library-search outcome in
`CoreModels/SearchDiagnosticJournal` while Share Crash Reports is enabled.
Results, empty responses, failures and cancellation remain distinct even when
another account supplies results. Source ordinals and report-local search aliases
correlate concurrent requests without exporting account IDs. Silo adds numeric
library-filtering and cursor-page evidence; other providers retain their shared
outcome and available HTTP/decode evidence, without invented library counts.
This does not change search results or send automatic failure events.

Manual submissions include the latest 32 completed source attempts and up to 32
active attempts, independently of the short general-performance ring. Each source
retains its last eight requests/pages, total request/page counts, and up to four
HTTP, transport and decoding failures each. The in-memory history is cleared on
opt-out or app restart; completed entries expire after 48 hours. Enable reporting
before reproducing and submit before restarting. No search text, media titles,
server addresses, profile names, credentials or cursor values are collected.

Refreshing the same normalized query keeps its loaded cards visible until the
response arrives, preserving native context menus and focus during background
identity updates. A different query still shows loading; an empty or failed
refresh replaces the previous results with the corresponding explicit state.

## Where to look first

The mobile presentation lives in `AppShelliOS/PlozziOSSearchView.swift`. Its input
uses a flat theme-aware capsule at rest, crossfading to native Liquid Glass
as Discover scrolls, while focused, or with a nonempty query on iOS 26 and later. Both background
layers stay mounted so editing never replaces the text field. Reduce Transparency
and older systems retain the flat surface; Reduce Motion skips the crossfade.
The results scroll view fills the page. Its content starts below the field, so
filters and results can scroll behind the individual glass controls without
being clipped at the field's lower edge. On iOS 26 and later, the navigation
bar supplies the system's soft scroll edge. Compact Search places its controls
in the empty bar's space, without adding a separate blur, mask, or gradient
behind the status bar. Earlier systems keep the compact navigation bar hidden.
The resting input reuses `settingsGroupSurface` with a capsule shape, including
its gradient-aware wash, theme borders/shadows, and Reduce Transparency fallback.
Compact widths use a single list of artwork-and-text rows. Regular iPad widths
use larger thumbnails and text, with columns adapting to the space left by the
sidebar. Search thumbnails size watch markers in proportion to the artwork, not
the minimum for full poster cards. Title, kind/year or episode identity distinguish same-name
matches. Selecting a result type dismisses the keyboard without clearing the
query. Discover-only matches carry an availability cue even in mixed results.
Search results use a standard navigation push rather than an artwork zoom, so
interactive Back does not scale the Search page into an inset background.
Discover's title, profile and filter scroll with its feeds. The text, icon and
capsule move together until the field reaches the top, then stay pinned.
On focus, the profile, title, filter and browse content fade in place. The same
field rises and narrows while the circular Cancel appears at its trailing edge.
Empty focused Search shows Recently Searched instead of Discover. The recents
heading, Clear button, and rows travel with the field and fade in as Discover
finishes fading out. If the field is already pinned, they appear without sliding.
Reduce Motion shows the new layout immediately. Only opening a result records it:
the last 20 title and person selections stay on this device, newest first, with
namesakes kept distinct. When a requested movie or show appears in the library,
opening it keeps one recent row with the playable destination. Previously saved
duplicates also collapse on read when their catalog IDs agree.
History is private to the profile and shown only for
the matching server users and library/discovery permissions. Clear removes the
profile's history and leaves the field focused. Cancel clears the query and dismisses the
keyboard without resetting Discover's vertical position or its horizontal
rails. More keeps its native Back control above the scrolling page heading.
Theme text colors keep it legible in light, dark, and black appearances. The native
Settings navigation entry displays the active profile avatar. Search keeps a
local avatar only when that navigation entry is not visible, including compact
layouts where Settings is under More.

Opening Search leaves the keyboard dismissed. Tapping the field or reselecting
the Search tab opens the keyboard without clearing the query.
Tapping the content below the header dismisses the keyboard without clearing the
query or consuming result/retry actions; scrolling results dismisses it
interactively. The full input capsule takes focus, and its clear button keeps
editing available.

- `SearchViewModel.swift` — the debounced fan-out / merge loop.
- `SearchDeduplicator.swift` + `SearchPolicy.swift` — the pure logic
  pieces (test these without a simulator).
