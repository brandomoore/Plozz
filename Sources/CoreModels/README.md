# CoreModels

The Foundation-only, **zero-dependency** core of Plozz. Defines the domain
language every other module speaks.

When a Live TV provider already reads the lineup to check availability,
`discoverLiveTV(forceRefresh:)` returns both results. Importers recheck the
account and source before using that lineup. Providers with separate discovery
and channel requests keep their existing refresh and fetch behavior.

## Tracker activation

For Trakt, Simkl, WeTrakr, AniList, MyAnimeList and Last.fm, `TrackerActivationStore`
keeps the device's pause decision separate from the credential, scoped to the
profile and connection. Legacy credentials without a decision remain enabled.
Connecting again creates a fresh grant; refreshing a token does not. Video watch
intents capture which grants were enabled and recheck them on replay. Resuming
a tracker admits new activity, not watches captured while it was paused. Last.fm
uses the same gate for music and has no durable video destination.

Tracker Continue Watching keeps each library's matches for scoped browsing.
Within one account, previews and full rows count a playable item ID only once
before applying the row limit, even when several libraries contain it.
Providers with concurrent episode windows can read up to four title pages,
indexed title batches or cached episode-ID batches together. Results are
consumed in request order; a concurrent access denial invalidates the read.
For a Home preview, each eligible library resolves movie pauses, shows without
a reliable activity date bound, and two batches of its most recent numbered
shows first. Only cards strictly newer than every remaining show's activity
can appear early. The preview is never cached as a complete library; the same
traversal finishes the remaining shows for the full row and scoped paging.

The playback outbox reports which trackers changed in each drain. A refresh
still reads all active trackers together, but only a Trakt write waits for
Trakt's activity and playback pages to catch up. Server-led Continue Watching
uses the native server feed without waiting for tracker snapshots.

`TrackerHistoryBaseline` stores complete WeTrakr, Simkl and MDBList evidence in
the device cache, scoped to the tracker, profile, grant and activation. Readers
overlap loading with the live activity request. A missing or damaged file costs
a full read; a network failure never authorizes an offline snapshot. Each tracker
decides which revisions and playback positions can be reused.

## Ongoing tracker import

`TrackerHistorySyncController` keeps device-local, profile/tracker/server-user
consent and delivery receipts. Ongoing imports target `.mediaShare` accounts
only. Mixed or server-only grants cannot run, including grants saved before
this restriction. Reviewed one-time imports and playback reporting are independent.
New enrollments include existing watches and resumes for the selected categories.
Legacy grants that excluded existing observations retain that baseline. The
direct Settings entry reads a complete tracker baseline on opt-in, then rechecks
it through the same scope and grant fences as enrollment from a comparison.
It does not need to inventory or modify managed servers. New forward resume updates and watched completion may
continue a previously synchronized resume only when the fresh destination
baseline exactly matches its persisted confirmed fingerprint. That baseline
includes the available played/history flags, resume, runtime, last-played date
and identities, not a reconstructed server play log.

Confirmed write readbacks and already-matching resume observations establish
proof. Independent destination changes, rewinds, incompatible runtimes, competing
tracker records and active playback remain protected. Every continuation still
uses the existing fresh-tracker, scope and dispatch-time baseline checks.

Sync fingerprints large snapshots off the main actor. Unmatched observations
have no write target, so their receipts share one flush per dirty ledger page
per library. An interrupted flush can repeat comparisons, never bypass a
pre-dispatch hold. An unmatched observation remains eligible on a later sync
when the selected share's index has a candidate for the item or its parent
series. The index only triggers comparison; it never authorizes a write.
Older review receipts
do not distinguish missing items from conflicts and remain held for review.
Uncertain targets stay held until readback proof and all receipts are durable.
An explicit reviewed import can restore continuation for its original enabled
grant; revoked or replacement grants cannot inherit that approval. Legacy
ledgers without proof remain readable but never authorize an inferred override.
Only that proven continuation may disregard competing observations already in
the enrollment baseline or confirmed/matched receipts. Without proof, existing
history still requires review. New and unresolved competing records remain
protected, including those outside the current write batch or consented
categories. Manual comparisons and dispatch revalidation retain the full
snapshot; historical records are not deleted or rewritten to permit continuation.

`updateSelection(accountIDs:categories:)` edits an enabled grant. Both sets must
be nonempty; use `disable()` for revocation. Removing choices needs no tracker
read. Adding choices requires a complete current snapshot, but never compares
or writes server items during the edit. Existing share/category pairs keep their
receipts, resume proof and unprocessed observations. New categories exclude
their current observations; new or re-added shares get a separate baseline and
cannot inherit another viewer’s proof.

The edit cancels this controller's old delivery and publishes a new grant ID
only after all ledger pages are durable. Other controllers honor the existing
grant until publication; stale edits cannot replace a revoked or newer grant.
A read or storage failure leaves the existing grant usable. Already dispatched
writes cannot be undone. Uncertain deliveries remain held for review, so the
review count can include work for a removed selection.

History comparisons reuse a freshly read parent series only within that one
comparison and account/provider. Every episode's state is still read separately.
This avoids fetching the same series once per episode; it is not a persistent
metadata cache. A new comparison, dispatch precondition and delivery readback all
fetch fresh parent evidence. Scope/cancellation checks and exact parent/child
identity validation remain required, including when comparison metadata is reused.

## Reviewed tracker export

`TrackerHistoryExportSession` reads one explicitly selected server-user/library
through `TrackerServerHistorySource`, then requires selection and confirmation
for 1–50 watched titles. Adapters own exact canonical targets, complete reads,
historical/status writes and target-specific readback. Full reads are capped at
100,000 observations and indexed by identity before conservative matching;
the existing server inventory retains its 50,000-item bound. No title search,
server writes, playback reports, play-count reconstruction or ongoing enrollment
occurs. Existing tracker watches and conflicting progress are not selectable.
Historical completion (`hasBeenPlayed`) remains exportable during an unfinished
rewatch even though current `isPlayed` is false. Its watch date remains unknown;
the partial viewing's recency is not the previous completion date. A first
unfinished viewing cannot create a watched export.

