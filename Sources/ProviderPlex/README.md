# ProviderPlex

Plex implementation of `CoreModels.MediaProvider`, co-equal with Jellyfin.
It participates alongside the other
[supported sources](../../.github/CONTRIBUTING.md#supported-sources).

## Responsibility

- `PlexProvider` — the `MediaProvider` conformer (libraries / hubs,
  continue-watching, latest, seasons/episodes, search, watched state,
  playback info / direct-play / transcode, progress reporting).
  Tag browsing checks freeform `Tag` entries on paged section listings
  without stream enrichment. `Label` and `Genre` are separate metadata;
  sections that omit `Tag` cannot supply tag matches.
- `PlexClient` — low-level Plex API wrapper built on the shared
  `CoreNetworking.HTTPClient`. Centralises Plex's quirky required headers
  (`X-Plex-Token`, `X-Plex-Client-Identifier`, product/version, …).
- `PlexAuthClient` + `PlexPinFlow` — Plex **Link** "show a code, poll for
  completion" OAuth-PIN flow, plus the Home-user activation path that lets
  a Plozz profile map onto a Plex Home user (with optional PIN gate).
- `PlexConnectionResolver` + `PlexConnectionSelector` — pick the best
  reachable server connection from `plex.tv` (LAN vs WAN vs relayed),
  prioritising local & direct over relayed. On a confirmed cellular-only iOS
  path, the resolver tries remote addresses, then unknown hosts, then LAN
  addresses. Mixed, VPN, and unknown paths keep LAN-first ordering.
- `PlexDeviceProfile` — the client identity sent to Plex.tv and media servers.
  Defaults report the runtime device family, friendly device name, OS version,
  and app bundle version. Both native Mac and the iPad app running on Mac
  report Mac and macOS, not a CPU architecture. The per-install client identifier
  stays stable; playback capabilities remain separate from this identity.
- `PlexDTOs` — Plex JSON shapes, mapped into `CoreModels` at the seam.

## Invariants

- Search uses local PMS movie, show and episode hubs, including show directories.
  When those hubs are unavailable it uses the native mixed search page. A
  sparse hub response with missing or competing titles can recover movies and
  shows from a single bounded `/library/all` title page. Candidates must match
  the title or original title at a word boundary from the start; a title-page
  duplicate keeps its richer native hub record. Crowded and legacy sources
  use separate type-specific title pages. All
  lanes enforce explicit section exclusions before the shared ranker cuts the
  candidate page; a mixed result without section provenance is not eligible
  under exclusions.
  A title can return cast names without tag IDs. They remain display credits;
  only role tags that can open a native filmography become Search person rows.

- When the index has no verified copy, Discover checks the active Plex
  viewer's library in batches of titles. A title hit only identifies a candidate
  rating key: the live local record must still match the catalog ID, media kind
  and library visibility before the binoculars disappear or Available now includes it.

- On-demand episode subtitle search keeps Plex's item-specific ranking, excluding
  release names that identify another series or episode. When that leaves no
  results, it retries with the series title and accepts only releases identifying
  the requested series, season, and episode. A release can omit a series title's
  apostrophe without counting as a different show. Manual and automatic search share
  this path; the download key still belongs to the original episode.

- HTTP sharing defaults off. Library sections and the
  stream-enriched browse helper explicitly opt in at their request definitions.
  Item/batch metadata, watched, rating, progress/timeline and transcode-session
  GET operations remain independent. An older response still in flight cannot
  stand in for a later write or session action, even when their URLs match. Metadata also authorizes
  queued resets and must observe newer playback independently of pending reads.
  Address retry is unchanged.
- Manually verified alternate addresses supplement, rather than replace, Plex's
  advertised local/remote/relay candidates. Discovery refresh retains the manual
  set, and removed aliases cannot be resurrected by a last-reachable seed.
  Public `/identity` validation carries no token; subsequent server probes and
  API calls restrict redirects to the approved origin. Playback resolution asks
  the existing Plex resolver for the current route. Address edits preserve
  discovered candidates separately from manual aliases and retire superseded
  probe sweeps before they can authenticate to a removed alias.
  Playback locators strip the matching source base's encoded proxy prefix and
  resolve relative to the newly selected base, preserving encoded media-path bytes.
- **No UI imports.** Pure logic + DTOs.
- **Tokens never logged.** `X-Plex-Token` flows through `CoreNetworking`
  redaction; PIN values are never persisted (see `PlexPinFlow`).
- Resized library artwork preserves the source path's query (including
  composite dimensions) and replaces any old token before nesting the source
  URL in the photo transcoder request. Absolute artwork URLs remain untouched.
