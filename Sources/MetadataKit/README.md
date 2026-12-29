# MetadataKit

Artwork, metadata enrichment, and public discovery feeds. The user's own
server remains authoritative for its identities and curated metadata.
Configured app-level metadata keys ship with maintainer builds; a user's own
TMDB key is an optional override, not a prerequisite. No external provider is
load-bearing.

Fanart.tv is an on-demand fallback for movie and series logos, posters and
backgrounds, not a library scan. It uses a TMDB or IMDb movie ID or the show's
TVDB ID. Set `FANART_API_KEY` in `Config/Secrets.local.xcconfig` for the project.
An optional personal key in Metadata Providers supplements the project key
and is stored in the household Keychain. No key is sent to image hosts.

A series lookup uses the show's premiere year when available. It does not use a
season or episode's air year as the premiere year. For network shares, the series
name can carry that year in the folder or before the episode number in the filename;
an explicit provider ID takes precedence over a name-and-year lookup.
The share scanner rechecks existing filenames once after this naming change.
It keeps unrelated cached matches and their retry budgets. When a movie's parsed
identity changes or a series splits, only the affected online matches need to be
looked up again; local artwork and NFO metadata remain authoritative.
If episode titles or numbers change while a lookup is running, the catalog drops
the outdated result. A new TVDB title search uses the corrected episode evidence.

## Responsibility

