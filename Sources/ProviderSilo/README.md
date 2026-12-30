# Native Silo provider

Movie studio search uses the profile's [scoped studio facet and rule query](https://github.com/Silo-Server/silo-server/blob/82d2a3b4265292df4242058ffd04a97eb7f43ed6/internal/apiv2/catalog_items.go),
not title search. The selected facet value is an exact `studio is` rule in the same
movie library. Pages use `seek` and exact totals; a server without the facet offers
no studio suggestions.

Per-library Recently Added reads the scoped library section, not the series
catalog sorted by `added_at`. Episode and series cards keep their server order
and identity, including when a series has a separate playable episode ID.

Subtitle playback labels retain the server's track name alongside the language
and forced flag, so same-format tracks such as `French (France)` and
`French (Canadien)` remain distinguishable without guessing their region.

Plozz connects to Silo's native `/api/v2` API, not its separate Jellyfin
compatibility listener. Enter the web application's base URL, approve the
device code in Silo, then select the household profile. PIN-protected profiles
require server verification. Each connection retains that server profile's
library restrictions and watch history; Plozz profiles choose which connections
they use.

Pairing and synced enrollment send the same device label and platform, for
example **Plozz for Mac** and **macOS**. Silo controls the rest of the
[approval page](https://github.com/Silo-Server/silo-server/blob/06d028e8dfd2412ddc17ac2557e14c5d78919309/web/src/pages/ActivateDevice.tsx),
which may still refer to a TV. The sign-in poll and playback start identify
the same installation. The server's `installation_id` and selected profile
remain separate from the client's `X-Silo-Device-Id`.

Silo's [native item detail](https://github.com/Silo-Server/silo-server/blob/66b836f82a32de2fb3e5dfae6c285c19eea1096d/contracts/api/v2/openapi.json)
lists local trailer and teaser files in `extras`. Plozz plays the extra's own
`content_id`, not the parent title or `file_id`. YouTube trailers and teasers
in `videos` are external links; they never autoplay. Browsing a title does
not trigger a server metadata refresh. The trailers capability describes
per-item refresh, not a feed of upcoming movies. Discover can use another
connected Plex server's queue for a verified copy of the same movie.

Nearby-server search probes Silo's standard HTTP port 8090 on directly connected
private IPv4 LANs. It validates the native v2 system identity and pairing
capability before displaying a result. The scan is bounded and stops when the
picker closes; it never signs in automatically. Saved servers remain one-tap
choices. Custom ports, remote/Tailscale addresses, IPv6-only hosts and reverse
proxy paths remain available through manual URL entry.
Discovery URL identities and authenticated installation IDs collapse into one
picker row when their provider, origin, and base path match, including root URLs
with or without a trailing slash. Different ports, schemes, and proxy paths stay
separate. New sign-ins preserve the selected server name rather than replacing
it with an IP address; existing account records are not migrated by discovery.

Silo uses the shared server picker, authentication handoff and library/profile
setup, not a separate onboarding flow. Pairing shows the selected server, a
phone-scannable code on TV and an "Open Silo to approve" action on iPhone/iPad.
Approval continues automatically to the profile picker. PIN entry can return to
that picker without repeating approval; retrying a failed profile lookup reuses
the approved login while it remains valid. Expired codes have an explicit renewal
action. Leaving the flow cancels pending work and clears in-memory PINs/tokens.
TV approval follows the shared Plex-style QR/manual-code layout with one expiry
ring and the same sign-in code shown by current Silo versions. Profile selection uses the same avatar-row
component and scroll card as Plex server-user selection, including focus-aware
PIN indicators. These are Silo server profiles, not new Plozz household profiles.
On mobile, browser approval stays primary and manual/QR alternatives share one
disclosure instead of repeating the same instructions. On TV and mobile, setup
and recovery use the shared four-digit keypad, like Silo's Apple client. Mac
also accepts server PINs containing letters or a different number of characters.
If the saved login itself needs renewal and cannot be recovered, the keypad
returns to account sign-in. A profile lock stops queued Home and catalog reads
for that account; it does not prevent other accounts from loading.

If Silo advertises a configured public alias, Plozz keeps approval on the selected
server's documented `/activate` page, including its reverse-proxy base path.
It builds the link from the public user code, never forwards a foreign query or
follows an authentication redirect. Inconsistent/unrecognized approval links are
rejected with an address-specific message. Pending polls honor Silo's extended
expiry; canceled/consumed requests offer a fresh code. A failed start can be
retried in place, while a failed profile lookup retains successful approval.

Connection failures during polling retain the same code and approval link.
Scheduled polling backs off after a transport failure, never below the server's
interval, with at most three consecutive failed polls and no work past the
current deadline or cancellation. A successful pending response resets the
failure count. Authentication, malformed responses, rate limits and terminal
statuses are not retried. Device-start and other credential exchanges are never
automatically replayed.

The server consumes approval while minting its login session. If an approved
response is lost after that commit, a subsequent `consumed` response still
requires a fresh code; the client cannot recover tokens it never received.
Recovered transport interruptions are logged locally; only the terminal failure
enters the existing consent-gated setup diagnostic path.

Setup errors identify validation, code creation, polling, profile loading, PIN
verification, or session completion. With crash-reporting consent, at most ten
distinct failures per reporter lifetime are sent using fixed stage/reason/response
categories and an HTTP status only. No server address, response body, profile
identity, PIN, pairing code, token, or error description is included. Opt-out
invalidates retained attempts, including across later opt-in.

## Alternate connection addresses

Settings can approve another address through native device pairing, matching the
authenticated installation/account/profile before saving the alias. Only the
temporary verification login is revoked; the original rotating credential and
account identity stay intact. This does not depend on newer Silo pinned-LAN
discovery, and does not infer trust from a self-asserted public server ID.

API requests choose among explicitly approved routes with credential-free v2
reachability probes. A refresh whose route selection fails before transmission
retains its original token; an ambiguous transmitted refresh is never replayed.
Relative resource URLs use the selected API base. Server-issued signed media
URLs remain byte-for-byte on their issued origin, with the bearer added only for
approved server/session URLs. Foreign media nodes do not receive that bearer.
If Silo issues a public absolute media URL, selecting a local API address does
not silently rewrite it or move an already-playing stream.
Address-only edits preserve the existing provider's login-revision-bound playback
and subtitle grants while updating its API routes. They do not invalidate other
accounts' providers; a new credential revision still receives a new session store.
Routine account reloads also preserve an active Silo login's grants for the same
viewer, so resuming from a retained Home row can open the stream it negotiated.
Changing profiles or disabling the account does not carry those grants over.

## Server Home

Match Server imports Silo's profile-scoped native Home row IDs, headings, order
and contents, including custom rows. The lightweight `/home/layout` endpoint
falls back to `/home/sections` only when unavailable; actual authentication,
network and malformed-response failures remain failures. A row refresh shares
one fresh sections response instead of caching content across watch changes.
Single-row requests use `/home/sections/{id}/items` with the same older-server
fallback. Servers lacking both Home endpoints retain ordinary provider defaults.

Silo can retain seasonal or hide-watched rows in the layout while omitting them
from the bulk content response. Missing batch rows are checked once through
their individual items endpoint: a valid empty response is empty content, not
`notFound`. Actual endpoint errors, mismatched row IDs, and missing item arrays
remain failures; the batch is not fetched again. This omission behavior is
documented in the [upstream Home handlers](https://github.com/Silo-Server/silo-server/blob/6d1562473336738009a91475ed3f33143670c249/internal/api/handlers/home_views_service.go).

Only video cards are displayed. Disabled Plozz libraries require exact membership
in an enabled library; title matches alone never establish membership. Continue
Watching and Next Up resolve the server-selected playable episode and retain
resume state and verified parent artwork, including short offsets. A `/progress`
entry alone does not establish Home membership: it can outlive dismissal.
Shared Home composition still owns
multi-server merging and explicit Plozz profile customizations.

Within one batch refresh, enabled-library discovery, exact membership results
(including exclusions), and playable-item details are reused across rows. They
are discarded at the end of the refresh, never cached across logins or watch
changes. Membership pagination stops once the exact content ID is found, not
merely a matching title. A rate limit stops unfinished rows promptly while
retaining rows that already succeeded.

HTTP 429 establishes a browsing cooldown on the current provider client:
`Retry-After` seconds or HTTP dates are converted to a monotonic deadline;
missing or malformed delays use 60 seconds. Further browsing calls fail with
the remaining delay instead of queueing, sleeping, or replaying requests.
In-flight responses cannot shorten an established cooldown. Playback API
requests remain separate so a browsing quota cannot suppress progress or stop
cleanup; they still propagate their own server refusals. Other provider clients
and logins are independent.

Missing catalog items referenced by progress or playable Home/Next Up cards are
skipped with a secret-safe diagnostic; a stale entry cannot fail the entire row.
Only catalog-item 404s are skippable. Missing Home/progress endpoints,
authentication, rate limits (including `Retry-After`), transport failures,
malformed responses and cancellation retain their normal error paths.
Progress hydration uses at most four concurrent requests, deduplicates item
lookups within a refresh, and stops when each enabled library's requested window
is full. Missing entries are backfilled from subsequent pages with the same
cursor page size. Each library is considered before the final newest-first merge.
The [native progress contract](https://github.com/Silo-Server/silo-server/blob/3bc9e58c51970f261d41848ff411713894d53243/internal/apiv2/progress.go)
orders entries by newest update first; bounded detail loading relies on that
order. This reduces unnecessary traffic but does not bypass server rate limits.

Background identity enrichment preserves rate limits and authorization failures.
It stops admitting item requests after either refusal, cancels remaining
in-flight enrichment, and stops the account scan before another page or library.
Partial scans remain incomplete and are not persisted as a complete index.
Ordinary item-level failures remain inconclusive without hiding unrelated
successful identities. Later refreshes can retry after the provider cooldown.

These Home and device-login contracts were checked at upstream revision
`6144c45cd65ae0f49f9f3397bbc20f7e4d60a20e`.

## Contracts

- Native device-pairing protocol 2 and playback protocol 3. Check capability
  documents rather than guessing from a server version or its emulated Jellyfin
  identity. Silo is pre-release; contracts were checked against server revision
  `cbc13de10f4af28762be6777cab2f75403eade58`.
- Access tokens, rotating refresh tokens and profile-verification proofs live in
  the account Keychain entry. The raw PIN is never persisted. Refresh is
  single-flight and compare-and-set against the original login revision.
  The client conservatively requires sign-in after an uncertain refresh. The
  checked native server implementation does not consume the previous refresh
  JWT; this client recovery policy is not a claim that Silo refresh is single-use.
  A refresh proven by transport metrics not to have been transmitted
  restores the original credential for a later retry after an outage; missing
  evidence is never treated as proof. When Silo explicitly refuses renewal
  with `503 provider_unavailable` or `503 dependency_unavailable`, it guarantees
  the session is still valid. Plozz keeps the login and honors `Retry-After`
  across app restarts (one minute when absent) before the next request can
  renew it. An unrecognized 503 does not carry that guarantee.
  An exact native `403 profile_verification_required` on a library read
  asks for the saved server profile's PIN, not a new account sign-in. Verification
  is never automatically retried. Only the proof is replaced, and only while
  the viewer is authorized and the original login and credential still match.
  Silo logins are not cloned through device-to-device transfer or iCloud Keychain.
  With iCloud Sync enabled, the shared encrypted provider channel can use an
  existing login to approve an independent permanent device session. This
  requires protocol 2 with explicit `session_binding` capability. The receiver
  verifies the challenge binding, server, account, profile and non-temporary
  purpose, and never copies a profile PIN proof. Protected profiles, older
  servers and expired/revoked bootstrap credentials retain native manual sign-in
  in Settings > iCloud Sync. Cancellation revokes only the new unused session.
  The bound enrollment contract was checked against server revision
  `0b579aa6192d49d7e8e0921dde5e955ac29ce302`.
- Catalog requests use native cursor pagination and explicit `seek` windows.
  Lightweight cards inherit missing external identities from Silo's frozen
  provider-anchored content-ID scheme, so the identity index can match owned
  copies before a detail page is opened. Explicit detail fields win; an
  episode's embedded series anchor is never treated as its own episode ID.
  Those anchors are partial identity, not a complete set of provider IDs. Fresh
  catalog/search cards with explicit external IDs carry the same known identity
  set as detail ([Silo-Server/silo-server#3618](https://github.com/Silo-Server/silo-server/pull/3618)).
  Library indexing and on-demand ownership searches reuse these cards without
  a detail request per title. Unknown IDs are omitted by the server, so one
  usable explicit ID is sufficient; completeness is checked per card, not inferred
  for the server. Anchor-only, empty-ID, older-server and restored cards retain
  bounded detail enrichment to join TVDB-anchored titles to TMDB/IMDb entries.
  For tracker Continue Watching, seasons carry the series IDs already read
  from detail. This lets mapped anime progress match a TVDB-only catalog card
  without treating the season's own TMDB ID as the show's.
  The completeness hint is transient, is not persisted, and is not applied to
  native Home cards. Background identity scans space native GET attempts by at
  least 200 ms per connection. Foreground reads, playback and writes do not wait
  behind that pacing. Queued reads recheck cancellation, login identity and
  the browsing cooldown before transmitting. Local rate-limit diagnostics count
  requests and numeric advertised limits, not titles or credentials.
  Episode file resolution and coarse HDR/SDR fields fill missing track-level
  metadata for hero badges; detailed track facts take precedence. An explicit
  progress duration remains authoritative; otherwise a single movie/episode
  file's duration supplies seconds before falling back to rounded catalog
  minutes. This keeps matching tracker resumes inside the existing one-second
  runtime guard without choosing an arbitrary file from multiple versions.
  An explicit file-level `hdr: false` means SDR even when no video tracks are supplied;
  an absent or null HDR value stays unknown. Unknown audio
  channels never imply stereo or surround. Detail heroes observe source-scoped
  episode metadata separately from the rail, so a later sparse season/resume
  result cannot erase badges or restore stale progress.
  Explicit Dolby Vision/HDR10+ combinations survive profile mapping. Native
  `dv_bl_compat_id` and its presence flag distinguish HDR10, HLG, SDR, and no
  compatible base; an omitted zero with a true presence flag means no compatible
  base, while a false flag does not authorize use of a legacy numeric value.
  Profile 8 alone does not imply HDR10. The selected audio track's profile/title
  retains declared Atmos/JOC and DTS:X hints without borrowing other tracks.
  These facts reuse the detail response; no new media probes or card hydration
  requests are added.
  Progress is read through the paged, library-scoped progress endpoint; Home's
  native next-up selections are corroborated before inclusion in a restricted
  library view. Catalog cards advertise that their resume fields are incomplete.
  Explicit resume-history export supplements the complete selected-library
  inventory with that scoped feed, then refreshes only resumable item details.
  Feed entries must belong to the same account, library inventory and media kind;
  errors never become an empty successful comparison. No whole-library detail
  hydration or progress inferred from rounded catalog runtime is used.
  Versions use the original Silo file ID.
  Parent series cards already present in the Home response fill missing episode
  series posters, backdrops, logos and `Series*` identities, including episodes also returned by progress.
  The exact series relationship is checked; resume state and playable episode
  IDs are not replaced. This reuses existing responses rather than adding a
  parent lookup per card. Series-detail resume uses the same inheritance.
- Playback requests a fixed file when the server advertises that optional
  extension. Older protocol-3 servers remain supported, but a returned plan
  naming a different file is always rejected and released. Signed stream and
  subtitle URLs stay behind in-memory,
  account/revision-bound locators. A signed `st` reference is not account
  authentication: the current login bearer is added through Silo's documented
  media-element `token` query fallback only at I/O resolution, only for the
  configured origin and the exact issued native session path. Signed query
  bytes are preserved and foreign origins never receive the account bearer.
  Original-file delivery advertises Plozzigen's software codecs (including VP9),
  separately from hardware decode and native remote-HLS capabilities.
  Its delivery-scoped claims let the local player manage HDR presentation and
  select source audio tracks without requesting server conversion. They do not
  claim native HDR10+ output or apply to server-packaged streams. HLS delivery
  includes Silo's `hls` stream-container token, not only segment containers.
  The provider accepts original HTTP or HLS
  plans with a source-aligned seekable timeline; incompatible plans are released,
  not played with an incorrect clock. Refusals explain the rejected timeline,
  missing seek support, source mismatch, or unsupported delivery/authentication,
  including ordinary TV playback without explicit quality options. Raw server
  text and signed addresses are never user-facing explanations.
  Next-episode playback resolves on demand, not during the previous episode:
  protocol-3 sessions without playback activity can expire independently of
  their signed URL's expiry. Progress samples are sequenced and stop
  requests carry an idempotent stop identifier.
- External library playback uses the same validated native plan and exact file,
  including mobile conversion limits. External negotiations request
  `progress_persistence: client` so expiry/cleanup cannot invent playback history;
  supported player callbacks feed the ordinary Plozz watch-state reconciler.
  Original and HLS sessions both retain cleanup ownership. A restored,
  credential-free receipt can release the session through the original
  authorized account/profile without resolving another playback grant.
  There is no background relay or fabricated heartbeat. Media requests sustain
  the session, but a long pause can expire it; reopening playback requires a new
  Plozz play intent. API-origin media also requires a current account bearer;
  external eligibility requires its remaining lifetime and any advertised signed
  grant expiry to cover the full source duration plus five minutes for startup.
  Short-lived grants and unknown-duration API-origin media stay internal rather
  than opening a stream the external player cannot refresh. See the upstream
  [session-liveness contract](https://github.com/Silo-Server/silo-server/blob/baf9d4267043a2fa5f41f4fdebc4a175e564e793/docs/architecture/playback-protocol-v3.md#25-session-liveness).
  Downloads and scheduled channels remain internal.
- Watched state and the native Silo watchlist write back to Silo. Batched resume
  synchronization checks each result, not only HTTP success.
  Resume writes round to whole milliseconds rather than truncating floating-point
  seconds, preserving tracker positions through a milliseconds/seconds round trip.
  Watched writes use `POST /api/v2/watched/{id}`; unwatched writes use `DELETE`.
  Both accept the native `204 No Content` response and retain the selected
  server-profile headers. This contract is pinned in the
  [native API specification](https://github.com/Silo-Server/silo-server/blob/3bc9e58c51970f261d41848ff411713894d53243/contracts/api/v2/openapi.json).
  Failed outbox targets retain their watch intent and use the shared persisted
  retry cooldown rather than retrying on every index or configuration update.
  HTTP 429 honors both numeric and HTTP-date `Retry-After` values.
  Until the connection's browsing cooldown expires, non-playback reads and
  writes, including identity hydration and watched-state writes, fail locally.
  Expiry does not replay a request; the caller must explicitly try again.

### Watch indicators

The shared mapper retains `user_state.played` and maps detail/season
`user_data.unplayed_count` into episode-count badges. That count already includes
in-progress episodes. Container progress uses watched / (watched + unplayed);
missing counts stay unknown rather than becoming zero. Leaf progress uses the
supplied position and duration, including a saved rewatch position. Existing
Continue Watching and Home responses update position and percentage together.
For a series detail with remaining episodes, one season listing checks whether
Season 0 is included. Only a complete listing whose watched and remaining
totals reconcile can change the series badge and completion. Specials-only
shows keep their counts. Season browsing still fetches that listing just once;
Home and browse do not add per-card detail requests or catalog scans.

At upstream revision `dd3f7a604ade38bb537d9c6cc63d149ff3f484b5`, native catalog
and Home cards expose completion through `user_state`, but do not expose the
detail/season `user_data` rollup. Browse `sort_metrics.progress_ratio` is
sort-dependent; Home Continue Watching cards can carry position/duration.
The native browse query has no watch-rollup expansion option. Consequently,
cards without those values cannot show an accurate remaining-episode count.
Supporting `user_data` on Silo's existing card responses would let this mapper
consume the same rollup without additional client requests.

## Plozz channels

Native Silo movie and episode libraries can supply automatic and custom Plozz
channels. Discovery checks native playback availability first. Catalog pages use
sequential `seek` windows and exact totals. Within a page, up to four detail
reads run at once. Each completion frees a slot for another read; results
retain catalog order. Each client admits up to four detail reads in a burst
and replenishes one slot every 10.5 ms, independently of interactive use
and background identity enrichment. Servers can set lower limits, so the
normal HTTP 429 cooldown still applies. Details supply the concrete
file ID, size and duration in seconds, as well as air dates and explicit Director
credits from `crew`. Catalog metadata runtimes are not file durations.
Multipart and combined-episode files are excluded rather
than scheduling an incomplete or duplicated episode. Account, selected Silo
profile and library membership remain authoritative. Detail reads carry
`library_id`; Silo applies its profile access and presentation-library membership
checks. Silo's own version-visibility setting still determines which accessible
versions it returns for a title with copies in multiple libraries.

Playback revalidates the selected file, duration, size, edition and series
relationship before requesting a protocol-3 session with
`progress_persistence: "client"` and explicit zero start. This native contract
keeps transport heartbeats while suppressing ordinary resume/history and server
scrobbles, including stop and reconstruction on another replica. It is not merely
Plozz's `suppressOrdinaryWatchReporting` flag. Only seekable, source-aligned
`original_http` plans are accepted; server conversion plans are released.
Plozz's scheduled controller owns the session, sends bounded transport heartbeats,
and drains/releases it on replacement, cancellation, failure and exit. A lost
start response is retried once with the identical attempt ID; stop retries reuse
their idempotency key and carry no final position. Unconfirmed starts and rejected
plans retain their cleanup ownership and must be retired before another channel
session starts. An unreachable server can
prevent confirmed cleanup; its native idle expiry remains the final safeguard.
Signed media and subtitle grants stay in the existing account/revision-bound
in-memory store, never in a schedule. No download records are created.

Ordinary watched/resume state is unchanged by channel playback. Only the existing
explicit history opt-in and actual unique-coverage threshold can invoke the
separate watched-completion write. Silo's live/admin playback diagnostics remain
visible; history isolation does not hide sessions from administrators.

Contracts verified at upstream
[`baf9d4267043a2fa5f41f4fdebc4a175e564e793`](https://github.com/Silo-Server/silo-server/tree/baf9d4267043a2fa5f41f4fdebc4a175e564e793):
[progress ownership](https://github.com/Silo-Server/silo-server/blob/baf9d4267043a2fa5f41f4fdebc4a175e564e793/docs/architecture/playback-protocol-v3.md#22-post-playbackstart),
[native requests and receipts](https://github.com/Silo-Server/silo-server/blob/baf9d4267043a2fa5f41f4fdebc4a175e564e793/internal/apiv2/playback.go),
[progress and reconstructed sessions](https://github.com/Silo-Server/silo-server/blob/baf9d4267043a2fa5f41f4fdebc4a175e564e793/internal/api/handlers/playback_service.go),
and [stop/history suppression](https://github.com/Silo-Server/silo-server/blob/baf9d4267043a2fa5f41f4fdebc4a175e564e793/internal/api/handlers/playback.go).
The native request already includes this progress-ownership field at the
provider's original `cbc13de10f4af28762be6777cab2f75403eade58` contract baseline.
`ProviderSiloTests/SiloLibraryChannelTests.swift` covers catalog identity, wire
isolation, ordinary-session separation and rejected-plan cleanup; shared
playback-session tests cover cancellation, boundaries and profile revocation.

## Search

TV and mobile use the shared federated search through `MediaProvider.search`.
Silo searches the native `/catalog` endpoint with `q`, scoped to each enabled
video library and the authenticated server profile. Results preserve the server's
order within each library, original content IDs, account/library attribution and
episode relationships. Matches from enabled libraries take turns filling the
result limit so a full movie library cannot hide TV results. Duplicate content IDs appear once. Disabled Plozz
libraries are not queried. Authentication and server failures remain errors,
not empty successful searches.

For two- and three-character alphanumeric queries, native `q` only matches
exact titles. Plozz keeps those hits and supplements them with one bounded
`title contains` page per movie/series kind in each enabled library, using
the same profile. It does not enumerate the catalog or expand episode titles.

Catalog cursor sequences keep their initial page size (at most 200), including
after a short nonterminal page. Silo binds `limit` into the cursor scope, so a
smaller final request is invalid; the client trims the final results locally.
Missing or repeated continuation cursors fail rather than looping.
This contract was checked against the
[native catalog handler](https://github.com/Silo-Server/silo-server/blob/9b77105e5870b0cdea8148b26194f026d275167d/internal/apiv2/catalog_items.go)
and is covered by `SiloSearchTests.swift` in `ProviderSiloTests`.

Opted-in manual search diagnostics distinguish library-listing, catalog and token
refresh HTTP/decode failures. The bounded source record includes available,
excluded and attempted library counts, page sizes, returned row counts,
continuation presence and missing/repeated/empty-page failures. Library references
are request-local ordinals, never server IDs; cursor values and queries are
excluded. HTTP status, transport errors and allowlisted decoding fields survive
in the report even if another provider makes the overall search appear successful.
See [search diagnostic retention and consent](../FeatureSearch/README.md#diagnostic-submissions).

## Media requests

Native requests use the selected account and household profile, including its
PIN proof. The [v2 requests contract](https://github.com/Silo-Server/silo-server/blob/d2c12dbb/contracts/api/v2/openapi.json)
requires `/requests/status` to be available, enabled and allowed. Request search
is separate from catalog search: only missing movies and series become discovery
cards, never playable library bindings. Artwork uses validated TMDb image paths.

Submission rechecks permissions and title detail, including active requests,
season support and missing or partial coverage. Series submissions always name
the selected numbered seasons; omitting them would request every incomplete
aired season. A profile change cancels delivery or discards its result. The
create POST is not replayed after redirects, authentication or transport errors.
Only a matching creation receipt with a known active state confirms success.

## Collections

Library collections and personal collections have separate native contracts.
`collections(in:page:)` retains `/library/{id}/collections` and
`source=library_collection`. `personalCollections(page:)` reads `/collections`,
including the acting viewer's own collections and collections shared with them,
even when they are not published in a library's Collections tab. It slices the
native unpaginated list without discarding the server's viewer order.

Personal IDs use a distinct provider-local namespace. Item lookup, children and
paged members route consistently to that namespace, with members fetched through
`/catalog?source=user_collection&collection_id=...`; no arbitrary library or sort
is imposed. Server profile authorization applies to every request. Missing
artwork is valid; unsupported endpoints and revoked credentials remain errors.
Personal catalog cards do not declare library ownership, so the provider leaves
it unknown rather than mislabeling the whole collection as one library.
These contracts were checked against native v2 revision
`bbef279723ddc17cd3798b22decf58e5791765c7`.

## Detail ratings

Native v2 detail ratings use the server-selected `ratings` list, preserving its
order, source names and preformatted values (including plugin sources).
The shared formatter shortens numeric scores with explicit `/5`, `/10` or
`/100` scales without deriving the displayed score from the normalized value.
Known service IDs use local icons; custom names remain visible.
An explicit empty list stays empty:
external rating lookups, cached ratings and duplicate-title merges must not
restore a source the administrator excluded. Raw `rating_*` values remain
sorting facts, not a substitute display list. Older responses without `ratings`
retain ordinary external enrichment. Invalid scores and duplicate entries are
logged and omitted without losing the rest of the title.

## Streaming quality

The mobile quality controls use Silo's native protocol-3 preferences and video
bandwidth cap; they never rewrite a session's signed media URL. Resolution is
a height ceiling. Compound preferences preserve the requested height under a
lower bitrate cap, while smaller sources stay at their original dimensions.
The total bitrate reserves 192 Kbps for stereo AAC, and the HLS capability caps
audio at two channels. The returned effective recipe must satisfy the limits;
normalized preferences, ignored limits, or substituted files are refused and
their sessions released.

The published API currently supports 480p, 720p, 1080p and 4K conversion with
H.264 output. The UI disables unsupported 240p/1440p and HEVC conversion choices.
A saved HEVC preference can use the shared explicit H.264 retry without raising
the limit. Maximum retains the original negotiation path unless conversion is
forced; force uses a genuine bitrate reduction rather than inventing decoder
capabilities. Session cleanup sends an idempotent stop without fabricating a
resume position.
The quality contract was verified against Silo server revision
`8e5ae2f469d36109e28cab3959693236cb503833`; unsupported growing/non-source-aligned
timelines remain an explicit refusal rather than an incorrect resume clock.
Original-player claims and HLS container matching were checked against
`c78d233918ec7297d519fb2702f5473f5109eb9d`. An unspecified negotiation refusal
does not imply transcoding was requested; diagnostics retain the requested
quality, encoding requirement, and server refusal code.

## Subtitle search and download

Silo uses the shared TV/iOS subtitle search, accessibility preference ranking,
automatic download policy and hot-load pipeline. Search and download are scoped
to the exact playing file and session, never the item's first/default version.
Provider availability is checked at runtime; unconfigured/unauthorized sources
produce actionable errors rather than an empty successful search.

Search results are opaque, session-bound handles for the complete native result.
The server's match score is not a community rating or a verified file-hash match.
SDH is preserved; Silo does not report a forced flag, so none is invented and
forced-only automatic download does not select an unconfirmed full subtitle.

The download receipt identifies the exact stored sidecar, including one already
present, so it can be added without guessing from mutable track indices or opening
another playback session. Native delivery pins `file_id` and
`downloaded_subtitle_id` to the authorized session. Supported text formats are
served as WebVTT through the existing authenticated resource resolver and subtitle
overlay. Bearers and signed reconstruction references never enter track locators.
Uncertain download POSTs are not automatically replayed. Newly downloaded
sidecars use the configured native API even when a distributed node serves the
movie; account credentials are never attached to that node's URL.

## Offline downloads

On iOS/iPadOS, downloads use Silo's managed device registry, native capability
checks, revision guards and authenticated file delivery. They do not reuse a
playback grant or open a player session. Original quality keeps the source when
the server can deliver it; Silo may prepare a compatibility artifact. Reduced
qualities choose an advertised bitrate preset no higher than the requested cap.
Reduced Silo copies use the server-selected audio track; Original preserves
embedded tracks.

Prepared download IDs and revisions are persisted before byte transfer, so
retry/relaunch reconciles the server registry before creating anything. Background
and speed-limited transfers attach current bearer/profile/device headers and
reject cross-origin credential redirects. Offline manifests and supported text
sidecars are pinned beside the media. Completed files remain playable without a
server connection. Completion reports and server-registry removals survive
temporary disconnection in the durable local download state.

The Silo server icon is the SVG supplied by the maintainer, used only to identify
the compatible server. Plozz remains independently branded.

Upstream contract references:
- [Authentication](https://github.com/Silo-Server/silo-server/blob/cbc13de10f4af28762be6777cab2f75403eade58/docs/auth-api.md)
- [Playback](https://github.com/Silo-Server/silo-server/blob/cbc13de10f4af28762be6777cab2f75403eade58/docs/playback-api.md)
- [Downloads](https://github.com/Silo-Server/silo-server/blob/cbc13de10f4af28762be6777cab2f75403eade58/docs/downloads-api.md)

Tests: `ProviderSiloTests`, `SiloCredentialRotationTests`,
`ManagedDownloadLifecycleTests`, and the existing shared playback/download suites.