Server inventory traversal probes the advertised end. Emby's empty end response
may report a zero total; this is accepted only after the previously advertised
item count has been collected exactly. Premature empty pages, changing nonempty
totals, duplicate identities and additional items beyond that end still fail
closed rather than publishing a partial export.

`TrackerHistoryListState` retains planning, watching, waiting, paused, dropped
and completed list membership without fabricating a watch, episode count or
resume position. Even a completed list state cannot authorize a server change.
Export comparisons protect matching list entries and episodes whose exactly
matched parent series is planned, paused or dropped. Derived parent states
(watching, waiting and completed) do not prevent copying other missing episodes.
A series list observation may carry a nonnegative season to protect only that
season's episodes. Season-scoped watches/counts remain invalid; list membership
does not fabricate completed-season history.
Parent matching requires explicit `Series*` IDs, rejects
contradictory namespaces, and never uses titles or ordinary inherited episode IDs.
Other series observations, including aggregate counts, do not become episode
history or parent-list protections.

All selected rows are preflighted before dispatch. Source scope, playback and
baseline plus remote evidence are checked again for each write and within the
adapter's immediate pre-dispatch authorization callback. Durable, profile/
connection/canonical-target receipts are saved after the final asynchronous
checks and before dispatch, with another receipt check at that boundary.
Cancellation or stale evidence before authorization does not create a delivery
hold; a competing session's receipt is never overwritten or removed. Any prior
attempt blocks replay, including a confirmed watch subsequently removed remotely. Only a proven
non-delivery may remove its receipt. An uncertain response requires independent
readback; presence alone does not establish who wrote it or preserve a date.
Readback failure retains the receipt and stops the batch. These are optimistic
checks, not an atomic transaction with either remote service.

## Responsibility

- Domain value types: `MediaItem`, `MediaLibrary`, `MediaServer`,
  `UserSession`, `Account`, `Profile`, `MusicTrack`, `Person`, etc.
- `MusicQueueOrder` shares occurrence identity, reversible shuffle, edits
  and Previous, Next and natural-end decisions across Mac, mobile and TV.
- An explicit `MediaItemMutation.played` change updates both the played
  badge and the completion flag used by Unwatched. Progress alone does not
  clear an earlier completion.
- `MediaItem` retains optional confirmed original language, series production
  status and whole-title catalog season/episode totals. These are independent
  of local ownership, unwatched counts, schedules and playable audio languages.