- `RelatedTitlesLoader` — binds public recommendations to verified native
  copies in the current library scope. The platform shells share the same
  cache, lookup budget and cancellation policy; `FeatureHomeCore` re-exports
  the original type names. See [Related loading](../../docs/feature-home/detail-and-playback.md#related-loading).
- `ArtworkRouter` — the single front door for resolving external art.
  Classifies a `MediaItem` (anime / movie / tvShow / music), runs an
  ordered, content-type-specific fallback chain of providers, and memoizes
  the resolved URL in `MetadataDiskCache`.
- `ContentClassification` — turns a `MediaItem` into a routable
  `ContentType` using provider-supplied genre / external-id hints.
  Its upscaling selector preserves explicit choices and keeps Automatic's
  resolution limit while selecting the animation scaler for anime identities or animation genres/tags.
  An episode may use its exact, same-account series metadata. This is metadata
  classification, not visual analysis or reliable separation of drawn and CGI
  animation; Standard remains an explicit override. Format eligibility belongs
  to the playback engine, not the classifier.
- Provider conformers — each isolated behind a small `ArtworkProviding`
  surface and individually unit-testable:
  - **AniList** (GraphQL) — anime hero / poster / score.
  - **Kitsu** (JSON:API) — anime fallback.
  - **TVmaze** — western-TV per-episode stills + posters.
  - **TheTVDB** (`TVDBArtworkProvider` / `TVDBClient`) — bundled keyed tier
    for movie/TV posters + wide backdrops + ids/overview. Attribution required — see the app's
    Settings → Attributions & Licenses and the repo README.
  - **Wikidata / Wikipedia** — cross-domain image lookups, used as last-mile
    backstop and to resolve canonical ids.
  - **Music artwork** (`MusicArtworkProviders`) — Deezer artist
    `picture_xl` + Cover Art Archive / MusicBrainz album covers.
  - **TMDb** (`TMDbMetadataProvider`) — optional Tier-2 source for backdrops
    / posters / per-episode stills / logos, used only when configured. Within
    each language tier, wide heroes prefer HD originals before comparing votes.
- `MetadataDiskCache` — caches both resolved artwork URLs and provider misses.
  Cancelled lookups cannot record a miss or overwrite an existing URL with one.
  Lookups publish their answers in memory immediately. One writer batches
  changes for 250 ms from the first pending lookup, then saves the latest
  snapshot. Continuous browsing cannot restart the window. Ordinary `store`,
  clear and budget changes bypass the window and wait for a write attempt.
  Eviction continues while lookups arrive, but never removes a newer answer
  for the same key or applies a budget that is no longer in effect.
  A failed disk write does not undo in-memory budget eviction. The next flush
  or mutation retries the latest snapshot; there is no background retry loop.
  If the app exits before a lookup is saved, the next launch can refetch it.
- `MetadataHTTP` — internal lightweight `URLSession` transport for enrichment.
- `DetailMetadataResolver` — fills missing descriptions, cast, directors, writers, producers, composers, studios,
  genres and confirmed title facts after a provider's full detail response, using the same pipeline on
  tvOS and iOS/iPadOS. Cast and crew are separate gaps: an existing cast does not
  hide missing directors, and adding cast never erases server crew. Source
  changes and cancellation discard stale results. Household source preferences
  and the current TMDB credential still apply.
  TMDB credits use the movie, series, season or episode endpoint as appropriate;
  cast uses explicit billing order before deduplication and the upstream limit,
  retaining response order for ties or absent billing and placing guest stars last.
  Producer/executive-producer and composer gaps use the same scoped credits request
  and preserve server-supplied groups; general department credits are not promoted.
  The response retains scoped credits as matching evidence, including
  roles already supplied by the server. A unique name plus an overlapping role on
  that same title can join native and TMDB portraits through `creditIdentity`;
  ambiguous names and conflicting identities stay separate. This display-only
  link never replaces native person IDs, biography handles, or server role data.
  an episode never inherits a whole show's directing/writing credits. Exact
  external IDs take precedence and a failed ID lookup never falls back to a
  different title. A title-only match must agree on title and any supplied year.
  Season and episode cache keys remain distinct from the series and each other.
  Child detail queries promote only explicit series IDs for show-level providers,
  retaining season/episode numbers for scoped credits; an episode's own ID or
  title never stands in for an unidentified show.
  Before accepting fields or threading IDs, the pipeline rejects live or cached
  responses that contradict a known, well-formed external ID. Namespace aliases
  cannot override authoritative IDs; rejected matches fall through to the next
  source without contributing metadata. Cache keys include the complete known
  identity, so adding a stronger ID cannot reuse metadata resolved for an earlier,
  less-identified query, even when a provider returns no IDs with its fields.
  TMDB transport failures report provider health, rather than caching an outage
  or revoked credential as an authoritative absence of credits.
  Movie/series original language and series production status/catalog totals
  use the existing identity-checked TMDB detail response, with sourced-field
  provenance and gap-only merging. Discover requests the same fields. Unknown
  statuses and nonpositive totals remain absent; local episode counts, empty
  schedules and audio-selection heuristics are not evidence for these facts.
  Series facts never propagate to seasons/episodes or personal-video mode.
  Artwork, playable identity, file/stream facts and Common Sense are not filled
  by this resolver.
  Detail pages pass the effective UI/profile locale to text enrichment, including
  text refresh for external/discovery details. Existing feed text is a fallback,
  not authoritative server text. Known externally attributed share metadata is
  refreshed only in the detail presentation; shared catalog records remain unchanged.
  TMDB detail, episode, credits and matching requests carry that language;
  when a localized title search misses an English release alias, identity lookup
  retries the English search with the same exact-title/year checks. Detail text
  still comes from the requested-language endpoint.
  Provider-result keys and detail snapshots separate language variants. Query
  copies retain language when promoting series IDs or threading matched IDs.
  Online poster selection uses the profile language for tagged TMDb and TheTVDB
  artwork, including posters newly pinned for iOS downloads. TMDb uses base
  language tags; TheTVDB keeps its regional and script variants separate in
  both selection and cache. If no matching poster exists,
  neutral or provider fallback art remains available. This does not change library
  artwork preference, provider order, or textless hero selection.
  Providers without requested-language text support cannot fill descriptions,
  genres, titles or taglines for non-English requests; their artwork and other
  capabilities remain available. Once all applicable translated sources have been
  tried, unresolved text can fall back to English/original metadata. Server/NFO text is never
  translated or replaced. Child descriptions use scoped providers, not a series
  description returned by an unscoped adapter. The independent English-only
  `OverviewRouter` no longer races library-detail enrichment.
  Its keyless Wikipedia overview fallback now participates in the same
  ordered pipeline for movie/series gaps; Wikipedia artwork remains idle-only.
  Retained detail models update their language in place, discard late old-language
  work and refill gaps from native metadata, not previously enriched text.
  TheTVDB requests its catalog language IDs (including `pt` for Brazilian
  Portuguese and `zhtw` for Traditional Chinese) for detail text and admitted discovery
  candidates, with at most four translation requests in flight and a four-second
  translation budget that retains original feed text on timeout.
  Wikipedia follows the matched English article's language link,
  including Chinese/Serbian script variants, rather than searching for a different
  work or person. Person biographies preserve server priority and refresh external
  prose when the selected language changes; in-player biography caches separate languages.
  Home discovery requests, task identities and persisted hero selections retain
  the full language, including regional/script distinctions, so a language switch
  cannot reuse the previous language's discovery snapshot.
  This does not translate existing server metadata or shared share-scanner records.
  AniList and TVmaze retain their available original/English text. Selecting a language cannot guarantee
  translated descriptions when the server or external service has no such text.
- `HeroDiscoveryProviding` — separate candidate-feed seam for TMDB,
  AniList, TheTVDB, and TVmaze. It does not call Trakt.
- `HeroDiscoveryService` — bounded, coalesced public-feed reads, provider-level
  caching/backoff, and interleaved deduplication. Per-profile watch state and
  library ownership are applied afterward, never stored in the public-feed cache.
- `MetadataDiscoveryHTTPClient` — identifying User-Agent, explicit HTTP/decode
  failures, bounded request admission, and response-size checks for discovery.
- `TMDbDiscoveryProvider.title` — exact movie/show hydration using the same
  authenticated transport and mapping as discovery, without recency filtering.
  It verifies the returned identity and does not assert library availability.
- `TMDbMetadataProvider.episodeIdentity` — bounded exact episode and parent
  external-ID reads for tracker identity verification, using configured metadata
  access. Validates returned coordinates and parent ID, including season-zero
  specials. Returns reference-only metadata, never a playable library item.
  Disabled access and not-found are absence; transport, authorization and decoding
  failures remain errors. Callers must retain the server's IDs and ordering.

## Community skip markers

`CommunitySkipMarkerService` uses IntroDB (`introdb.app`) and TheIntroDB
[`GET /v4/media`](https://theintrodb.org/openapi.yaml), not the retired v3
endpoint. Server markers retain priority by segment kind on TV and mobile.
Lookups remain optional and cancellation prevents late publication.
Both databases use `MetadataHTTP`, which sends the identifying
`User-Agent: Plozz/1.0 (+https://github.com/thatcube/Plozz)` header.
Request-level tests cover that header on TheIntroDB movie and episode lookups.

Server markers remain authoritative per kind on every surface: the community
service only fills kinds the server did not report (IntroDB first, then
TheIntroDB for gaps). Community reports never extend, replace or union with a
server window. Both lists pass the same `SegmentPlausibility` coverage rules in
CoreModels, so a malformed server or community marker is absent before it can
offer a skip (no runtime share above half, nothing but an opening inside the
opening, no opening pinned to the final frame). Open ends resolve to the runtime
only for closing credits; any other open-ended record is dropped.

TheIntroDB prefers TVDB identity, then TMDB/IMDb when ordering is unspecified.
An episode's own TVDB ID is sent as `tvdb_episode_id`, never as the show's ID.
Series IDs and explicit episode ordering come from the owning provider.
Known TVDB orders always retain `mapping`, including with an episode ID, and
use TVDB or IMDb addressing, never TMDB. TMDB-numbered episodes require TMDB
addressing even when an episode ID is available. Without a compatible series
identifier, or with an explicitly unknown order, no request is sent. Missing
ordering retains the previous default behavior. IntroDB has no conversion
parameter, so known non-aired orders bypass it.

These constraints reflect the deployed v4 behavior, not just its published
contract. On 2026-10-17, Futurama (`tvdb_id=73871`, `imdb_id=tt0149460`,
`tmdb_id=615`), alternate S7E1 "Rebirth" (`tvdb_episode_id=1051911`), returned
another episode's intro without `mapping=alternate`, despite the episode ID.
TVDB and IMDb addressing with that mapping returned Rebirth's intro/credits;
TMDB addressing ignored the mapping. An episode ID is therefore only a hint,
not permission to change numbering systems or omit conversion.

Finite positive runtime is sent as `duration_ms` to select the nearest release
cluster; unknown runtime is omitted, not sent as the special zero-duration
group. The optional episode-name hint is omitted for TMDB addressing, where the
API ignores it. Movies never send TV-only parameters. Combined-episode files
do not use single-episode community markers. Empty/episode-list/version-list
responses yield no timestamps; open ends need a known runtime, and negative,
reversed or out-of-runtime segments are discarded.

TheIntroDB arrays represent separate intervals, not competing candidates to
collapse into one late window. IntroDB's explicit `post_credits` interval is
non-skippable: it can shorten or split that source's overlapping credits, never
extend them. Malformed or zero-start scene reports are ignored without losing
valid markers. A finite credits end alone does not establish a scene or permit
extending the range. Server-first, per-kind source precedence and optional
fallback requests remain unchanged; marker count is not a confidence score.

Real-media checks against Plex, Jellyfin, both community APIs, and decoded
ending frames found separate credits/scene windows in Iron Man, Deadpool and
The Avengers, and ordinary closing credits in Inception. They also found
misplaced server markers, shifted community timing, and a zero-start community
scene. These checks validate range-preserving behavior, not universal marker
accuracy or compatibility between different releases of a title.

## Discovery sources

The dedicated Discover destination uses `TMDbDiscoveryProvider.browse` when
Seerr is not configured. Search → Discover requests one catalog page per row,
with at most two initial rows loading concurrently and no per-title ranking calls.
Popular Movies favors releases from the last 180 days; Popular Series covers
shows that premiered in the last five years. The public series query requires
an episode in the last two weeks, so returning seasons compete with premieres.
Seerr's browse API supports the premiere window but not the episode window.
Both use TMDb popularity within those pools, with at least 70 movie votes or
50 series votes and a 6/10 average.
Older returning series can still appear in daily Trending. Upcoming covers the
next 90 days and does not require votes. News and talk shows stay searchable
but are omitted from these entertainment charts.

The public movie query uses release dates in the device region. For series,
one production from the region can enter the first six cards without displacing
the top five. This is a market relevance signal, not regional viewing data or a
restriction to the display language. Entries without posters and very low-vote
daily trends follow established candidates. Within each page, a known original
language different from the viewer's app language incurs a five-position penalty.
Japanese-language animation and unknown languages keep their catalog priority.
This changes Discover order only, not text-search results or audio selection.
Connected Seerr retains its own catalog settings, localization and request
status; its upcoming endpoint has no
upper date filter, so Plozz filters each returned page and stops on a page with
no eligible candidates rather than scanning ahead. No external charts are
scraped at runtime. Public candidates do not prove local playback access.
`DiscoveryBrowseKit.DiscoverRuntime` shares Home's live library-identity verification
before the page applies the mutually exclusive Available now / Not in your
library filters. Hide watched works with either. These profile-specific
results are never written to the public metadata cache.

Chart comparisons should use like-for-like categories: [JustWatch](https://www.justwatch.com/us/streaming-charts)
measures streaming interest in a market, [Netflix](https://www.netflix.com/tudum/top10)
reports weekly viewing on its own service, and [Rotten Tomatoes](https://www.rottentomatoes.com/browse/movies_at_home/)
separates at-home movies from theatrical releases. None is a universal quality
score. To compare changes, launch the tvOS focus host with `--discover-fixture
--embedded-discover` and `SIMCTL_CHILD_PLOZZ_LIVE_DISCOVER_APP` pointing to a
local, configured Plozz bundle. The fixture reports the actual first ten titles
in each row and time to the first visible card; set `-AppleLocale en_US` or
`en_DE` to compare markets without changing the display language.

Featured defaults to a two-calendar-year release window. Full dates use a rolling
cutoff; year-only metadata retains the boundary year rather than inventing a
release day. Undated titles do not qualify on popularity alone. This policy does
not filter Continue Watching, Watchlist, Recently Added, or Random library picks.

TMDB combines weekly movie/TV trends, recent popular movie/TV discovery, and
currently airing series in five requests. All-time top-rated and watchlist-based
recommendation feeds are not used. Older series qualify only with current airing
evidence: TMDB's next-seven-day feed, AniList's next episode, or TVmaze's
today/tomorrow season premieres. Their original release years remain unchanged.
AniList supplies seasonal/trending anime and is opt-in. TheTVDB supplies
current-year catalog browsing, with response dates checked against the same
release policy. No provider adds per-title detail requests to establish recency.

Discovery provenance is retained on `MediaItem.discoverySources`. Hero source
labels are a per-profile option, off by default.
General provider credits remain in Attributions & Licenses.
Per-source item links in `MediaItem.discoveryURLs` survive
deduplication independently of the title's single metadata-provenance entry.
iOS exposes those links through visible attribution badges; tvOS shows enabled
credits without adding a focus stop.
Keep credits and links when binding a result to a library copy or merging
duplicates. TVmaze data is CC BY-SA. See the providers' current terms before
changing their use:

- [TMDB API FAQ](https://developer.themoviedb.org/docs/faq)
- [AniList API terms](https://docs.anilist.co/guide/terms-of-use)
- [TheTVDB API licensing](https://thetvdb.com/api-information)
- [TVmaze API and licensing](https://www.tvmaze.com/api)

SIMKL Trending is not a discovery source. Older profile selections discard its
retired identifier without resetting other settings, and the discovery content
version invalidates previously cached hero pools. SIMKL watchlist and
watch-history integrations remain independent and unchanged.

When Seerr is configured, before publishing external hero titles,
`HeroMetadataEnricher` resolves missing
TMDB request identities through the same cached metadata pipeline as detail
pages. This requests only the identity field, with at most four concurrent
lookups, and never promotes an external title to a playable library item.
Already identified, owned, unsupported, and personal-media items skip this work.

## Invariants

- **Single-image logo selection.** TMDB logos include SVG-origin artwork through
  the CDN's PNG rendition at the existing `w500` size. Language and rating choose
  one logo in a single pass over the usual images response; there is no extra
  endpoint, candidate-image download, SVG renderer, or contrast-analysis pass.
  Better-ranked originals can improve dark-background legibility, but metadata
  ranking does not guarantee contrast. Server artwork and configured source
  priority remain authoritative. TMDB logos prefer the active app language
  (including profile overrides), then untagged artwork and English; ratings break
  ties. Logos tagged with unrelated languages are rejected so the remaining
  providers or the hero's text title can supply the fallback. Regional language
  tags use the image API's language code. Logo URL and presentation caches include that language, so
  switching languages cannot reuse a previously selected English logo. Older
  language-unrestricted logo selections are not reused. This
  versions only logo keys, not posters/backdrops, and never translates or
  replaces server titles, taglines, or synopses.
- **Portrait hero artwork is opt-in.** Compact mobile heroes prefer a
  language-neutral portrait, then a language-neutral landscape, then usable
  fallback artwork. TMDB and TheTVDB rank the image lists already returned by
  their usual hero request; there is no OCR, additional endpoint, or image-download
  fan-out. Neutral-language metadata is evidence, not a guarantee of textless
  pixels. Providers without this metadata retain their existing hero lookup.
  Hero-specific URL cache keys leave ordinary posters and landscape heroes
  unchanged. Live provider preferences, library-first settings, series identity,
  and the separate overlaid hero logo remain in force.
  Dedicated server square backgrounds take precedence on compact Home and detail
  heroes under Recommended or Library artwork preferences. They are not poster
  substitutes; an explicit online preference still uses this portrait lookup first.
- **Landscape title artwork is a separate capability.** Artwork-only landscape
  cards may request `landscapeCardURL` when native title art is absent. TMDB
  selects language-tagged backdrops from its existing images response, preferring
  the requested language, then English, then vote order. Untagged backgrounds
  are not title-art candidates. Language metadata is a signal, not OCR.
  Unsupported providers return no title-art result; ordinary hero ranking and
  logos are unchanged. Cache keys isolate this role and language, and live
  provider enablement/order still apply. Logo-composited cards request clean
  backgrounds instead, avoiding an intentional second title over this artwork.
- **No required user subscription or user-supplied key.** App credentials and
  keyless endpoints coexist; missing credentials disable only their provider.
- **No UI imports.** Provider and composition logic stay outside the shells.
- **Failures stay explicit.** Existing enrichment is best-effort. Discovery
  adapters throw; their coordinator logs a source failure and retains cached
  results rather than treating a timeout as an authoritative empty catalog.
- **Bounded work.** Discovery consumers have a 15-second response budget.
  Shared loads expire after 20 seconds without renewing when another consumer
  joins; late completions cannot overwrite replacement work. Retired
  work still occupies admission until it actually returns.
- **Cached aggressively.** Resolved URLs persist across launches in
  `MetadataDiskCache`; decoded bytes are cached by `CoreUI`'s
  `ArtworkImageCache`.
- **Policy-aware caches.** Feed keys include the release-window policy.
  `HeroConfigurationKey.discoveryContentVersion` retires pre-policy Featured
  seeds and candidate pools, so an offline fallback cannot restore the old
  all-time feed after upgrading.

## Where to look first

- `ArtworkRouter.swift` — content classification + fallback chains.
- `MetadataProviderConfig.swift` — how the optional TMDb tier is wired.
- `ContentClassification.swift` — the anime / movie / tvShow / music
  decision.
- `docs/METADATA_ARCHITECTURE.md` — the full architectural story.