- **All errors become `AppError`.**
- Lenient scalar decoders check key presence before trying alternate types.
  Sparse stream records must not construct decoding errors for absent optional
  fields; present values retain the existing conversion order and metadata.
- **Co-equal with `ProviderJellyfin`.** Any new `MediaProvider` capability
  must ship for Plex whenever it ships for Jellyfin (and vice versa).
- Home-user identity changes happen **in-memory only** — Plozz never
  rewrites the stored admin account's token; per-user tokens live in a
  short-lived override map.
- An empty Home user's library access is not an expired login. After a server
  rejects section discovery, a successful Plex cloud resources response that
  omits that server confirms an empty video/music library inventory for this user.
  A present grant, rejected cloud credential, malformed response, network failure,
  or cancellation is never converted to an empty result. Resource-token lookup
  reads the server grant directly, without requiring advertised connection URLs
  or probing servers just to resolve credentials.
  Browsing providers receive a live cloud-credential reader fenced to their
  account and effective credential revision. Sharing verification uses that
  Home-user token, never the server-scoped token, and rechecks identity after
  the cloud response before publishing an empty inventory.

## Studio search

The local server advertises `studio` as a string filter. Search the section's
`/studio` facet with `type=1` and its **begins with** operator (query item
`studio<`); `studio*` is not a supported filter. Use the facet's literal
`title`, not its encoded `key`, with the **is** operator (`studio=` as the
query item name) on the section's `/all` endpoint. A suggestion requires an
actual movie from the signed-in user's server session with that exact credit
and section. Both routes use `X-Plex-Container-Start` and
`X-Plex-Container-Size` headers. A mismatched movie is never displayed or
counted toward further pages.

## Related card batches

Related card reads support `LibraryItemBatchProviding` through the server's
multi-rating-key metadata endpoint. Batches retain native titles, artwork, GUIDs
and watch state, remain bounded to 50 distinct native numeric keys, and reject
duplicate or unrequested responses. Global Discover IDs never enter this path;
the shared loader retains individual/search recovery for unavailable copies.

## Cinema Trailers