- The multi-source abstraction: `MediaProvider` protocol, `ProviderKind`,
  `ProviderRegistry` / `ProviderResolving`, `ResolvedAccount`.
  The [supported-source inventory](../../.github/CONTRIBUTING.md#supported-sources)
  distinguishes managed servers, network shares, IPTV and music-only Subsonic.
- Cross-cutting UI state: `LoadState`, `AppError`.
- `AppReleaseChannel.current` is the effective install channel for both diagnostics
  and beta features. Both app roots resolve it before constructing their models;
  [release identity](../../docs/release-versioning.md) documents the fallback.
- `ApplicationStorageLifecycle` fences process-wide storage admission before
  asynchronously closing registered actor-owned stores. Owners register before
  opening files, reject inactive access, and ignore stale cleanup after resume.
  Registration is weak, so the registry does not retain retired stores.
- `PerformanceDiagnostics` owns consent-scoped, bounded operation histories and
  numeric Home responsiveness windows. Home load/merge/publication retention is
  independent of HTTP/decode traffic. UI observers must hold a current Home
  observation token; replacement and opt-out reject late samples. The recorder
  does not schedule sampling or emit events.
- `ThemeMusicVolume` persists a bounded 0–1 gain per profile. Legacy named levels
  decode to their original gain; only the old `"off"` token triggers the paired
  background-mode migration, not a new numeric zero.
- `PlaybackReadAhead` and `LivePlaybackBuffer` are independent device-local
  network/storage preferences, not profile settings. Both default to Automatic
  and are excluded from profile transfer. `EngineSessionCache` carries active
  temporary-cache usage and the engine's effective playback-safe budget.
- `PlaybackSettings.identifySongs` (#351) is a profile preference, on by
  default; payloads written before it existed decode as on.
- `PlaybackSettings.cinemaPreviews` travels in the same profile playback
  payload, including transfer and sync. Profiles without a cinema preference
  default to Automatic for movies with one trailer. Saved choices, including
  Off, take precedence. Unrecognized settings disable previews without resetting
  other playback choices.
  `CinemaPreviewSettings` bounds the count on decode, edits and source changes:
  1–5 for Automatic and Plozz, 0–5 for Plex in Server (zero requests the
  pre-roll only). Switching from zero to library picks starts at two.
  Jellyfin and Emby determine their own count in Server mode. A separate
  optional `CinemaTrailerFolder` stores an account-scoped library key, the
  provider IDs and display names from root to selection, and a recursion opt-in.
  Legacy `trailerFolderKey` selections remain root-only. The profile's
  `LibraryContentLayout` uses `AggregatedLibrary.key` for Plozz trailer picks,
  independently of the order and visibility of shortcuts in navigation.
- `LosslessAudioSettingsStore` defaults on and remains device-local across
  profile changes and transfers. The audio bridge reads it for each new load;
  missing source-channel metadata does not downgrade the chosen output mode.
- `PlaybackDiagnosticReport` supplies privacy-safe failure Details for on-demand
  playback, Live TV and IPTV setup. Preserve typed reasons and numeric causes,
  distinguish preparation/opening/playback, and never export raw error text.
  Non-video live responses use fixed HTML/JSON/XML/empty classifications and
  factual messages, not response snippets or inferred credential expiry.
- `PlaybackDiagnosticJournal` retains up to 256 recent events / 128 KiB for 48
  hours, plus the last three failed attempts independently (64 events / 64 KiB
  each; the combined persisted journal is capped at 384 KiB). Failure snapshots
  survive retries, ordinary event churn and relaunch, and accept late native
  evidence only for their original session/attempt. They expire after 48 hours.
  Optional typed quality, stage and native evidence fields preserve older
  journals; validation applies both on admission and disk restore. The explicit
  Send diagnostics action includes this local journal, without enabling
  automatic on-demand failure uploads or claiming confirmed backend delivery.
  Release builds retain the same allowlisted snapshots. Their export uses
  per-submission aliases and relative ages, including only typed errors,
  formats, routes, timings and bounded numeric engine buffer/frame/cache facts.
  Engine descriptions, titles, URLs, credentials and raw traces are excluded.
 - With `PLOZZ_DIAGNOSTICS` and handoff tracing enabled, `HandoffDiagnostics`
  appends local text to four rotating 1 MiB segments in `Caches/Plozz`.
  Typed playback failures, startup timeouts and unavailable engines freeze up
  to 512 KiB of preceding text plus a session/attempt marker; the last three
  snapshots survive successful retries. Records are capped at 16 KiB, pending
  writes at 256 KiB / 512 records, and overflow/storage failures go to OSLog.
  The existing text snapshot API remains capped at 64 KiB. These local cache
  files are not added to automatic uploads or the structured manual export.
- Shared decode/encode helpers: `JSONDecoder.plozz`, `JSONEncoder.plozz`.
- `HTMLText` strips biography markup and decodes supported entities once;
  an escaped ampersand cannot start another decoding pass.
- `overviewMarkdown` renders paired `<i>` and `<em>` in provider synopses as
  emphasis while preserving Markdown links. `overviewWithoutLinks` retains
  emphasis on TV without adding interactive links.
- `SearchDiagnosticJournal` retains consent-scoped per-source search outcomes and
  typed request/page evidence for manual reports, separately from general
  performance timings. It holds no query or account content and clears on opt-out;
  see [retention and coverage](../FeatureSearch/README.md#diagnostic-submissions).
- `HTTPDate` shares HTTP timestamp parsing/formatting and strict `Retry-After`
  interpretation across HTTP media transports and IPTV. Consumers convert
  finite retry delays to monotonic deadlines; malformed headers remain unknown,
  not permission to retry immediately.
- Subtitle behaviour + appearance model: `SubtitleBehavior`, `SubtitleStyle`,
  plus the neutral `SubtitleColor` / `SubtitleEdgeStyle` / `SubtitleMode` primitives.
  `SubtitleCue` equality includes timing and presentation payload, so a live
  revision of an existing cue is not discarded as unchanged. Bitmap equality
  uses immutable image identity and placement, never a pixel comparison.
- Profiles persistence contract: `ProfilePersisting`, `ProfileStore`,
  `ProfilesModel`, plus the Plex Home-user mapping (`PlexHomeUser`).
- Source memberships are exact account IDs, not household account discovery.
  Cutover freezes the legacy active set before any new credential is admitted,
  preserves explicit and absent IDs, and retries interrupted writes against
  that frozen plan. An absent set after cutover grants nothing. Unconfirmed
  writes deny access until their requested value can be verified.
  Device Setup leaves omitted selections and a configured default profile
  untouched. An explicit empty list removes access; other selections are limited
  to accounts in the transfer. Single-server setup never changes memberships.
- Shared profile migration writes memberships before the roster and retires
  legacy copies only after every write succeeds. Failed writes retain the legacy
  roster as the local authority, including edits made before retry. A failed
  shared read must not be interpreted as an absent household or seed a replacement
  during bootstrap. The migration journal includes memberships delivered before
  their profiles and pending clears; reset retires these alongside the roster.
- On tvOS, `TVProfileInterfaceStore` restores each Plozz profile's navigation,
  Home and library visibility, and appearance from the household Keychain before
  the shell builds its settings models. Saved choices follow the profile ID, not
  the Apple TV user or the local defaults namespace. A previously unset choice
  can migrate from another user's defaults; an explicit reset cannot. Profile
  selection, Top Shelf, and the cross-device transfer list stay separate.
- Local PIN proof is in-memory and bound to the current verifier and selection.
  `ProfilesModel` clears it whenever the active profile changes, including
  deletion/sync fallbacks. Manual entry to another locked profile requires fresh
  proof; opting into startup sign-in remains a separate, startup-only exception.
  Profile Lock verification keeps its full stored derivation cost off the UI
  executor; callers must recheck request, selection generation and lock afterward.
- `EpisodeCountBadgeStyle` is an independent, profile-scoped appearance preference.
  On first load, `WatchStatusIndicatorSettingsStore` preserves the legacy
  watch-mode-derived style (watched: floating, unwatched: attached), then persists
  it independently. It transfers with profile settings; watch marks do not follow it.

## Invariants

- New installations prepare `SyncSetupFeatureFlag` before profile bootstrap.
  iCloud Sync stays off until the onboarding choice; Enable iCloud Sync is the primary
  action, and Not now persists an opt-out. Pending choices survive restart.
  Existing profile installations and explicit sync settings retain their behavior.
  On installations shown the choice, declining also keeps non-Trakt tracker
  sign-ins device-local instead of adopting or publishing iCloud Keychain items.
  Existing installations retain their historical tracker sign-in policy.
  An unreadable installation blocks app startup with Retry, rather than guessing
  whether consent is needed. No preference is changed until classification succeeds.
- **No SwiftUI / AVKit / UIKit imports.** This module compiles on Linux so
  pure-logic tests can run there. UI lives in `CoreUI` and feature modules.
- **Never hold secrets.** Tokens are owned by `FeatureAuth` (Keychain). Types
  here (e.g. `Account`, `Profile`) carry only non-secret metadata.
- **Provider-agnostic.** Shared contracts must not assume provider-specific
  behavior; the only provider seam is `MediaProvider`.
- Provider-ID lookup preserves alias priority and the first nonempty normalized
  spelling without rebuilding the whole ID map for each lookup. ASCII keys use
  a byte-based fast path; other spellings retain the same Unicode normalization.
  No cross-item cache or metadata truncation is involved.
- **Collections are server-defined groups, not alternate title sources.**
  Collection identity stays scoped to the owning account and item ID, even when
  two groups share a catalogue collection ID or physical server. Library
  collection discovery uses `collections(in:page:)`, advertised through
  `.libraryCollections`. Servers may return a library-filtered list or all groups
  visible to the authenticated user; the library argument does not authorize
  client-side membership reconstruction. `collectionMembers(of:page:)`
  is separate and preserves server membership/order rather than the grid's sort.
  `collections(in:page:progress:)` optionally reports incomplete discovery: its
  confirmed items are an append-only prefix of the complete ordering, while
  `checked`/`total` count candidate checks, not the final collection count.
  The ordinary page return remains authoritative. Providers without intermediate
  discovery (including the aggregate merge) retain their existing page contract.
  `MediaLibrary.isServerCollectionDirectory` identifies a synthesized server-wide
  Collections navigation entry. Keep it in library selection and navigation with
  normal account/profile identity, but not in playable-library feeds or per-library
  Home rows. Its provider owns routing; its synthetic ID is never a server parent.
  Collection directories carry optional `hasCollections` availability. The
  content-aware Home visibility predicate hides confirmed-empty tiles by default,
  while profile-scoped explicit enable choices override that automatic hiding.
  Unknown availability is not emptiness; discovery and browse retain the entry.
  `CollectionSection` separates an authored row's stable identity, source, name
  and card presentation from placement. Home stores these definitions in its
  existing profile-scoped settings, outside the preset/order selection.
  `CollectionPreviewLoader` shares bounded membership paging with Hero, validates
  page progress and identity, and never treats a selected library as inferred
  membership for returned titles.
  `HomeContentPager` can advance selected default-order sources while keeping
  the other sources' cursors, buffered cards and committed results intact.
  It completes explicit sort/filter inventories with rolling
  200-item library/collection/playlist requests, with at most three source-page
  requests running across the entire traversal. A fresh library starts with
  one fully enriched item to learn continuation before parallel page loading.
  Each source bounds pending plus buffered lookahead to six pages, consuming
  responses in cursor order rather than waiting for a whole batch.
  `HomeRowPage.totalCountHint` and observed terminal pages constrain speculation
  but never override actual continuation, including after server page caps or
  visibility filtering. Changed strides drain and discard noncontiguous
  lookahead before resuming at the actual offset. Home feeds use sequential
  60-item requests except when a pinned Plex shelf supplies a total and stable
  offsets; it can use the same three-request budget. Ordinary browsing retains
  its small adaptive pages. Failure or cancellation
  never commits a partial sorted inventory.
  Expanded global Recently Added stays on the provider's native shelf. Plex
  advances `/library/recentlyAdded` by raw container offsets before filtering.
  Jellyfin and Emby expose a grouped, limit-only `/Items/Latest`: the loader
  widens each full shelf geometrically, with up to four libraries in flight.
  It deduplicates the final responses in library order rather than joining slices
  from differently grouped responses. A short native
  shelf is not replaced with a catalog sorted by series creation date. Other
  providers retain their existing Home page and watch-state contracts.
  A sorted or filtered library Recently Added row can also pin a native inventory
  to the current loader session. The editor and opened grid keep bounded and
  expanded traversals separate, even when the bounded feed has reached its end.
  Subsequent explicit sorts and filters reuse the expanded inventory. A failed
  lookahead page past the confirmed end does not invalidate a row. Required-page
  failures, cancellation, and account-wide denials still stop traversal. Home shares
  the inventory across saved rows for one refresh, never across accounts or profiles.

## Public surface, at a glance

Automatic version and cross-server recommendations share
`VersionSelectionAssessment`. Plozzigen uses the linked decoder-backed input
list, not native passthrough eligibility: DTS/TrueHD bridging and software video
decode do not make a version unsupported. Rich source-local metadata precedes
flattened facts. Native-only callers can explicitly request the native policy.
The existing quality weights remain, but the HDR bonus requires a usable range
hint and is suppressed when AVPlayer reports HDR playback ineligible. Profile 7
is evaluated as HDR10 under the adapter's base-layer policy; other Dolby Vision
base layers require explicit compatibility metadata. No extra points promise
FEL reconstruction, height-channel conversion or lossless passthrough.
This is a metadata estimate, not a playback/performance or display-format test.
An inventory can flag a provisional overall bitrate for display only when
better track evidence exists at the same resolution. Plozzigen's automatic
score still uses the file's own video bitrate when present.
Remembered/explicit choices, source locality/provider precedence, provider
version order and playback negotiation are independent of this recommendation.

Technical badges use the same stream classifier for detail heroes, version
pickers, and cached share facts. Confirmed Dolby Vision compatibility is one
badge (`DV HDR10+`, `DV HDR10`, or `DV HLG`), with the full format names retained
for accessibility. Missing or unrecognized range metadata is not evidence of
SDR. A profile number alone never establishes a compatible Dolby Vision base
layer. Resolution uses effective dimensions, including cropped 4K and 8K.
Audio keeps the selected track's carrier codec, spatial format, and channel
layout together. Only explicit Master Audio metadata earns `DTS-HD MA`; other
DTS-HD tracks keep `DTS-HD`. Explicit layouts take precedence over the usual
six-, seven- and eight-channel fallbacks (`5.1`, `6.1`, `7.1`).
Stereo codecs remain in detailed format information rather
than adding headline badges. Video codecs remain separate version/diagnostic
facts; these badges describe source metadata, not the active output format.

`RuntimeFeatureFlags.buildDefault` is the shared application rollout selection.
Debug and Release builds share `productionDefault`, with WeTrakr enabled,
including TestFlight and App Store builds.

The watch-mutation outbox retains WeTrakr completion keys and applied results
per viewing session. The existing live-session origin/server-user guard supplies
the boundary shared by checkpoints and final stop, while retries retain the
first completion timestamp. Ending that session allows a new rewatch key; there
is no day-wide WeTrakr suppression. Older outboxes without these fields remain
readable and retain their original retry-key derivation.

Failed server targets in the watch outbox have independent persisted retry
deadlines: 30 seconds initially, doubling to a 15-minute maximum, or longer when
the server explicitly requests it. Both app shells arm one cancellation-safe wake
for pending work, retry when connectivity returns, and resume delivery on foreground
or profile admission. Automatic attempts require the active authorized profile and
a connected network; suspension or force-quit cannot guarantee background delivery.
The durable queue resumes on the next launch. Empty queues and live-session-only
targets do not poll. Tracker/expansion work without a target deadline is paced at
30 seconds. Coalescing preserves the cooldown while keeping
the latest desired state, and relaunching cannot reset it. Successful destinations
and tracker mirrors are not held behind a failed server. Cancellation is not a
server failure, and authorization is still checked before any retry. Legacy
outboxes without retry metadata remain readable and immediately eligible.

| Concept | Entry point |
| --- | --- |
| Provider abstraction | `MediaProvider`, `ProviderKind`, `ProviderRegistry` |
| Domain models | `MediaItem`, `MediaLibrary`, `MediaServer`, `UserSession` |
| Multi-account | `Account`, `ResolvedAccount`, `AggregatedLibrary` |
| Profiles | `Profile`, `ProfileStore`, `ProfilesModel`, `PlexHomeUser` |
| UI state | `LoadState`, `AppError` |
| Subtitles | `SubtitleBehavior`, `SubtitleStyle` (rendered by `FeaturePlayback`) |

## Content-rating presentation

`ContentRatingPresentation` shortens known classification descriptions, not ages.
Country prefixes identify the rating system independently of the app's language.
Existing codes, native scripts, meaningful slashes (India's `U/A`, Portugal's
`M/12`, Belgium's `AL/TOUS`), and unrecognized qualifiers remain intact.
French `avec avertissement` is an additional warning: show `TP` or the age
restriction with a warning indicator, never silently drop it or invent a US rating.
`MediaItem.officialRating` and the badge's accessibility text retain the original.
Unknown descriptions remain provider content; presentation bounds their width.

References used for display aliases:
[CNC classification and warnings](https://www.cnc.fr/cinema/actualites/proteger-sans-censurer--la-classification-des-oeuvres-cinematographiques_1924881),
[FSK age labels](https://www.fsk.de/altersstufen/),
[regional classification overview](https://en.wikipedia.org/wiki/Motion_picture_content_rating_system),
and [Jellyfin's regional input tokens](https://github.com/jellyfin/jellyfin/tree/master/Emby.Server.Implementations/Localization/Ratings).
Jellyfin's numeric parental-control scores are **not** display equivalences;
for example, exemptions, warning qualifiers, and age-restricted classifications
must not collapse just because they share a score. This is not a complete registry
of every custom classification a media server can supply.

`ContentRatingSettingsModel` owns one default-on, profile-scoped visibility
preference. It transfers between devices and is rebuilt on profile switches.
It changes presentation only, never parental authorization, catalog filtering,
review scores, or Common Sense Media recommendations.

## Home section editing

`HomeSectionCatalog` adapts the existing `HomeRowChoice` inventory into section
editing without creating a second identity or storage format. Global, native
server, and library row IDs remain account/library qualified; provider-authored
titles are display content, never identifiers. `LibraryHomeRowKind.available`
and `MediaProvider` retain Jellyfin, Emby, Plex, Silo and share capability
differences. Live TV remains its existing typed channel-shortcut section,
with tuning and authorization owned by the Live TV runtime.

Add/remove/reorder validate against the current editable catalog, then use
`HomeLibraryVisibility.applyRows`. This preserves unavailable IDs, merged-away
Next Up rows and their saved positions. Remove means hidden, not deleted;
re-adding appends the section and retains its other settings. No-op actions
do not turn a preset into a custom arrangement. Writes use the existing
profile-scoped store and never mutate whole-library availability.

**Shuffle daily** is off by default. The Home load captures a local calendar
day, not a timer or a saved permutation. Only presentation shuffles the enabled
rows, leaving pinned IDs in their manual or preset slots. The editor still
reads and writes the unshuffled order. Continue Watching, Watchlist and Upcoming
start pinned unless the profile already has a saved pin selection. An empty
selection is explicit too. Pins and the shuffle preference travel with the
profile, independently of preset selection.

Custom rows combine their sources by default. With daily rotation enabled,
`CollectionSection.presented` cycles through eligible sources in selection
order, using the same day for preview, loading, diagnostics and browsing.
The active source supplies the default heading. An explicit name overrides
it; the editor and profile retain the complete source list. A new Home load
can advance the day; opening the editor and paging do not advance it.

Next Up merges into Continue Watching by default for every preset and for stored
settings without a merge preference. An explicit opt-out remains profile-scoped
and survives preset changes and reloads. Merging preserves separate rows' saved
order and visibility; hiding Continue Watching suspends the merge.

`HomeSectionCatalogModel` discovers native layout metadata and optional
recommendations with at most three concurrent catalog requests. Accounts,
credential revisions, effective server/Plex viewers, enabled libraries and the
profile model fence publications. Same-scope failures retain known choices
and expose typed errors; cancellation and stale tasks cannot publish into a
newer catalog. There is no timer, full-feed loader, playback resolution or
new provider-specific API in the editor.
`currentCatalog` supplies authorized local choices before discovery and rejects
retained results from another identity. Known sections remain editable during a
refresh; discovering additional choices does not gate all existing controls.

The root (including its inline preset selector), section and Add section pages
participate in the same identity- and preset-keyed load. Concurrent pages share its work; leaving the
last consumer cancels it. A pushed page can restart a cancelled load, and preset
selections refresh both resolved native sections and discovery errors; freezing
a preset during a row edit does not restart discovery. Library metadata changes
also invalidate the catalog even when account/library keys remain stable. Section
add/remove mutations wait for discovery. Reordering instead uses the editor's
snapshot of known sections, allowing local moves while a server is slow or offline.
Only an actual move customizes that snapshot; late discoveries remain available
to add rather than changing the rows being moved.

Hero stays in `HeroSettings`, fixed above `HomePresentationRow`; Showcase remains
a page layout. Future custom source scopes, mixed feeds, duplicate instances,
curated sections and new appearances need explicit configuration and capability
contracts before they can become templates in this editor. Do not overload an
existing `HomeRowID` to represent independent instances or change provider IDs
to make them unique in the UI.

`LibraryInventoryStore` is a bounded, local names/IDs cache for already authorized
server viewers, separate from profile choices and navigation's per-profile
snapshot. Home and Settings warm it through live library discovery. It never
resolves credentials or authorizes a profile; callers supply currently resolved
accounts. Profile-local providers, including downloaded-media projections, bypass
both cache reads and writes so they cannot replace the server's full inventory.
When Plex reads sections to match the server's Home layout, that same Home
refresh can use the live result once, for the exact provider, account, viewer,
and credential revision. A newer published inventory or access denial retires
it. Navigation and later Home refreshes still contact the server.
See [Libraries behavior](../FeatureSettings/README.md#responsibility) for
refresh, error, and storage limits.

## Profile deletion and namespace ownership

Transferable preferences use byte-stable sync values. JSON object keys and
Hero's set-valued `randomLibraryKeys` are canonicalized on capture and apply,
including legacy blobs. User-ordered arrays such as Hero sources and unknown
fields retain their meaning; native preferred-version dictionaries stay
dictionaries rather than becoming JSON data. Native collections use sorted XML
property-list transport when it round-trips losslessly; scalars, blobs and
collections XML cannot preserve exactly retain binary transport. Both formats
keep the legacy single-element array wrapper and remain readable by older
clients. XML-incompatible future values retain their original semantics rather
than being truncated to obtain stable bytes.

Any profile may be deleted while at least one remains. Both cloud adapters apply
the original/default profile's deletion and omit deleted profiles, membership and
settings from capture, allowing the existing durable sync ledger to delete their
CloudKit records. A deletion arriving before the remaining profile records holds
a persisted, non-publishing placeholder until a replacement arrives or is added;
`profilesForSync` excludes it so a restart cannot recreate the deleted record.
Live TV and media-state captures also exclude `pendingSyncedDeletionProfileIDs`,
including preserved fallback records, without erasing the temporary local data.
Live TV's persisted profile-removal markers apply only while the profile remains
absent from the current roster. A restored profile supersedes an older marker in
both portable state and playlist-source sync; merely opening an unconfigured
device must not delete its peer's sources. Pending-deletion placeholders remain
excluded. Profile removal callers update the roster in the same synchronous
lifecycle operation as recording the removal.
The revisioned household Parental PIN moves to the first surviving profile rather
than disappearing with its former anchor.

Legacy unnamespaced settings have a recorded owner. Retain that former owner's
stored ID after deletion, even though the live `rootNamespaceOwnerID` is nil.
Erasing this marker reruns migration on launch and hands the deleted profile's
settings and Live TV source storage to another profile. Survivor namespaces never
change because the roster is reordered or its first entry is deleted.

The shared CloudKit inventory repair also heals deletions missed by an older
incremental cursor. Inventory absence alone never authorizes removal: only an
explicit per-record `unknownItem` can remove an unchanged, previously synced
entry. New uploads, dirty edits, pending local deletions, and changes made during
verification are retained. Repair is fenced by engine, iCloud account, and
channel authority; it uses the normal persisted ledger and profile apply path.
Startup and foreground checks are throttled only after a complete repair, while
manual Sync Now checks the inventory without that throttle.

## Version picker facts

`MediaVersion.PickerPresentation` is the shared detail/player summary on TV and
mobile: edition/quality/size, video format, available audio languages, primary
audio codec/profile/layout, bitrate, runtime, and a separate release filename.
Language names use the caller's effective locale. Provider metadata stays scoped
to that physical file; subtitle languages never become audio languages. Unknown
facts remain absent, and these source facts do not claim a playback mode or
active output format. Optional `MediaSourceMetadata.audioLanguages` keeps older
cached payloads readable and also survives synthesized edition versions.
The playback-choice dialog reuses the detail page's per-version badges, adding
video-codec, full audio-format and localized audio-language chips. Both the hero
and picker keep the underlying codec alongside spatial audio (for example,
Dolby TrueHD and Dolby Atmos), attaching reported source-channel counts to the
codec rather than implying an Atmos height-speaker layout. Picture badges,
including the picker's video codec, precede audio formats and languages.
Language badges belong to the audio family rather than generic technical specs.
Series summaries select the audio facts from one source, never
joining another file's channel count to the winning codec. Companion text omits those badge
facts, retaining edition/source quality, size, bit depth and bitrate/runtime.
The smaller badges sit below the release filename and wrap for narrow widths
and Dynamic Type. The dialog uses native rounded rectangle buttons rather than
capsules. TV and mobile version cards share `CoreUI.MediaVersionChoiceButton`.
`PickerPresentation.serverDescription` keeps usable provider text separate from
the filename. The profile's `useServerVersionFormatting` preference only affects
display; a missing or unsafe description leaves the standard card intact.
Audio-language chips list reported languages, not an assertion that no other
languages exist. Providers can supplement stream language codes with explicitly
named source-description languages via `MediaSourceDisplayName.declaredAudioLanguages`.
It accepts dedicated globe-marked or Audio/Languages fields and the bridge's
compact language-flag/size header, not filenames, subtitle fields or arbitrary
country flags. `Multi` is not a language and adds no count.
These display facts never create selectable tracks or change track preferences.
The compact row highlights a reported preferred language and counts the rest
(`English | +9` in one chip) without discarding the complete language inventory.
`MediaSourceDisplayName` formats ordinary filenames, paths and source labels.
A recognized media-file extension in a URL's path wins over query hints;
an arbitrary dot in a signed path component does not make it a filename.
When the path has no filename,
only `filename` and `file_name` query parameters are accepted, decoded once.
Conflicting hints, control characters, nested URLs and unrelated query fields supply no filename;
the picker falls back to the server's other labels and technical metadata.
Optimized app-hosted tests cover query filename display and control-character
rejection in the same build configuration used by the version picker.
Bare query text is never shown as a source label. Cached locator-like names are
cleaned at presentation time without changing stored values, playback locators
or source IDs. Long ASCII hash/token-shaped components without a recognized media
extension are also excluded from raw names and filename hints, including cached basenames. A readable
source description or metadata filename supplies the fallback; with none, the
picker omits the release-name line and keeps the known technical facts. This is
display-only filtering, not token decoding, provider-specific parsing or a network
lookup. Ordinary long filenames, recognized media files and Unicode names remain
intact. Only the resulting filename supplies release text or
filename-derived edition/quality hints.
Multiline remote-source labels can identify their release file on a folder-marked
line, including continuation lines through the file extension; presentation
extracts that filename rather than displaying the entire provider description.
Unmarked media filenames are also extracted from multiline descriptions. When
a structured description supplies a decorated title instead of a filename,
presentation keeps the readable title and omits repeated resolution, language,
subtitle and source-status rows. Plain filenames and edition labels remain
intact. This shared display normalization also covers cached version metadata;
it never rewrites source IDs, playback locators or stored labels.
Resolution-only headers with decorative ratings (including partial circles and
emoji variants) cannot replace the readable title below them. Titles that begin
with a resolution but contain words or ordinary numbers remain intact.
Version pickers show the full sanitized filename directly, including its original
separators, technical suffix, release group and extension. Do not abbreviate it
into an inferred title or hide it behind another action; the exact filename helps
distinguish releases even when their structured facts and badges match.
Original Unicode filenames are retained and the shared card wraps them without
a line cap. Extensionless URL endpoints are not release filenames,
so opaque stream paths cannot override a readable source name. Filename extraction
never manufactures audio-track language or other technical metadata.
The separate `declaredFileSizeBytes` extractor reads unambiguous, explicitly
byte-unit quantities from descriptions. Providers decide whether that declaration
is authoritative; bitrate units and filename/locator text never become byte sizes.

`MediaProvider.item` supplies passive presentation metadata; `playbackItem` is an
explicit playback/version-discovery operation that may cause server probing.
`MediaVersionInventoryLoader` gives an open picker an owner/source/target identity
and that explicit action, rather than treating a sparse cached list as complete.

Playback version prompting and series memory are independent profile settings.
`versionSelectionMode` stays unanswered until first multi-version playback or a
Settings choice; `rememberVersionPerSeries` defaults on. Legacy `rememberChoice`
decodes as `automatic`. `VersionPreferenceStore` reads the live playback policy
from its own namespace, so all existing request/detail resolvers honor the toggle
without another unscoped preference. Automatic resolution never writes a memory.
`serverOrder` selects the first non-external version in the selected server's
fresh inventory, without quality ranking or remembered movie/series choices.
Explicit file selections still win. The opened item's files precede discovered
same-server editions; other accounts remain separate. Manual picker ordering and
download recommendations are unchanged.
Transient `explicitVersionSelection` distinguishes a manual file choice from
`explicitSourceSelection`, which can also mean a pinned server/library/edition.
Source-only pins must not freeze a recommendation across inventory refreshes or
the first-use mode choice.

`SeriesTrackPreferenceStore` retains its existing profile-scoped storage key for
compatibility, including profile transfer. It stores series audio/subtitles,
movie audio, and explicit movie/series `VideoZoomPreference` choices. Only zoom
keys include the device type. Legacy unscoped zoom is ignored because its origin
is unknown; audio and subtitle keys remain shared. Zoom is a
typed mode plus a clamped Custom percentage, never a detected picture rectangle.
Missing zoom fields in older records leave track memory intact; automatic defaults
and temporary capability fallbacks are not saved. Invalid stored data is logged
and preserved rather than overwritten by a later preference write.
Normal is the initial zoom on all platforms. Unversioned Auto-crop choices decode
as Normal without changing audio/subtitle memory, other modes or framing parameters.
Newly encoded zoom preferences carry a schema version so explicit Auto-crop opt-ins
survive subsequent loads and profile transfer.

## Artwork and profile presentation

`MediaItem.artworkReferences` supplies library artwork: server URLs and local
sidecars. Known external URLs stay on the item with their provenance, but are
offered separately by `metadataArtworkURLs`. `ArtworkRouter` considers these
cached candidates only at their enabled provider's current rank. Unattributed
legacy enrichment is not a library fallback. Local selections must not relabel
an external URL's provenance, and neither artwork preference nor provider order
changes playback identity or server authentication.

`seriesArtworkReferences` excludes episode stills and tries genuine series
sidecars before remote series fallbacks, including on landscape surfaces.
Spoiler-protected cards use `protectedSeriesArtworkReferences` to also reject
resized copies of the episode frame. Widget snapshots apply the same filter
after combining library and online candidates, before reading cached images.
Online-first presentation remains the shared renderer's responsibility.

Multi-role consumers pair their library-reference ladder with
`ArtworkRouter.artworkURL(for:placements:)` (or the ordered `MediaArtworkSource`
initializer). Only an explicit `.episodeThumbnail` placement queries episode
stills; series-only surfaces retain `seriesArtworkReferences` and use
`[.detailBackdrop, .seriesPoster]` for external lookup. A missing backdrop can
therefore fall through to a source-qualified poster without bypassing provider
order or enablement.

Recognized physical folders carry an optional `ArtworkLookupSubject` from the
catalog. It supplies artwork query identity only: the folder's ID, kind, title,
provider route, and artwork-account ownership remain unchanged. Unqualified
folders never use title-based artwork lookup. Collage candidates retain their
items alongside library references, and collage caches include current
presentation/provider policy before reusing a composed image.

New profiles and existing profiles adopting card labels inherit App default:
ordinary browsing/Home labels are on, with Showcase and series-artwork exceptions.
The legacy default-off Home flag does not become a new override; a legacy opt-in
still does. Unversioned Home-only off configurations matching the old automatic
migration reset to App default, including its original boolean format. That
ambiguous shape cannot distinguish an old default from an old manual Home-only
choice. Explicit show/hide presets and other per-view customizations, including
Mixed choices, are preserved.
`homeDefaultVersion` travels in the label payload, so subsequent Home-only opt-outs
survive reload, profile switching, and transfer.

Synced artwork/label-setting deletions consume their one-time legacy import
even for profiles not yet loaded on this device. The separate `.migrated` store
markers remain device-local and never enter profile transfer snapshots.
Once migrated, loading these stores is read-only. Subtitle appearance model
hydration likewise does not save or broadcast its loaded values: profile
activation must not re-persist unchanged preferences on the main actor.

## Device-local playback buffering

`PlaybackReadAheadStore` keeps the on-demand buffering preference on the current
device, outside `PlaybackSettings` and `ProfileSettingsTransfer`. Profile changes,
sync and transfer must not overwrite this local storage/network choice.
Missing or invalid values use `PlaybackReadAhead.default` (Automatic); invalid
persisted values are logged without their contents.

## Season request status

Pending and processing seasons share the Requested label and clock icon and
count together in summaries. Only confirmed pending requests add “Awaiting
Approval”, never a local submission awaiting its first refresh. A summary
adds the qualifier only when all active seasons need approval.
An approved request awaiting a known future
premiere uses Requested · Unreleased and a calendar. `SeasonRequestPresentation`
and per-season statuses share the calendar-day policy, independent of the release
badge. Pending approval, missing dates, release-day/past premieres, failures,
declines, library coverage, and download-queue evidence never claim that release
is the only remaining wait. Seerr's existing TV detail response supplies the
premiere date; this presentation needs no additional metadata requests.
TV and touch heroes use "S1 Requested · Unreleased" to keep the confirmation and
release state in one label. Mobile detail heroes move secondary actions into
the existing overflow menu before falling back to primary buttons above a
wrapping row of the secondary icons.
That stacked layout restores direct access to the icons, keeping a menu only
for source/version selection or file browsing; the status does not gain a subtitle.

## Watch-state replay identity

New shell watch intents carry `WatchMutationServerScope`: the originating Plozz
profile and stable account/server/user identities, including the existing Plex
Home binding. It contains no credentials or process-local token revisions.
Runtime validation must also confirm that the selected Plex viewer's credential
is actually installed before resolving its provider.

The reconciler uses the existing delivery-authorization checks before dispatch.
An unavailable server viewer defers the intact mutation without consuming its
retry budget; it can resume when that viewer returns, including after relaunch.
Server-user scope separates coalescing/clocks, live-session guards and UI replay.
It does not replace the separate, deliberately non-restorable authorization
requirement used for consent-gated library-channel completion.

Scoped mutations use a version-2 ID envelope so older readers reject them rather
than ignore an unfamiliar identity field. Removing or altering that requirement
also fails decoding. Legacy unscoped mutations remain readable under their
existing behavior. They are not retroactively stamped with the current
server-user scope: their historical viewer cannot be reconstructed.

## Where to look first

- `MediaProvider.swift` — the protocol that defines every backend.
- `ProviderRegistry.swift` — how features resolve a provider from a session.
- `AppError.swift` — the single error currency used everywhere.

## Skip-marker coverage

`SegmentPlausibility` is the single coverage policy every skip marker must pass,
whatever its source or kind:

- a marker may cover at most half the known runtime (a skip leaves most of the
  item playable);
- only an opening (`intro`, `recap`) may begin inside the opening region; every
  other kind must start after the opening has finished;
- an opening may not reach the final frame.

`normalizedSkipMarkers` applies that policy, then coalesces directly abutting
same-kind pieces (servers split intros at chapter boundaries), collapses exact
duplicates, clamps to the known duration, and keeps windows with a real gap
separate. A marker that fails the policy is absent entirely, so no button,
automatic skip or Up Next window is ever built from it. Runtime-coverage rules
live here so provider, community and player paths cannot drift apart.
