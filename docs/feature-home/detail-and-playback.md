# Detail and playback selection

[Home task map](../../Sources/FeatureHome/README.md#where-to-look-first)

## Selection ownership

| Boundary | Owner and contract |
| --- | --- |
| Open a detail page | `DetailOpenEnvironment` supplies both shells with one factory and a fenced opening resolver. The resolver hydrates the native subject before applying the shared source policy and current resume context. |
| Loaded detail and source state | `ItemDetailViewModel` owns provider results, enriched sources, watch-state refresh, and source-switch fencing. `playbackSources` supplies current stamped state for single-source mobile pages; an opening card is not a second ongoing authority. |
| Picker and Play decisions | `DetailPlaybackSelection.resolve` composes the existing source, version-list, and preferred-version rules into an immutable `Resolution`. TV item detail and mobile picker, Play, and preparation paths use that same composition. |
| Provider-native playback identity and resume | `MediaItem.retargetedForPlayback` owns account/item/file routing and cross-source resume reconciliation. Picker IDs are not provider media IDs. |
| Live account/locality routing | `AppRuntime.PlaybackSourceSelection` remains outside feature core. A detail resolution neither authorizes playback nor replaces the normal inventory/admission gates. |

Mobile Home and menu navigation keep the tapped movie's native ID when
preselection finds only a different membership ID on the same account.
The detail resolver still ranks the available copies. If an automatically
selected movie ID returns Not Found, detail can retry the
tapped, validated movie on the same account once. The missing ID stays out of
that page's source picker and playback choices. Explicit editions, unverified
discovery IDs, and authorization failures never trigger this fallback.

`Resolution` is a synchronous value, not retained observable state. Recompute it
from current inputs at activation. Its `playItem` is computed only when needed;
rendering picker options does not construct a playback item or reconcile resume.
Source/version overrides remain visit-local view state. Selecting another source
still clears the version override, invalidates preparation, and invokes the
model's existing fenced source switch. Preference persistence stays in the
profile-scoped version store.

Version lists on iPhone, iPad and Apple TV keep the provider's file order,
including after a fresh inventory loads. Same-account editions keep their files
together, with the opened item's list first. File size and automatic or remembered
selections do not move a row. Locally grouped share files and synthesized
single-file editions have no server version list and retain their stable fallback order.
For a single episode, Automatic prefers files labeled with its series, season
and episode, or a numbered filename matching the episode title, then matching
season/episode numbers alone. A filename outranks a conflicting provider label.
After remembered choices, prefer plausible file sizes and measured tracks
over sparse estimates at the same resolution, then device quality and provider
order for ties. Without a positive episode match, normal ranking still applies
but Automatic will not guess another episode during recovery.
First from Server bypasses this matching and follows provider order even
when recovering from an unavailable file. Manual picks never switch files.
On Apple TV, the detail and Play pickers open on the first row even when a
different file is checked. Focus alone never changes the playback preference.
In the Play list, Back cancels from any row. The bottom edge fades while more
files remain below, unless Reduce Transparency is enabled.

Platform inputs deliberately differ: TV item detail uses the model's picker
sources; mobile uses `playbackSources` and enriches episode metadata on the same
paths as before. Mobile's runtime best-source adaptation remains after the shared
resolution. TV `SeriesDetailView` first resolves its actual episode and uses that
episode's sources/account with the existing version and routing primitives. It
does not pass the show's source inventory through the movie selection path.
Series resume comes from the current selected provider, not an ordinary card's
cached episode.

## Consistent navigation

On a person page, **Known for** and the owned-library shelves use the same
credit. A matching catalog ID connects translated titles without changing the
library item that opens. Catalog names follow the display language with English
as fallback; custom library names and server artwork stay intact. Returning to a
person page resumes an interrupted catalog lookup without reloading owned credits.

Ordinary Search, Home, Continue Watching, library and recommendation navigation
use the same source-ranking policy. A library origin identifies an otherwise
untagged seed's account; it is not a source preference. Equivalent sources use
stable account/item ordering after the normal availability/locality/quality
rules. An episode card supplies its parent series identity, never an override
that forces its stale episode onto the hero or Play action. The hydrated series
owns the title, synopsis, genres and ratings; current provider resume owns the
playable episode. The tvOS carousel's More Info action is an explicit exception:
it opens the series with the advertised episode selected for Play.

Runtime detail preselection preserves an episode or season together with its
provider-local parent IDs; only the resolved parent enters ordinary series
source ranking. Direct playback still selects the best playable child copy.
Switching sources resolves the season's parent on the newly selected server,
even when both servers use the same numeric season ID. On Apple TV the episode
browser can take focus as soon as it starts revealing, never while still masked.
Opening hydration preserves populated source versions ahead of membership-only
index refs and applies fresh native stream facts without inventing playable
versions for series containers. Cold discovery-to-library recovery uses the same
deterministic policy as native navigation.

Discovery openings restore their language-qualified snapshot immediately and
overlap external metadata with the library-ownership probe. Native adoption
cancels speculative metadata without waiting for it, and source-generation
fences prevent late external results from replacing library details. Cancelling
the opening also cancels that speculative request. Newly enriched catalog IDs
still trigger an ownership recheck before external artwork is released.

Explicit episode information, season navigation, edition opens and server/version
choices remain deliberate exceptions. Provider-local child IDs stay on their
owning account. A fresh alternate response must agree on item, account, kind and
non-conflicting catalog identity. Source errors remain visible; an unavailable
explicit source is not silently replaced.
An explicit source switch retires any opening retry retained during a cached
outage, so a later language refresh cannot restore the original automatic choice.

Changing the app language refreshes retained detail models in place. Old work is
cancelled and fenced, native metadata is restored before gap filling, and season
loads remain usable. This preserves navigation and native server text; it does
not translate a server's existing English synopsis. Language-aware external
metadata and snapshots cannot reuse another language's text.
Applicable TMDb, TheTVDB and Wikipedia translations are tried before
English/original text fills remaining gaps. Wikipedia biographies follow the
matched person's language link without weakening namesake checks; existing
server biographies remain authoritative.
Existing discovery-feed titles and descriptions may be replaced by localized
external metadata; the original feed remains the fallback. Known externally
attributed share text gets the same per-view refresh without rewriting shared
catalog records. Native, NFO, filename and unknown-provenance text stays protected.
Home discovery requests and persisted hero selections include regional/script
language identity, so switching languages triggers curation on both platforms.
Interrupted season requests restart without requiring a selection change.
Account/language-scoped snapshots race opening hydration and can fill sparse
seeds during transient outages. They never mask rejected authorization or a
conflicting source identity.

`ContinueWatchingDetailsInteractionTests` compares actual mobile Search and
Continue Watching navigation using French native series metadata and a stale
episode card for both Jellyfin and Plex. Its expected page uses the series
synopsis and current provider resume episode. The shared-model regression also
compares multiple source accounts with different provider-local IDs.

`LiveDetailConsistencyTests` is an opt-in, read-only production-provider matrix
for Jellyfin, Plex and Emby. It compares Search, library and episode-derived
details, current resume, explicit child navigation, and retained language reloads.
Bounded catalog samples additionally compare several movies, shows and episodes
across up to two libraries per media type, including season rosters and unchanged
watch state. Each provider sample must cover at least three movies, two shows and
four episodes; an unavailable or undersized sample fails rather than silently
claiming broader coverage.
A combined Jellyfin/Plex case passes a real merged episode through runtime
preselection before opening its parent and changing sources. Public TMDb checks
cover French episode metadata, language-isolated cache reuse, and English release
aliases resolved into French metadata. Opt-in TheTVDB and Wikipedia checks compare
actual English, French and German descriptions and biographies. These are live model checks, not rendered
navigation or physical-device playback evidence.

The tests reuse the [live Home broker contract](home-rows-and-loading.md#opt-in-live-data-row-verification)
and read-only HTTP guard through `LiveHomeReadOnlyAccount`, including production
account tagging on raw provider results. Add `/emby` with the same configuration
shape and `/metadata` returning in-memory `tmdbBearerToken` and `tvdbAPIKey` values
from the built app's configuration, not the minimal XCTest host. Credentials remain
private; the broker and owned simulators must have bounded lifetimes. An opted-in
run must execute every requested case without skips.

`DetailPlaybackSelectionTests` covers the composed result, including colliding
account/item/file IDs, same-account editions, removed sources, container/episode
separation, and equivalence to the prior composition across automatic/server-order
modes and explicit choices. `EditionDetailSelectionTests` retains remembered
choice and profile/account coverage. `ItemDetailViewModelTests` retains asynchronous
source-switch fencing and verifies the composed Play target after refreshed and
cleared single-source progress. These checks complement platform builds; they
are not physical-device playback evidence.

`DetailSelectionInteractionTests` complements those model checks with real
detail views and native remote/touch input on TV, iPhone, and iPad. The fixture
uses distinct provider item IDs and colliding file IDs: movie and series tests
switch from Plex to Jellyfin, choose the smaller version, then assert the exact
account/item/file delivered by Play. The series handoff must be an episode,
not the show. A single-source movie also exercises actual background/foreground
refresh twice, verifying advanced and then cleared resume positions at the next
Play. The fixture shortens the refresh threshold to one second; it does not
change production timing.

On TV the receipt comes from the production view's `onPlay` callback. On mobile
it comes from the registered provider's streaming request, including start
position, after normal account routing and player presentation. The fixture
disables resume rewind and deliberately returns a playback error after recording
that request; the test closes the real player and checks the receipt. This
verifies UI-to-playback handoff, not media decoding or external-player launching.
Run the class in `PlozzHomeFixtureTests` (`PlozzHomeRemoteTests` target) or
`PlozziOSInteractionTests`, using the [safe simulator routes](../testing-policy.md).

## Related loading

Library-only Related rows use the active profile's identity index to locate a
native copy, then fetch that item from its owning account instead of searching
every server by title. The fresh response must agree on item, account, kind and
strong catalog identity; native titles, artwork and watch state remain intact.
Missing, stale or unavailable index entries fall back to the existing verified
search. Index membership alone is not enough to display a synthetic library card.

Ownership considers only active accounts and enabled libraries, in both display
modes. The index retains each copy's library from its scan; fallback searches
pass the account's own exclusions to its provider. Unknown library provenance
cannot establish ownership on an account with disabled libraries. A discovery
recommendation without an eligible copy remains external, rather than disappearing.

Plex, Jellyfin and Emby fetch known copies in exact-ID batches scoped to the
authenticated account, including when several accounts use the same provider.
Silo, shares and other providers without the optional `LibraryItemBatchProviding`
transport retain individual lookups. A partial, failed or invalid batch retries
only the affected candidates individually before falling back to verified search.
Raw item IDs never identify an account or combine different servers' responses.

At most six batch/individual lookup or search jobs run concurrently, with a 24-candidate budget and
twelve distinct displayed results. Known indexed copies reserve display slots,
so a full indexed row does not initiate searches for unused later recommendations.
Fast rows appear together as soon as matching finishes. When a lookup stalls,
both shells publish verified matches in recommendation order at 400-ms intervals,
even if no other server responds. A full row can appear sooner. A late
higher-ranked match can move ahead of earlier results. Posters load independently.
The detail model owns cancellation, including native lookups, and resumes an
interrupted row when returning. Cancelled recommendation responses do not enter
the public cache. Discovery's external-inclusive mode remains network-free after
recommendations, using the index only.

Seeded movie/series pages prepare public recommendations alongside their initial
detail fetch, without starting private library reads. Fresh detail consumes that
work only when the complete recommendation key still matches; identity changes
cancel it and resolve the new query. Failed/cancelled opens discard unconsumed
preparation. Series Related loading starts after fresh detail, not after seasons.

Recommendation caching does not cache private library metadata. A new detail
loader still verifies native copies; cached public recommendations cannot promise
zero network or immediate cold-provider responses. See the controlled
[Related loading measurements](../performance-lab.md#related-loading-while-scrolling)
for timing scope and scrolling limitations.

## Pending primary action

On Apple TV, the Play menu builds disc and external-player actions in a separate
view. Keep the selected item out of the inline menu's stored layout: duplicating
it through the nested hero can exhaust the main stack before the page appears.

During an interactive return, detail follows the finger. A hero or poster
zoom returns to the tapped artwork at Home's current scroll position.
With horizontal navigation bars, the system Back button fades in place;
Home’s profile and audio controls still scroll away with its content. Only the
page that owns the trailer displays video. Home does not restart its carousel
or claim playback until the return finishes. Cancelling leaves the detail
trailer playing and restores Back.

On iPhone, the detail artwork uses Home's responsive portrait height and mirrored
continuation, with the title at its lower edge. Metadata and actions grow below
the artwork; they must not be squeezed into its fixed height. Series seasons
remain directly below the complete header. Cast & Crew precedes Related. Related
renders only real results, including short rows, without a speculative skeleton.
Its request still starts during page entry, not when the row scrolls into view.

Compact series pages reserve the facts, synopsis and badge rows when opened
from a sparse episode card. Reserve the trailer slot from first paint so a late
trailer does not move Play. If no trailer is available, remove the slot from
action fitting so the remaining buttons use normal spacing.

On a portrait-to-landscape player presentation, the last portrait frame covers
the page's layout change until presentation ends.
Playback prepares during rotation. Reveal the player only once the scene and
window agree on its orientation and geometry. The player owns a single Close
button through loading and transport startup; the transport reserves its space
and waits for window insets before drawing the adjacent controls.

On phones with a vertical bar, freeze the landscape player before dismissal
changes the camera-safe corner. Slide that frame over the original portrait
page until the bar edge and horizontal insets return. Never reuse the page
across windows, profiles, or authorization changes. Check the entire slide:
settled Home frames alone cannot detect a temporary change in card width.

The native zoom or push is the mobile detail entrance. The title or ready logo,
synopsis, badges, actions, and rows appear as soon as each is available, without
an extra fade, slide, or stagger. The plain Play button fits its icon and
label; a progress bar or episode number takes space only when displayed.
Cached metadata does not wait for live artwork-source resolution.
Artwork handed off from Home or ready on the first frame displays immediately.
Reopening a title from any mobile row can reuse the detail backdrop that actually
painted on its previous visit, while that bitmap is resident. It does not need
to wait for live source verification or substitute the row's poster. The replay
is scoped to the current profile, server access, title, artwork policy and shape;
ordinary row browsing does not download every title's full-size hero.
After a relaunch, a visible Home row card that opens detail checks for a
previous visit in the current profile, server and language. On a match it
prepares the detail-size preview and wordmark before the tap, using the
existing artwork caches. An episode card prepares its parent show's hero.
Navigation never waits for this work; if the card is tapped before the
artwork is ready, the normal late-artwork reveal still applies.
If the page opens without a usable bitmap, the first artwork and its reflections
fade together over 350 ms, starting no earlier than the end of navigation.
Reduce Motion shows it immediately. Later enrichment and optional sections
do not replay the entrance. If the logo is still loading, its space stays
empty; the logo itself fades in when it arrives, without delaying Play.
Row reopens can also reuse the title logo previously displayed for the same
profile, source and compatible artwork lookup. Continue Watching also reuses a
matching logo its landscape card has already displayed or prepared: a movie
opens with its own logo, an episode with its parent show's. A sparse opening
record can preview that scoped logo without starting a lookup; a conflicting
source or provider ID cannot. A known schedule badge appears
with a ready logo or text title. If the logo is late, the badge reserves its
space but stays hidden until the fade finishes. Reduce Motion skips that wait.
On a quick reopen, the series can show its last unexpired premiere or cadence
without waiting for the saved schedule to reload. A thinner record for the
same confirmed show does not restart the logo fade or hide the badge.
A conflicting identity cannot reuse the logo or announcement, and a confirmed
empty schedule clears the announcement.

tvOS detail entry keeps the real primary action focusable while its play target
loads. An early press queues one activation, replacing the icon with a spinner
without resizing the button. Readiness consumes that intent once through the
normal playback callback; a pending series request opens the normal season
chooser, never a bulk request. A fresh Select during the cinematic entrance
queues only while the target is unavailable. A ready action finishes the
decorative entrance immediately rather than waiting for its animation or artwork;
the opening press, cancelled presses, and return-transition input are not replayed.
Leaving/covering the page, scene inactivity,
profile/request-identity changes, explicit source/version changes, or entering
the episode browser cancel the intent. Failed/empty resolution clears it and
retains the existing error/retry presentation. Late episode resolution must not move focus back from a
secondary action the user selected. Request/status actions retain the same
leading-entry preference, and returning from a child preserves source focus.

## Request status

Movie request statuses in Home and detail heroes use the same
`Requested · Unreleased` wording as season requests. This is an approved request
with a known future release day, not a prediction that downloading will start on
that day. Confirmed pending requests show `Requested · Awaiting Approval` with
the same clock. On iPhone and iPad, the movie hero shows just `Requested` if
the full status would wrap. VoiceOver retains the full status.
Local submissions stay `Requested` until confirmed, and approved
requests drop the approval qualifier. Library availability and reported
queue activity take precedence, including queue items with no measurable progress.
Release days use the viewer's local calendar day, and missing dates are not guessed.
The UIKit and SwiftUI hero renderers share the localized status and calendar symbol.

On iPhone and iPad the season request icon appears only after
Seerr coverage and any required local episode checks resolve. These checks stay
off the browsing path and never block the page. On iOS 26 and later, the native
toolbar expands its shared glass around the late request icon. On a vertical
toolbar, Downloads stays at the top of the action group and Season Requests
appears below it with the native insertion animation only. Horizontal toolbars
keep Season Requests before Downloads at the trailing edge. If coverage
arrives during a navigation push, only the toolbar insertion waits for native
entry to finish. Returning to the same page does not replay the entrance.
Reduce Motion skips it.

## Inventory failures

Playback inventory failures on automatically selected TV sources use the existing
untried-account failover before constructing a player. Every replacement still
loads authoritative inventory; explicit selections, cancellation and revoked
presentation scope never fail over. An unavailable unselected edition is logged
and omitted from the current picker rather than blocking a confirmed primary.

The shared version gate and detail/episode inventory enrichment emit bounded,
failure-only `plozz-preparation-1` records to Recent Activity. They identify the
request stage, elapsed time, HTTP/network failure, safe decode field/type, and
inventory validation reason. Identity checks name the mismatched dimension, not
the item/account values. The existing Send Recent Activity action includes these
records on both platforms; error dialogs, playback routing and timeouts are unchanged.

## Version inventory

- **Version inventory** — Version is offered only with at least two
  known choices on both platforms. A provider's ability to discover more files
  is not itself another choice. Home rows, rotating heroes and passive episode
  badge enrichment use presentation metadata, never playback inventory.
  After 750 ms on an active detail page, Jellyfin may start one read for the
  unambiguous movie or resolved episode behind Play. It skips indexed single
  files, records without a catalog revision and busy servers. Leaving the page,
  changing targets or losing authorization cancels the reader. An admitted
  server request retains its slot until completion, so Play can still join it.
  Preparation alone never publishes choices, errors or a no-stream state.
  Publication is fenced by the current source and the picker task's cancellation;
  later sparse metadata cannot erase authoritative file choices. Same-account
  alternate files use the same sequential discovery as the Play gate.
  Failure keeps browsing available but never authorizes playback: Play runs its
  own strict gate. Jellyfin can hand a recently validated multi-file inventory
  to Play once after confirming the viewer's catalog revision; it always
  negotiates the selected source afresh. Providers with complete detail inventories incur no extra fetch.
  Series heroes enrich the playable episode's ordinary metadata. Explicit
  mobile source/version actions use that episode even while
  the hero shows the series' artwork and description, matching tvOS. Choosing a
  version therefore remembers the episode/series preference, not a container file.
  Apple TV checks a Jellyfin movie's `.strm` pointer on the active detail page
  before offering Play. A catalog entry with full access is not a stream. The
  shared Play placeholder holds focus but ignores presses during lookup.
  A network failure offers retry.
  When Jellyfin confirms there is no video, Apple TV hides the movie's Play
  and version controls, leaving trailers, Watchlist and other servers available.
  Regional release information, when known, appears in a nonfocusable capsule
  in place of Play. Release dates never block a playable copy.
  Other detail flows retain the `No streams found` retry action after explicit
  version discovery. It rechecks the selected source without
  starting playback; successful recovery restores Play. This page-local result is
  scoped to the active server and episode, not inferred from timeouts, missing
  metadata or generic source errors. Retry failures remain visible and secondary
  mobile actions continue to overflow before the primary label is squeezed.

## Playback preparation

- **Version lists for Jellyfin** — A settled movie or episode asks its server for
  the version list before Play, on detail pages and on the Home hero. This is one
  item read plus `PlaybackInfo`; it opens no playback session, yields to an
  in-flight or rate-limited server, and Play joins or reuses the result. Leaving
  cancels it. Detail pages wait 250 ms and the hero 500 ms, so passing by costs
  nothing. The hero uses the server copy Play would route to. Its first slide,
  and any slide the viewer pages to or interacts with, qualifies. A slide the
  carousel reached by itself doesn't, so an idle Home never costs a lookup per
  slide (`HeroUntouchedSlide`). A series or season prepares only once its episode
  is already known; preparation never walks seasons to find one.
  If the selected movie returns only an unavailable placeholder, Home drops
  Play and keeps the detail action. A missing revision on a movie pointer
  still permits this idle check, but not file reuse. A skipped check or network
  failure does not establish unavailability.

- **Start of the file for Jellyfin** — One second after that list arrives, the app
  fetches the opening of the file Play would choose, up to 8 MB. Play then opens it
  from memory, or takes over a download still running. `PlaybackVersionDecision` makes
  the choice for both, and the address leaves out the playback session so the two
  match. Nothing is fetched when Play could open something else: a quality limit or
  forced conversion, another player, a download, a version the viewer still has to
  pick, or another edition on the same server. iPhone and iPad also skip it on
  cellular and in Low Data Mode. `PlaybackFileWarmer` owns the download, not the
  page, because Play ends the page's work. It keeps only the latest title and drops
  it when the profile or accounts change.

- **Bounded detail playback preparation** — The visible, active detail page may
  prepare one already-known WebDAV file after a 750 ms dwell. Movies use the
  resolved server/version; series use only the hero's resolved playable episode,
  not the displayed series container or every rail card. A versionless episode or
  raw movie qualifies only when ProviderShare's canonical physical-file ID proves
  its exact relative path; a logical title ID or synthetic presentation version
  alone is never that proof. Ambiguous or unauthorized selections do no work. Multi-version preparation
  additionally requires an explicit exact selection and automatic version mode.
  HTTP(S) network-share accounts and `networkFile` locators are both required;
  other providers and SMB/SFTP/FTP/NFS shares are not implicitly WebDAV.
  This approved exception uses `MediaProvider.playbackPreparationLocator`, not
  full `playbackInfo`: it cannot inventory/materialize sidecar subtitles or mutate
  watch state. It does not call `loadPlaybackVersions`, discover alternate
  inventories, instantiate an engine, or add another stream-facts probe.
  Preparation uses the item's already-loaded resume position (zero when absent);
  nonfinite or negative positions are ineligible. Progress changes supersede the
  old candidate without fetching watch state. Resume/Start Over still choose the
  actual playback time, and may reuse a valid file cache prepared for another time.
  The shared `FeatureHomeCore` coordinator checks live profile, authorization,
  account, server-user and credential identity around awaits. Source/version/
  episode changes, covered pages, inactivity and disappearance cancel work, with
  a 30-second preparation deadline. Background failures are logged without
  credential-bearing descriptions or user error sheets.
  A deliberate exact Play handoff retains an in-flight or completed reservation
  in the shell and asks optional preparation to yield while the normal
  resume/version/admission gates run. Profile/auth changes still
  evict it; abandonment is bounded by the resolver's 30-second TTL. Play must
  freshly validate and claim the exact locator, and a different choice plays
  normally without borrowing the prepared file. Preparation is an optimization,
  never authorization or evidence that playback succeeded.
  Performance reports must separate cold starts from detail-prepared starts and
  include dwell/byte costs; sub-three-second tap-to-play is not a cold-start claim.

## Item detail

- **Item detail** — `ItemDetailView` + `ItemDetailViewModel` and
  `DetailHeroView` / `DetailExtrasView` render the cinematic full-bleed
  backdrop, logo, overview, ratings, cast, and Play/Resume button. Works
  for movies, episodes, and people.
  Home and detail Play/Resume buttons use the compact `S1 E22` episode label on
  TV and mobile. Episode metadata elsewhere retains its existing punctuation.
  Explicit episode entries retain that episode as the hero's watched-action
  target. The opening card selects identity, not ongoing watch state: TV and
  mobile resolve the loaded episode with live resume data, never reapplying the
  original card's watched flag after a toggle. A returned season keeps the
  local playback checkpoint if the server still reports the old episode state.
  Completing an automatically selected episode releases Play to the next one.
  Playback resume reconciliation excludes sources of another media kind. A
  series page's source inventory must not clear its hero episode's saved position
  or contribute the show's watched state; eligible episode sources still use
  the shared cross-server resume policy.
  An episode's show breadcrumb is a single native button showing only the show
  title and chevron, without a background or border in either focus state.
  Play takes initial focus when available; Up then reaches
  the show, preserving its source account and season. Episodes without Play
  keep the breadcrumb immediately eligible for focus.
  Page ownership is identity-based, not an appearance-callback counter: repeated
  appearances and late departures cannot hide a different detail or give it the
  previous movie's trailer. A confirmed cancelled cinematic Back restores the page that
  remains on the real navigation stack, removes its cover/input guard, and keeps
  its controls focusable. Older transition completions cannot finish a newer pop.
  On Apple TV, the resting movie hero fills the screen without a row heading
  or artwork peeking in. Initial focus on Play or Resume must not move the
  page. Down during a movie push starts the reveal as soon as the destination
  mounts. If Extras is pending, focus its loading card, then hand off to the
  first available row after the column lands. The loading card's removal
  must not send the page back to Play and replay the reveal. Up cancels the request. A
  pending row must not send focus to Cast or About. Further vertical moves
  during the reveal use the focused card's
  final position, not its position partway through the hero animation.
  Down reveals the same centered logo (or
  title) as a series. Extras, Cast & Crew or Related leads according to what
  is present. Short rows keep their natural height. Moving deeper scrolls
  normally; returning to the first row restores the logo above it.
  When Cast & Crew leads, returning from Related through the hero and pressing
  Down again keeps the page pinned while the cast slides into place. Two quick
  Down presses land Related at the same height as two separate presses.
  On Apple TV HD and first-generation Apple TV 4K, Core Animation moves
  the movie hero, backdrop and rows together. Focus uses the destination
  layout immediately, even when another press interrupts the animation.
  Left and Right keep the page at the row's landing position, even when
  neighboring titles, names or roles wrap to different numbers of lines.
  Up retraces the opening path in 0.6 seconds, slowing early for a gentle landing.
  Format badges and the source menu that arrive during the transition move
  with the hero, even when Up interrupts Down.
  The row stays opaque and travels below
  the screen without a moving mask or a crossfade over the hero.
  Extras prefer the clip's own images, then try the current library title's
  landscape art, backdrop and poster without changing the playback item.
  Returning to a retained page restores its cached artwork palette without a
  second crossfade after the cinematic cover lifts. Ordinary artwork changes
  still crossfade, and hidden pages still release their displayed-artwork owner.
  The bounded debug handoff journal records page membership, return outcomes,
  and hashed trailer ownership so an intermittent failure can be inspected
  without restarting the affected app.

## Series

- **Series** — `SeriesDetailView` + `SeriesResume` provide one stable
  series header, focus-driven season tabs and an episode rail. On TV and mobile,
  the header describes and rates the show, not the selected or resume episode;
  missing series metadata never falls back to episode prose or scores.
  Home, library, Search, Related, Continue Watching, season/context-menu and
  deep-link entry retain their episode/season selection without changing that
  subject, including the first paint while parent metadata is loading.
  Media-share episode cards keep their local NFO plots. Opening a season
  fills missing plots by exact series ID and episode number, in season batches
  rather than one request per card. TMDb can supply localized text; TVmaze
  supplies English episode summaries. Changing language keeps the episode list
  and its local plots in place; only online descriptions are fetched again.
  This never delays browsing or Play.
  Episode descriptions stay in the browser; explicit Episode Info pages retain
  their own synopsis and ratings. On Apple TV, Episode Info uses the same
  prepared thumbnail as the rail, including series art in spoiler-placeholder
  mode. Play/Resume, versions and watched
  actions still target the selected episode, while Watchlist and Trailer target
  the series. No series-versus-episode setting is needed.
  Season lists publish independently of the server resume lookup on both
  platforms. "Go to Show" retains the episode's season and can load its rail
  while resume is pending; entries without an explicit season still wait for
  resume before settling the opening episode. A failed initial show request
  exposes the existing retry state instead of leaving a bare seed loading.
  Refresh failures retain a previously loaded season list.
  On tvOS, opening an individual episode from Home or Search starts at the hero
  with Play focused, just like opening the show. The episode's source, season,
  and prepared rail target are retained; the rail does not claim initial focus
  or bypass the cinematic entrance. Returning from a child page retains the
  existing focus-restoration behavior rather than claiming Play again.
  Series with loose episodes but no season tabs retain the same browser-stage
  spacing, so the Episodes heading cannot overlap the resting hero action.
  Enlarged episode captions grow the rail downward. They do not center taller
  cards across the upper rail edge or move the browser's focus anchor.
  Episode-rail re-entry measures the remembered card before revealing it.
  An already-visible card keeps its horizontal position instead of snapping to
  the leading edge when focus moves to Seasons, the hero, or lower details.
  Ratings and Details count as leaving the browser, so returning restores its
  full vertical stage without replacing the browsed card with a loading slot.
  Direct returns from a lower row to an episode restore that stage during UIKit's
  focus handoff. A SwiftUI focus-entry scroll alone can be
  overwritten by the native card's reveal, leaving actual focus offscreen.
  The page return starts its own 0.6-second ease-in/ease-out animation immediately,
  rather than waiting for the outgoing focus effect before starting another
  clock. The scroll guard prevents a competing native reveal; a generation check
  prevents an older completion from releasing a newer return. It remains
  interruptible and applies its destination immediately
  with Reduce Motion. Leaving the browser releases its scroll guard during the
  native focus handoff, before UIKit reveals the next row; stale SwiftUI reveal
  state cannot relock the page during rapid Up/Down reversals.
  Cast & Crew precedes Related, as on iOS. Each populated rail owns a full-width
  native focus section, so Down from a horizontally distant episode reaches
  even a single cast member. First entry lands on the first listed person;
  after browsing Cast, re-entry returns to the last focused person. Without
  credits, focus can go straight to Related.
  Empty and loading Related rows add no focus stop.
  Leaving for lower details also re-arms the episode entry gate. Returning
  through a different Cast column, even while rapidly passing through to
  the hero, preserves the last browsed episode instead of remembering a
  geometrically closer card encountered in transit.
  The compact logo above Seasons fits wholly inside its 200pt slot, including
  tall wordmarks; it does not use the full hero's flexible height allowance.
  This changes only artwork sizing, not season/episode focus geometry.
  While the browser reveals, only the outer page's native scrolling is held:
  horizontal episode focus stays live without provoking a second vertical
  scroll that lifts the logo. The page restores normal scrolling when the
  reveal finishes or is cancelled. Season pills, resting episode artwork,
  loading cards, and About share the same leading keyline; card spacing stays
  on the trailing side rather than indenting the artwork.
  The shared hero/browser motion uses a finite 0.9-second curve with an earlier
  slowdown and gentle landing, including logo and backdrop parallax.
  The hero, season bar, episode column and lower rows bind to the same page
  state. Reversing direction mid-animation must not leave the column at its
  588pt resting drop while the compact logo is visible.
  A spring's logical completion leaves
  several points of upward travel after the apparent landing, even when the
  outer page never scrolls.
  Reduce Motion keeps the same resting hero placement and browser geometry:
  the resting content offset is structural, not optional animation travel.
  Movie hero focus restoration likewise skips its animated scroll under
  Reduce Motion instead of changing the hero's dimensions or artwork crop.
  When pinned navigation hides on detail pages, horizontal rows draw through
  the empty side gutter to the screen edge, including focused episode artwork.
  The sidebar's mask changes without replacing the scroll view, preserving
  browse position and restoring the normal feather when navigation returns.