`cinemaPreviews` creates an authenticated [PMS play queue](https://developer.plex.tv/pms/)
for the exact library item. It sends `extrasPrefixCount` even at zero (pre-roll
only) and never retries a possibly delivered POST on a different address. Only
clips preceding the requested movie are eligible. The selected row
can itself be a trailer; its queue ID is not a library rating key. A missing or
different first feature yields no clips.

Local trailers and custom clips need their own rating key and a playable
`/library/parts/…` resource. Both modes also accept Plex Pass trailers with
a canonical library key and verified IVA video parts. For `iva://` records
Plozz requests a server transcode by rating key. It never uses the IVA part
path for direct playback, scrubbing or download. If PMS
cannot transcode the clip, playback moves on. For an attached trailer, Plozz
prefers a local file and knows the movie from its extras endpoint.

Preview playback rechecks clip identity and part eligibility against fresh
metadata. In a server queue, an explicit `parentRatingKey` or
library `parentKey` can identify an advertised movie if the current viewer can
read it. Titles, artwork and the requested feature are never substitutes for
a missing parent for a library extra.

For theatrical and Blu-ray promotions, PMS can supply a signed HTTPS MP4
GUID instead. Plozz checks the IVA host, path, query and asset ID against
every rendition and the queued asset, then plays the fresh URL without PMS
headers. Only the asset ID goes into trailer history. An unambiguous TMDB
title and year match can identify the advertised movie, not a playable copy.
An unidentified promotion has no movie actions. A TMDB ID alone is not a
Plex Watchlist binding.

## Extra resume fallback

Plex can accept short progress writes without retaining an offset, including for
trailers and special features. Explicit extras use `LocalMediaWatchStore` as a
device-local fallback, scoped by Plozz profile, account, server and effective Plex
Home user. Both shells capture that viewer context when resolving the provider;
token refresh does not change the durable identity. Movies and ordinary episodes
remain server-managed, including Plex's short-progress cutoff.

Item, extra/trailer lists and playback requests apply the fallback. Timestamped
resume and played writes preserve ordering across provider reconstruction;
start-over clears the local offset and completion marks the extra itself watched.
Newer server progress still wins. Server-report failures remain errors even when
local persistence succeeds. Extras never propagate inherited parent identities
or tracker scrobbles; trailers remain excluded from Continue Watching. This does
not synchronize extra progress to other devices.

## Live TV tuning

Plex DVR tuning uses the lineup's native channel `id`, never its display number
(`vcn`). Channels without display numbers remain playable. Native IDs are
validated as a single path component; invalid IDs do not fall back to another
channel or tuner.

Tune responses may wrap `MediaGrabOperation` in `MediaSubscription`.
Playback parsing follows that envelope but excludes its `Timeline` and
`AlsoAiring` guide metadata: those records must not select a stream or change
the owned session's cleanup identity.

Live TV uses the native HLS player. Only known, native-compatible source codecs
enable Plex's `directPlay` flag; MPEG-2, incompatible audio, and unknown codec
metadata request H.264/AAC compatibility conversion. The decision and start
requests share that profile and viewer identity. Compatible H.264/HEVC channels
retain direct playback.

Failed tune requests use the consent-gated playback diagnostics sink under
`plexLiveTune`. Evidence retains HTTP status, numeric Plex failure status,
response format, and bounded transport error codes, never server messages,
channel identifiers, URLs, credentials, or response bodies. Cancellation and
successful tunes do not emit failure events. Existing owned-session cleanup
and no-speculative-retry behavior remain unchanged.

## Format badges

Detail and version badges preserve the same source's Dolby Vision compatibility
and HDR10+ hints together. A base compatibility ID of 1 does not downgrade
confirmed HDR10+ to HDR10. HLG/SDR/none compatibility remains authoritative;
profile 8 alone and false DoVi flags do not establish an HDR10 base layer.
Selected audio profile/title hints use the shared normalization, including
E-AC-3 JOC, without changing playback negotiation or adding metadata requests.

## Playback chapters

Playback detail requests opt into `includeChapters=1` and carry the server's
item-level chapter starts, titles, and optional images in `PlaybackRequest`.
Millisecond offsets become seconds; missing and invalid starts are omitted.
Ordinary browsing requests do not add this chapter query.

## Playback completion

Plex timeline reporting records completed plays. A subsequent watched-state
convergence write first reads the same user's current item metadata: an already
watched movie or episode with no resume point needs no additional scrobble.
This prevents one playback from becoming two server plays. An unfinished
rewatch still permits an explicit watched action, and container actions retain
Plex's season/series cascade. Failed or unrelated metadata reads fail the write
rather than guessing. This is state convergence, not a distributed exactly-once
guarantee against independent clients changing the same item concurrently.

## Episode identity and order

Full item metadata requests include GUIDs and preferences. The series'
`Preferences.Setting` entry named `episodeOrdering` supplies the explicit
TVDB aired/DVD/absolute or TMDB aired numbering system. Unrecognized values
stay unknown, and an absent/inherited order is not guessed from the library
agent or title. Episode `Guid` TVDB IDs remain episode IDs, separate from
the parent's TVDB identity; community markers can pin that exact episode.
Preference retrieval follows
[PlexAPI's advanced-settings contract](https://github.com/pushingkarmaorg/python-plexapi/blob/master/plexapi/mixins/advanced_settings.py);
Plex's [metadata-provider schema](https://developer.plex.tv/pms/) documents
the `SeasonType` identifiers.

## Home recommendations

`homeHubs` reads `/hubs/promoted` for the current user's Home-promoted rows,
scoped to the requested library. It does not substitute the full
`/hubs/sections/{id}` recommendation menu for Home. The shared arranger may
enumerate that menu as optional rows; promotion eligibility and legacy
eligibility stay separate from the row's title and stable hub identifier.
Subject-driven rows (similar titles and people) retain a family/slot identity
when the suggested movie or person changes; ordinary genre/collection IDs remain
server-authored. The shared library key scopes both forms to their account.
Explicit row choices can include person or sparse shelves that legacy Home
excluded. The library Recommended view retains `libraryHubs` behavior.
An explicitly added library Recently Added row follows the library's native
Recently Added hub, including its paging key. In TV libraries this preserves
Plex's choice of episode, season or show rather than sorting shows by `addedAt`.
For movies, a one-item-per-hub index locates that key without downloading stream details
for unrelated recommendations. If the small index omits the row or its key,
retry the original stream-enriched menu and honor its keyed or inline result.
For a complete sorted or filtered row, pin the validated key to one traversal.
The shared pager can then overlap native shelf pages when Plex returns a total,
using the server's raw offsets even if filtering removes items. Without a total,
it follows continuations serially. A keyless shelf must start at zero and cover
its reported total before it can serve as a complete inventory, even if Plex
omits `more`. Count raw records, not just locally visible videos. Ordinary
source-order previews do not fetch the full shelf.
Home continues to use the canonical Continue Watching feed rather than
duplicating a resume/on-deck hub inside each library.

Match server retains each promoted row's sanitized native shelf key separately
from its stable row identity. If the content response omits that row or truncates
its inline items, Home loads that exact shelf rather than substituting the full
recommendation menu. Older rows without a shelf key get one shared retry per
library; unrecoverable rows report an error without discarding successful siblings.
Surviving shelves match their saved keys before positional recommendation slots,
so an omitted sibling cannot shift another shelf into two rows. Unmatched slots
can still adopt genuinely new recommendation subjects.
Explicitly empty shelves remain empty. Key-only promotions have a stable identity
derived from the credential-free key, never the translated display title.
Persisted keys are revalidated before use, and recovery keeps the active viewer's
credentials and library filtering. Browse continuation verifies preview anchors
before falling back to a saved shelf, so a rotating recommendation cannot silently
open an unrelated subject.
Fresh server-row content also carries its sanitized continuation beside its
items. Curated hubs issue a new `curatedHubSeed` on each promoted-hub request;
See all pages use the preview's seed directly rather than rediscovering the hub
or using the older layout-discovery key. Recovered rows carry the exact recovery
key. Legacy previews without a captured key retain the anchor-checked fallback.

Home and library Continue Watching share the same endpoint selection: items hub,
plain hub, then legacy on-deck only after an initial unsupported, invalid-response,
or decode failure. An empty successful hub is authoritative. Authentication,
rate-limit, cancellation, transport, and failures after a decoded page do not
switch feeds or publish partial results. A returned card keeps even a brief
offset; it does not need additional evidence that the viewer finished a prior
episode. Home still applies its video and hidden-library filtering.

Exhaustive feed pagination detects repeated server items using namespaced
`ratingKey` and metadata `key` aliases. A global Plex GUID is only a fallback
when both local identifiers are absent: copies or editions in different
libraries can legitimately share it. Size, total, offset, and forward-progress
validation remain strict.
Failed reads also record the failing endpoint category and paging invariant for
the shared Details sheet. These opt-in diagnostics preserve error/fallback
behavior and never export item identities or response bodies.

## Hero artwork

Library cards use the item's `thumb` first. If absent, `Image.coverPoster` supplies
the poster and `Image.snapshot` supplies an episode's still before the show poster fallback.
In Plex “Other Videos,” Browse and Recommended use landscape cards with the video's
own thumbnail (or typed `snapshot`). Recently Added also gives these videos wide
slots, without changing movie posters beside them or making selection start playback.
These videos are not matched to catalog posters by title. A section can report
`movie` for both personal videos and catalog movies; its display name is not used.
Plex's selected `Image` entry with type `backgroundSquare` is retained as
`.squareHero`, separately from posters, logos, and landscape backgrounds.
Compact iPhone Home and detail heroes prefer it under Recommended or Library
artwork preferences; an explicit Metadata providers preference still wins.
Relative paths use the existing server-authenticated artwork route, while
Discover paths remain on Discover. Missing square art retains the existing
fallback, and landscape heroes and poster cards are unchanged.

## Continue Watching artwork

Persisted artwork first matches the connection resolver's live in-memory origins.
Only unmatched URLs load historical origins from preferences, avoiding a
preferences read for each poster and cast credit during cached Home restoration.
Historical origins remain server-scoped and live, including reverse-proxy paths;
reauthentication still uses the current provider's credentials and route.

The existing parent-series metadata batches (at most 50 referenced series per
request) provide both recency and artwork context. Episodes retain their own
playable IDs, external IDs, resume positions, and watched state; the parent fills
missing series posters, backdrops, `clearLogo` URLs and `Series*` external IDs.
Existing feed artwork wins.
This adds no requests and also works when the parent has no last-viewed date.
Unrequested or non-series records are rejected, and a failed parent lookup keeps
the original feed available.

## Collections

Movie Browse follows the server's library collection policy and per-collection
overrides automatically under All + Name sorting. Its existing section query
sends `includeCollections=1`; Plex supplies the mixed rows and authoritative
total, without a client membership scan or a second global collection listing.
Grouped Browse omits both `includeElements=Stream` and
`includeOptionalElements=Stream`: some servers return HTTP 200 with collection
cards silently removed and a reduced total even for optional enrichment, while
their members remain hidden. This can reduce stream-derived badges on the mixed
grid; detail and playback still fetch full item metadata. Series pages omit
per-file streams too: shows have no video file, and some servers reject the
enriched query, forcing a second request during Home startup. Background identity
scans request GUIDs without per-file streams. Individual movie and episode
pages in Browse retain stream enrichment.
For grouped Browse, A-Z targets resolve against the actual paged mixed result
on demand, not the movie-only `firstCharacter` facet. Ordinary paging does not
enumerate the library; a late-letter jump can read multiple cancellable pages.

`libraries()` returns actual server sections only. Collection discovery is an
option inside a movie/TV library, exposed by `.libraryCollections` and
`MediaProvider.collections(in:page:)`. It pages the dedicated
`/library/sections/{sectionID}/collections` endpoint with the selected sort.
Discovery deliberately omits `includeElements=Stream`: Plex documents
`includeElements` as an element whitelist, not a request for additional streams.
Nonempty envelopes with missing metadata are failures, not empty libraries.

Previously persisted `plex:collections:<sectionID>` IDs still route to scoped
discovery, but new library lists never synthesize these shortcuts. Legacy
`MediaLibrary` Codable fields remain readable while navigation migrates caches.

Collection membership
uses `MediaProvider.collectionMembers(of:page:)`, backed by paged
`/library/collections/{ratingKey}/children`, with no type or sort override. That same
endpoint serves static and smart collections and preserves their server order.
Do not substitute `/library/metadata/{ratingKey}/children`: a populated smart
collection can return HTTP 200 with `size: 0`, `totalSize: 0`, and no `Metadata`
through that alias. This was reproduced with a real Dolby Vision smart collection;
its collection endpoint returned all 588 members across six bounded pages.
Ordinary show/season children continue to use the metadata namespace.
Membership requests use `includeOptionalElements=Stream`, never the
`includeElements=Stream` whitelist, so optional stream enrichment does not
filter out membership records. Discovery and
membership both reject nonempty envelopes with missing metadata rather than
presenting them as empty collections. Genuine empty collections and exhausted
pages remain valid.
Series/season members missing episode aggregates receive exact metadata in
batches of at most 50 IDs, using the same authenticated client. Only watch state
is applied; membership order, artwork and identity remain from the collection
response. Complementary aggregate fields retain the collection's known counts;
unresolved or invalid totals fail the page rather than publishing guessed watch
state. Complete aggregates skip member hydration. Failed or missing metadata
also fails the page rather than publishing a false unwatched state.

For series cards, the provider shares a short-lived Season 0 ID index from
`/library/all?type=3&season.index=0` across rows. Current viewer leaf counts
come from batched season metadata, never one request per poster. Only valid
regular-episode totals replace the series count, progress and watched state.
Season cards and specials-only shows use their own totals. Discover IDs are
not local library keys and never participate in these lookups.
Series and mixed libraries filter Unwatched and In Progress locally before
pagination. Unwatched uses corrected series totals, while In Progress also
checks episode resume positions.

Both platforms browse members in the existing vertical library grid, fetching
bounded pages on demand rather than loading a whole collection before first paint.
Failures remain separate from empty results and expose retry.

Protocol references: [Plex's official API and response customization](https://developer.plex.tv/pms/)
documents the dedicated collection endpoint and `MediaContainer.Metadata` JSON
envelope. python-plexapi uses the alternative `/all?type=18` discovery query:
[`LibrarySection.collections` / `search`](https://github.com/pushingkarmaorg/python-plexapi/blob/master/plexapi/library.py),
[`SEARCHTYPES`](https://github.com/pushingkarmaorg/python-plexapi/blob/master/plexapi/utils.py),
and [`Collection._items`](https://github.com/pushingkarmaorg/python-plexapi/blob/master/plexapi/collection.py)
uses the server-issued collection key's children path for static and smart membership.

Tests: `PlexCollectionBrowsingTests` and shared `CollectionDetailBrowsingTests`.

## Family guidance

The server's item metadata supplies only the Common Sense age/score and short
summary. Full reviews and content topics use
`https://metadata.provider.plex.tv/library/metadata/{globalPlexID}/commonsensemedia`,
not the Discover/watchlist host. This follows
[`CommonSenseMedia._reload` in Python PlexAPI](https://github.com/pushingkarmaorg/python-plexapi/blob/8a9ade7f364582cabb6d5bc200994fddb2113d48/plexapi/media.py#L1393-L1403).

Requests use the active Plex Home user's account-level cloud credential, never
an owner fallback for a mapped Home user. Authorization failures, Plex Pass
restrictions, and missing guidance remain distinct; Retry makes a fresh request
using the current profile's credential. Only same-origin redirects are allowed.
If an unprotected Home user's cloud credential is missing, Retry repairs only
that credential through an authenticated Home-user switch. It does not resolve
or rotate the library's server token, change its credential revision, or rebuild
the detail page. Startup also repairs incomplete cached identities: a failed
server-token lookup retains the same user's working server credential without
discarding the newly authenticated cloud token. Both credential halves are
cleared when leaving that Home identity, even when only the cloud half exists.
Superseded profile, binding, activation, or account credentials cannot publish
the repair. Protected users still require their normal Plex PIN flow; a Plozz
profile PIN is not a Plex PIN.
The bounded debug journal records the request route and HTTP status without
credentials or review content.

## Streaming transcodes

When Plex selects an audio codec the linked decoder cannot open, Plozz can
direct-play the same part with a supported, indexed soundtrack in the same
language and role. The player receives the container index, not the Plex
database ID. This does not change the server's selection, bypass a quality
limit, or override forced conversion. Without a compatible alternative the
normal server conversion path remains available.

Universal-transcoder requests advertise HLS with fragmented MP4 audio/video
segments, AAC audio, and WebVTT text subtitles for Automatic, H.264, and HEVC.
The explicit target replaces the Generic profile's defaults; codec preferences
and bitrate/resolution ceilings remain unchanged. Quality-controlled playback
validates the same profile through `/decision` before opening `start.m3u8` and
rejects an incompatible returned container or video codec. If Plex returns HTTP
400 for Automatic's combined HEVC/H.264 offer, the player tries H.264 alone
once, with the same version and quality limits. A device that already offered
only H.264 does not repeat the request.

WebVTT is a separate subtitle rendition, not a subtitle muxed into ordinary
MP4: the profile declares an explicit HLS `subtitleProfile` target alongside
the video target. Text tracks use automatic delivery instead of forced burn-in;
bitmap tracks still require burn-in for a server transcode, and Off remains explicit.
Existing fetchable text sidecars retain their original format and authenticated
delivery source for Plozz's styled overlay. Embedded HLS text is extracted from
the native player's legible rendition into that same overlay. Selecting a different
embedded track prepares a new server rendition while preserving position, pause,
speed, quality limits, and the selected media version. Off and a text rendition
already prepared by the current session can switch locally.

Player track identities remain container indexes. Only the outbound transcode
options translate selected audio/subtitle indexes to Plex's database stream
IDs, using the selected media version's stream inventory. Decision and playback
requests must carry identical selections and limits.

Before negotiating a server rendition with a selected audio track, Plozz awaits
`PUT /library/parts/{partID}?audioStreamID={streamID}&allParts=1` using the active
Plex user's credentials. Plex can ignore the audio selection in decision/start
URLs alone. The part and database stream ID come from the selected version;
the player's container index remains unchanged. Selection failures or cancellation
stop negotiation rather than silently playing the previous language. Direct-file
playback does not write the server's track selection. This follows
[`MediaPart.setSelectedAudioStream` in PlexAPI](https://github.com/pushingkarmaorg/python-plexapi/blob/master/plexapi/media.py).

Bounded video encoding reserves the quality policy's audio budget. Plex receives
the documented `audioChannelCount` parameter and a `videoAudioCodec` /
`audio.bitrate` profile limitation, rather than relying on `audioChannels` or
an audio-bitrate query alone. Bitmap burn-in disables audio copy for bounded
renditions: copying a 640 kbps soundtrack beside video encoded against a 128 kbps
audio reservation would exceed the selected total. Original quality can retain
compatible audio, and an already-under-limit remux is not forced to downmix.

Stopping a streaming rendition runs outside its caller's cancellation state and
is awaited, so canceling negotiation or replacement does not cancel the cleanup
request too. Decision, materialized start, and stop retain the owned session ID;
credential-free locators still omit the session query fields restored at playback.
`StreamingSessionMaintaining` sends an authenticated, cancellation-aware
`/video/:/transcode/universal/ping` for that exact streaming session. Direct files
are not pinged. Every server rendition carries its owned session ID, including
ordinary compatibility conversion and forced fallback without quality options.
The playback owner controls the maintenance lifetime and drains
it before releasing the session; the provider creates no timer. This follows
[Plex's own paused-transcoder maintenance](https://github.com/plexinc/plex-home-theater-public/blob/f2f1d63f2d48ad0d2935f7002ee1168ebcd5bb3d/plex/Client/PlexTimelineManager.cpp#L232-L259)
and [session-scoped ping endpoint](https://github.com/plexinc/plex-home-theater-public/blob/f2f1d63f2d48ad0d2935f7002ee1168ebcd5bb3d/plex/Client/PlexMediaServerClient.cpp#L267-L272);
neither establishes a universal server-expiry timeout.
VOD retains the full-title HLS timeline and in-band seeking; no offset prewarming
or speculative buffering constants are added.

Protocol references: [Plex's official API and profile augmentations](https://developer.plex.tv/pms/),
the [revision-pinned profile grammar](https://github.com/LukasParke/plex-api-spec/blob/0a34b2513263f433756d98b5c6d12f984c7efa33/description.md#profile-augmentations),
and [Plezy's independent HLS targets](https://github.com/edde746/plezy/blob/8ef7c2cd9a35fd208403d0577d063d4143375fd9/lib/services/plex_client.dart#L95-L165).
Its [offset-prewarming regression](https://github.com/edde746/plezy/commit/3a704a2b9b37a177959cdd06027c326502a30541)
is a reason to test player-specific seek behavior, not assume that extra requests
improve startup. [Apple's HLS specification](https://developer.apple.com/documentation/http-live-streaming/hls-authoring-specification-for-apple-devices)
requires fMP4 for HEVC and separate WebVTT text files.

Tests: `PlexStreamingQualityTests` and `StreamingPlaybackTests`.

## Original-file playback versus downloads

Aether-enabled direct-play negotiation uses `PlozzigenMediaFormats`, including
linked software-decoded video/audio families rather than only native formats.
The selected rendition still controls playback; an original-file descriptor is
not permission to bypass conversion or quality limits.

Original-file playback and scrub-frame extraction use
the original `/library/parts/...` URL without `download=1`. Only the explicit
offline-download source includes that flag. Reusing the download URL for player
buffering can make Plex's activity dashboard show transient download tasks.
Both variants retain the same selected media part, credential-free locator,
original bytes, and current-account authentication. This does not change engine
selection, quality limits, or server-transcode negotiation.

Tests: `ProviderPlexTests` covers MKV and MP4 original-file playback, scrubbing,
selected media versions, and the separately preserved offline-download URL.

New reduced offline requests use a single native download-queue MP4 with
H.264/AAC and `DirectPlayStreamSelection=true` in the all-context client profile.
They retain every audio track without setting `audioStreamID` or changing the
server's saved selection. The requested bitrate, resolution and exact media/part
indices remain pinned. Actual audio inventory, resolution and complete media
samples are validated before completion; playback uses the normal language
preference against local tracks. Legacy single-audio requests remain compatible.
See [MediaDownloads](../MediaDownloads/README.md#download-quality-and-tracks).

## Standalone music

Global music search uses local PMS `/hubs/search` and the bounded mixed
`/search` page when hubs are unavailable. If the literal hub lookup fails
and the legacy page is empty, a single word-only retry can recover a
punctuated title. Only matching names are accepted. Scoped results must identify a
visible section; account-wide playlists must identify themselves as audio.
Search artwork is stripped of both outer and nested Plex tokens for the
active provider to reauthorize at display time.

Music uses the original authenticated part for FLAC and native E-AC-3
carriers (MP4 family or elementary EC3/EAC3). The audio stream's codec,
channels, sample rate and FLAC bit depth describe the source, not receiver
output. Unsupported combinations retain the progressive MP3 fallback.
See [music playback](../FeatureMusic/README.md#flac-and-spatial-music).

## Playback session reporting

Each VOD playback request owns a unique `playSessionID`, even for repeated plays
of the same library item. For server renditions, it is the same identity used by
the universal decision, materialized stream, ping, and stop. Every timeline event,
including the outgoing rendition's stopped report during replacement, forwards
that request's identity as `X-Plex-Session-Identifier`. `ratingKey` and `key`
continue to identify the library item for watch state, not the playback session.
There is no provider-wide "current session" lookup.

Timeline reports include the known playback duration in milliseconds; unknown,
non-finite, nonpositive, or unrepresentable durations are omitted, not replaced
with zero. End reporting retains the final position and duration captured before
engine teardown. Plozz's optimistic watched flag and queued `/:/scrobble` write
are separate from Plex's playback history: neither a local checkmark nor a
successful timeline response proves that a history entry was recorded.

Direct files also own a reporting identity but do not acquire a transcoder
session or receive transcoder ping/stop calls. Callers without a playback identity,
including the current music reporter, still omit the optional header rather than
inventing or borrowing one. Live TV retains its separate lease-owned reporting.

The [PMS timeline specification](https://github.com/LukasParke/plex-api-spec/blob/0a34b2513263f433756d98b5c6d12f984c7efa33/plex-api-spec.yaml#L1204-L1208)
defines the header as unique per client playback session.
[Plezy's progress implementation](https://github.com/edde746/plezy/blob/8ef7c2cd9a35fd208403d0577d063d4143375fd9/lib/services/plex_client.dart#L2152-L2180)
also forwards the stream's session identifier to associate dashboard reports with
the actual stream decision. This correlation does not prove delivered resolution
or explain a player stall; those require separate stream and playback evidence.

Tests: `PlexStreamingQualityTests` and `PlexProviderMappingTests`.

## Where to look first

- `PlexProvider.swift` / `PlexClient.swift` — the `MediaProvider` entry.
- `PlexAuthClient.swift` + `PlexPinFlow.swift` — sign-in & Home-user PIN.
- `PlexConnectionResolver.swift` — how a usable base URL is chosen.
- `PlexDeviceProfile.swift` — what the server is told this device can play.
