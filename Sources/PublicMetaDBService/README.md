# PublicMetaDBService

Manual watch edits use the active tracking grant, not general account
access. Marking watched preserves pauses and existing plays. Unwatch
only verified matching plays and confirm their absence before refreshing.

## Catalog navigation

Picks, lists, and history labels resolve names through the app runtime. Verified
active-library copies retain their server IDs, titles, artwork, and watch state;
otherwise an enabled, configured TMDB source can supply an unowned title.
An index miss is not proof that a title is absent from the user's libraries.
Lookup does not change tracker or server history. Account authorization,
profile restrictions, connection epochs, visibility, and metadata settings fence
asynchronous results. Native detail navigation consumes each request once while
keeping its ID observable long enough to dismiss integration sheets.
Season and episode records explicitly open the parent show; TMDB episode
coordinates never become invented server season/episode IDs.

Personal-key integration with the documented
[PublicMetaDB external API](https://publicmetadb.com/api-docs). Each user supplies
their own key. Connecting only verifies read access; it does not upload a library,
enable playback tracking, or import history.

## API and credentials

The typed client covers watched plays and dates, resume, dropped titles, ratings,
episode ratings, skip markers, highlights, mappings, anime mapping groups/chunks,
lists, Picks, and contribution votes. Public/private list creation is explicit.
Skip markers and highlights are API-only: neither platform lets users browse,
jump to, publish, vote on or delete those records.
The API does not document an OAuth flow or remote key-revocation endpoint;
disconnect removes Plozz's profile-scoped saved credential, not the website key.

Keys use the shared synchronized Keychain token mechanism. Replacement creates
a new connection identity. Profile changes and replacement invalidate existing
clients before asynchronous verification, including requests waiting for quota.
Requests are fixed-origin, bounded, cookie-free, and omit URLs from diagnostics.
Do not put keys in URLs, QR codes, UserDefaults, or test fixtures.

### Browser-assisted key entry

`PublicMetaDBBrowserPairing` creates a ten-minute, eight-character code at
`plozz.app/pmdb`. The browser encrypts a user-pasted key with ephemeral
P-256 ECDH, HKDF-SHA256 and AES-256-GCM for the requesting app's in-memory private
key. The QR fragment pins that public key; neither the API key nor the app's
separate 256-bit redemption secret appears in the URL. Manual code entry trusts
the HTTPS relay's public-key lookup. The website itself is part of this trust
boundary because it serves the encryption JavaScript.

The protocol is version 1: unpadded canonical base64url; X9.63 public keys;
HKDF salt is the eight-character code and info is
`plozz-publicmetadb-pairing-v1`; GCM authenticated data appends `:` and the code
to that info. The sealed value is nonce (12 bytes), ciphertext (63 bytes), then
tag (16 bytes). The app rejects different versions, sizes, codes and keys.
Polling is capped at 200 attempts with three-second waits and checked expiry.
Requests are fixed-origin, cookie-free, response-bounded and URL-redacted.

The separate `brandomoore/plozz-website` repository owns the relay. Its non-public
`plozz-publicmetadb-pairing` Worker hosts the `PUBLICMETADB_PAIRING` Durable Object
without changing the website's version-only publishing. Redemption, expiry and cancellation
are serialized rather than relying on eventually consistent KV get/delete.
Profile changes, replacement and page exit invalidate local handoffs. Remote
revocation is best-effort with a bounded timeout; a lost creation response or
unreachable relay leaves only temporary encrypted state until its expiry.
Nothing restores a pending pairing after relaunch. The existing read-only key
verification and synchronized Keychain save run only after a current handoff.
Cancelling replacement re-verifies the previously saved key in an uncancelled,
connection-fenced task. Its original identity and consent remain intact; old
invalidated clients are never revived. A failed re-verification is shown rather
than claiming the saved key is connected.
The entry screen also restores the saved connection when cancelling after a
completed relay/key-verification failure. Credential-persistence failures remain
explicit and are not cleared by closing the entry.
Direct entry remains available when the relay is unavailable. Transport-rejected
error pages, including oversized HTML from an unpublished route, show the same
actionable manual-API-key fallback rather than a generic response error. Pairing
failures retain their typed, localizable messages in `Phase.pairingFailed`;
they must not pass through `AppError.unknown`, which intentionally displays a
generic fallback. The new Worker
binding and production activation require separate deployment approval.

Real production TV, iPhone and iPad simulator checks verified replacement-confirmation
cancellation, entry cancellation with relay revocation, invalid-key rejection
and restoration of the saved connection, and disconnect cancellation. Confirmed
disconnect survived a normal relaunch. Actual QR/code browser reconnection and
native manual re-entry of the same dedicated key restored authenticated
private-list access; a final relaunch retained the connection with optional
ratings off. Independent complete list/history/resume fingerprints were unchanged.
Mobile manual entry used the native Paste action, with a local-only, expiring
simulator clipboard whose previous contents were restored and checked. Real keys
never pass through XCTest typing arguments or logs.
This does not establish second-member key replacement, iCloud propagation,
or in-flight mutation/consent boundaries.

Non-idempotent writes are not automatically retried. A lost reply, malformed
successful reply, or ambiguous server failure is an uncertain write, not proof
that nothing happened. HTTP 207 batch outcomes retain item-level failures.
Complete history/resume reads validate pagination, totals, and duplicate IDs;
a capped or incomplete read cannot become a successful import snapshot.
Writes validate returned identities and values, not just a success flag or row
count. Episode ratings support season-only queries, and resume reads support
external-ID lookup. Picks retain open-ended recipe filters and weights without
interpreting unknown options or substituting local recommendation behavior.
Picks report the full candidate total while exposing at most five pages of
twenty recommendations. Their validation checks that capped window, including
exact page sizes and catalog identity, without changing the returned candidate
total or weakening complete-history/list validation.

Resume uses whole milliseconds; the live API rejects decimal values. Playback
and export samples truncate submillisecond precision before encoding and
readback comparison. Malformed fractional remote values are not silently rounded.
Movie responses normalize the upstream zero-valued season/episode storage fields
to absent coordinates; nonzero movie coordinates remain invalid. Resume writes
send those zero storage fields explicitly: omitting them makes the live API
miss an existing movie's upsert key and reject its update as a duplicate.
This wire representation does not turn movies into episodes. Timestamp reads
accept both ISO `T` separators and the service's space-separated storage dates.
PublicMetaDB ignores progress below 2% and clears
resume at 80%; that does not mean Plozz or a media server considers the title
watched. Plozz's completion threshold remains 90%. Watched dates distinguish
omitted/current, explicit null/unknown, and a known timestamp. Reads also accept
the service's empty-string storage representation of an unknown watch date;
missing fields, whitespace and malformed nonempty dates remain invalid. A new watched
record is another play; do not use blanket deduplication to suppress rewatches.

## Server history comparison

`historySnapshot()` reads all required watched and resume pages. It produces
observations for the shared `TrackerHistoryImportSession`, not server writes.
The Settings comparison shows explicit server-user destinations and current
server state. Users select supported differences and confirm before delivery.
Missing records never mean unwatch, delete, or clear resume.
Before queueing an approved import, the shared session reads another complete
tracker snapshot and compares all records relevant to the selected titles.
Changed or removed plays, new conflicting records and changed connections
require a new comparison; unrelated titles do not invalidate the selection.

The existing guarded watch outbox performs approved writes without expansion to
other servers or tracker mirrors. Runtime authorization checks profile, resolved
server user, connection, live playback, and the still-open comparison. A separate
dispatch precondition checks a freshly read server baseline before each write.
Confirmation reads the server again; an uncertain response is not blindly replayed.
It waits for an already-running drain before readback. Comparison rows are paged,
and interrupted or failed readback leaves outstanding outcomes unconfirmed.
Closing the page or finishing the bounded attempt revokes undelivered work.
Approval is never restored as a grant after relaunch.

Imports currently express watched flags or compatible resume positions, not
exact server play counts or historical dates. Existing watched state is left
alone; conflicts require selection and confirmation. Episode matches require
confirmed ordering or verified exact episode and parent external IDs at the
same coordinates, always for a single-episode file. PublicMetaDB snapshots
resolve each distinct episode once through the configured TMDB metadata source.
This adds matching evidence without changing the original tracker identities or
ongoing-sync fingerprint: newly available metadata is not new tracker activity.
Changed evidence invalidates a reviewed preview; lookup failures or changed
connections cannot publish a partial snapshot. Aggregate episode counts are not
fabricated into individual plays. Server plugins can forward server changes;
the confirmation discloses that consequence. Read-before-write checks cannot
provide a server-side transaction against a concurrent third-party writer.

### Ongoing imports

After reviewing a comparison, users can separately enable **Ongoing sync** for
selected **media shares** (for example SMB, WebDAV or NFS) and watched state
and/or resume points. Incoming history updates Plozz's profile-scoped share
history, not files on the share. Managed servers keep their own history:
playback reporting and explicitly reviewed one-time imports remain separate.
Older ongoing permissions containing any managed server cannot run; review
and enroll shares again instead of silently narrowing a mixed permission. Consent is local
to this device, profile, and saved-key connection. Connecting, one-time imports,
playback reporting, and cross-server watch sync do not grant it. Replacing the
key requires new consent; changing the profile or server user fences delivery.

Enrollment rechecks the reviewed complete snapshot and stores its one-way
evidence fingerprints without importing that existing history. Foreground and
completed-index events may check new evidence, with a fifteen-minute minimum
between automatic attempts; **Sync now** is explicit. Each attempt is bounded
to sixty seconds and twenty-five new records per selected share. There
is no polling timer or work after leaving the foreground. The same controller
supports other history readers with durable connection identities; see the
[Settings capability rules](../FeatureSettings/README.md). Simkl remains
manual-only, using its activity-gated reads.

Disconnect or key replacement durably disables the permission before changing the credential, even
when comparison has not been opened in this process. Restoring that old saved
key cannot reactivate revoked consent. If permission persistence fails, delivery
is paused in the current process and the UI asks the user to retry before closing
the app; it does not claim revocation survived a restart.

Only non-destructive, conflict-free changes use the existing guarded outbox.
Current playback is deferred without consuming the new record. The `tracker-history`
debug events distinguish attempt start, completion, and per-item playback deferral
without logging titles or account IDs. A foreground event does not itself prove an
attempt ran: foreground admission and the automatic interval still apply.
Changed server state, incompatible or ambiguous
matches, unsupported facts, removals, and unconfirmed deliveries require review.
Category consent limits which new changes can be imported; it does not hide
competing records from the complete tracker snapshot. An existing watched record
can therefore hold a new resume for review even with resume-only consent.
In particular, a later resume change that conflicts with an existing server
resume is not silently advanced. Imported flags do not recreate play dates or
counts, and imports never dispatch another tracker scrobble.

The durable ledger retains the initial source fingerprints and per-server-user
receipts, not a replacement watch-history database. Attempts and target holds
are saved before writes. Missing/corrupt records or failed persistence block
delivery; pending receipts survive restart without automatic replay. Fresh
server readback can confirm a lost reply during that attempt. Even a new source
record cannot bypass an uncertain target hold; reviewing and re-enabling consent
establishes a new baseline. Baseline/receipt buckets stay under the durable
store's per-record limit, and snapshots over 100,000 observations are rejected
for ongoing imports rather than truncated. One-time comparison remains separate.
Local receipts cannot provide exactly-once delivery across other devices or
third-party server writers.

## Explicit server-history export

The TV and mobile account pages offer a separate **Export server history** flow.
Users choose a server user, library, and watched-title or resume mode. Read-only
preview walks bounded provider pages, probes the advertised end, refreshes relevant
items and parent-series identities, and rejects partial inventories and ambiguous
duplicates. Movie IDs and single-episode TMDB identities must be confirmed.
Episodes with another or unspecified server order require the same exact
child/parent reference proof as playback reporting; coordinates are not translated.
Reference reads are deduplicated within the preview, and the retained proof is
checked against the fresh source again at approval and dispatch. Missing proof,
conflicting IDs and combined files remain unavailable.

Watched backfill adds at most one missing play. It preserves an available server
last-play date only when there is no unfinished resume; otherwise the date is
explicitly unknown. It does not reconstruct earlier plays or play counts.
The `dedupe=true` API option is used only for backfill, never genuine playback
rewatches. Resume export copies seconds as milliseconds only within PublicMetaDB's
stored range `[2%, 80%)`. Its original update time cannot be backdated upstream.
Missing server records never authorize unwatch, deletion, or progress clearing.

Nothing is selected automatically. Each approval covers at most 50 selected
titles in the still-visible preview. Conflicting tracker progress/history and
automatic undropping require explicit selection and confirmation. Live playback,
profile/server-user/key changes, closing the page, or stale server/tracker
baselines stop delivery. There are no media-server writes or inferred ongoing-sync
grants. Other clients may react to PublicMetaDB changes.

The local request gate serializes complete playback/history-edit/export mutation
operations, while unrelated reads remain available. Export refreshes the source
again at actual dispatch, after quota waits. The API has no compare-and-swap for
resume points: another device/plugin can still race those preconditions.
Non-secret, profile/connection/content-scoped receipts are saved before dispatch.
Uncertain writes require independent readback and survive relaunch without
replaying. Confirmed backfills are not resurrected after remote deletion.
For selected episodes of the same dropped show, an acknowledged watched write
and its readback can advance only that batch's expected dropped flag. Other
history/resume baselines still need exact equality; a later re-drop stops the
batch. An ambiguous response does not grant that baseline adjustment.
Definite refusals permit a fresh preview, not automatic retry. Partial batches
retain individual outcomes and stop at the first unconfirmed result.
On iOS/iPadOS, controls use the native borderless button style to keep separate
actions inside the composite list cell from activating the first server picker.

## Watchlist destination

Users explicitly choose one of their own lists and confirm its current visibility
before it joins the universal watchlist. Consent is local to the device and
profile, bound to the verified key connection and a unique selection identity.
Stopping sync, changing profiles or replacing credentials immediately fences old
requests. Re-enabling creates a new consent identity; old queued writes cannot
move to a new list or key. Merely connecting a key grants no list writes.
Changed remote visibility blocks further writes until the list is confirmed again.

The shared watchlist registry, alias ledger, hydration and durable outbox own
membership and fan-out on both platforms. The adapter supports strongly identified
TMDB movies and whole series, not title matching or guessed anime ordering.
Complete list reads reject changed totals, missing pages, duplicate record IDs,
duplicate content and episode entries. Removal addresses the exact observed list
item, never the list itself.

The existing outbox's stable delivery ID is recorded before dispatch in the
durable local-state store. Receipts contain no keys. A lost or stale reply requires
fresh complete membership readback; failed verification parks delivery rather
than automatically repeating it, including after relaunch. A membership that
already matches is also recorded before acknowledging the outbox. If the
outbox retries that delivery after an external edit, it must not undo the edit.
An opposite intent cannot settle a still-unobserved write: seeing an item
absent does not prove that a pending add was refused.
Read-before-write cannot provide a transaction against concurrent remote editors.

Confirmation discloses existing/future watchlist changes, propagation to other
enabled destinations, public-list visibility and the possibility of PublicMetaDB
undropping shows added to lists. It does not authorize watched-history or
progress imports.

## List management

Account browsing includes explicitly private/public custom-list creation, owned
list deletion and exact-entry removal, plus read-only public-list URL browsing.
Picks can be added to an owned list after a visibility confirmation. List changes
are explicit actions, separate from selecting a universal-watchlist destination.

Management verifies current ownership and shown visibility before dispatch, then
reads the complete affected collection independently. An uncertain creation is
never automatically repeated. Ambiguous addition/removal/deletion is accepted
only when complete readback proves the requested result. Deleting the selected
destination first stops its automatic writes without deleting server history.
Profile/key changes close the account browser and fence all outstanding requests.

Real iPhone-simulator acceptance covers private/public creation, visibility
confirmation, public-URL resolution, exact movie membership add/remove, and
cancelled/confirmed owned-list deletion. The public URL was obtained from the
actual anonymous website, not inferred from the credential's local label.
Independent API reads verified the same list and movie, cancellation preserving
membership, and HTTP 404 by both ID and URL after deleting the disposable list.
Other lists and the tracked movie/episode histories on the dedicated Emby,
Jellyfin and Plex identities stayed unchanged.

This testing exposed a native dialog dropping sibling message paragraphs.
Shared Settings confirmations now compose the reviewed details and disclosures
into one localized `Text`. Real public-add and play-date/new-play cancellation
screens verified complete messages; this does not establish live acceptance
of the remaining watchlist or community-contribution workflows.
The live API stores omitted list descriptions as empty strings. Creation and
readback treat those two empty representations equally, while still rejecting
changed nonempty descriptions or visibility.

## Explicit history management

Individual account records expose play-date edits, deletion of one exact play,
resume clearing and undropping. Users can add a separate dated or explicitly
undated play, including a deliberate rewatch. These are PublicMetaDB changes,
not server-history imports or playback events; other connected clients may
nevertheless react to the tracker change.

The watched-history endpoint supports pagination, not title filters. Playback
reporting and export read every page before selecting the exact movie or episode;
an incomplete account history never becomes an empty title history. This costs
an account-history scan per fresh check, bounded by the existing page budget.
Title-history browsers paginate those matched records locally; show/season
browsing includes the matching episodes without crossing movie/TV namespaces.
Resume lookups continue to use the documented server-side identity filters.

History editing reads complete account history before dispatch and requires
the exact record identity/date to remain unchanged, even when other titles are
present. Removal uses an exact
record ID, not a title-wide watched deletion. Successful replies need independent
readback. Missing fields, foreign identities, replacement progress and uncertain
creation are never treated as successful resets or permission to retry.
Unchanged dates and already-absent exact records do not issue redundant writes.
No upstream compare-and-swap exists, so another client can still race between a
preflight read and the request; the UI does not promise transactional editing.
Title controls in native card/detail menus, Picks, list entries and history
records expose the same explicit history actions. Opening these controls neither
starts playback nor marks the title watched.

Real iPhone-simulator acceptance covers dated/undated play creation, independent
rewatches, known/unknown date changes, exact no-op date preservation, cancelled
and confirmed exact deletion, and selected bulk deletion. During a four-play
deletion, an independent real API writer changed the third play after the first
removal. Plozz confirmed two removals, stopped at the changed record, left the
fourth untouched, and blocked replay until history was refreshed and selected
again. Independent readback confirmed each exact record, the subsequent cleanup,
and preservation of the original play, other tracker collections, and dedicated
media-server histories. Retained native-driver failures concerned offscreen
selection/result controls; read-only follow-up scenarios verified the existing
outcomes rather than repeating destructive requests. Interrupted transport and
other-platform acceptance remain separate.

Separate real iPhone acceptance verified a movie resume's identity/progress,
complete clearing disclosure, cancellation, and clearing after fresh review.
Independent real API edits exercised both an updated position and a replacement
record with the same content: the pending native confirmation rejected each and
preserved the newer state. After a fresh confirmation, the selected resume stayed
absent across relaunch. Other tracker resumes, watched plays, lists and drops,
and dedicated media-server positions/history remained unchanged. Those controlled
API edits are concurrency setup, not evidence of additional playback.

Real show-drop testing verified cancellation, exact drop/undrop across relaunch,
movie/episode controls excluding show-level drops, and automatic undropping after
an explicitly added episode play. A documented upstream side effect did not
occur in the live list tests: adding that show to either a custom list or a
watchlist created the correct membership but left the dropped record intact.
List-add and sync consent therefore disclose possible undropping, not a guarantee.
Plozz does not issue an additional undrop request to manufacture the side effect;
the explicit undrop action remains available.

Real catalog-navigation checks exposed mobile Search replacing a visible card
with its loading state during a long press. Same-query refreshes now retain the
loaded grid. After rebuilding the production simulator app, three cold movie
menu round trips, two show round trips, and an exact episode-history-to-parent
route passed. Independent dedicated-server and tracker reads found no history
changes from browsing.

A separately created private list verified show-entry navigation across
relaunches, matching all six season IDs and the synopsis read independently from
the real server. The temporary list was deleted afterward; original metadata,
history and the control list remained unchanged. A real account with no Picks
now shows an explicit empty result after loading and refresh.

An independently verified unowned movie was added to a disposable private list
through the real API as fixture setup. Native library Search returned no results;
the list entry opened the correct external title and release year across two
relaunches, without a library Play control. Independent Plex, Jellyfin and Emby
reads confirmed the title remained unowned. The list was deleted through native
confirmation; original lists and server/tracker histories remained unchanged.
This verifies the configured TMDB fallback, not native list-add coverage or
playback of an unowned title.

A real owned recommendation recipe exposed a pagination-contract defect: the
API returned 191 candidates but only five pages. After the Picks-only validation
fix, native iPhone acceptance checked all 100 real title/year rows, page-three
refresh, the final-page cap, and reverse navigation. Independent API reads
confirmed the same identities and order. A recommended movie opened its actual
library detail across relaunches, without starting playback or changing server
metadata/history. Exact API cleanup removed only the owned temporary recipe;
native refresh and relaunch returned to the empty state. This is native browsing
and routing coverage, not recipe-editor or other-platform acceptance.

## Optional community ratings

The profile-scoped rating lookup preference starts off. Enabling it sends the
strongly identified titles users browse to PublicMetaDB and adds an attributed
overall score alongside the existing rating providers on TV and mobile. It does
not submit personal ratings or replace server titles, artwork or IDs.

Movie/show namespaces remain distinct. Episodes require a parent-series TMDB ID,
confirmed TMDB ordering and one episode. For a library episode missing that
proof, detail lookup reads the exact scoped server item and parent through the
existing tracker history source, then verifies independent episode and parent
external IDs at the same coordinates. Aired numbering alone is not proof.
The verified order belongs only to the lookup copy; server identity/order is
not rewritten. Conflicting ID aliases do not select an arbitrary title.
Only the explicit `Overall` label is aggregated into this badge,
not acting/direction or other user-defined dimensions. Incomplete collections,
duplicate records, wrong identities and invalid averages are rejected.

The service's five-minute, 256-entry memory cache is scoped to the live connection and
cleared on profile/key/preference changes. Pending requests are fenced too.
Home's cache-only path never starts a network lookup and cannot reuse an
episode badge through an unverified identity.
The lookup handle retains the original connection/preference epoch through
identity resolution, the aggregate request and a delayed base-rating response.
Ordinary keyed/keyless ratings remain available if this optional source fails; its failures are logged
without credentials or title data. Server-selected rating lists, including
intentional empty lists, do not trigger or reuse this contribution.
Existing profile-scoped page snapshots can retain previously displayed public
scores until refreshed; disabling lookup stops requests rather than rewriting
those snapshots. Contribution browsing retains each rating's own label and score;
it does not mix unrelated labels into an average.

Real production-iPhone-simulator acceptance verified native opt-in and opt-out
across ordinary relaunches, exact movie and show Overall scores, and no badge
for a show with 26 contributions but no Overall rating. In one unchanged app
process, publishing an owned Overall rating displayed 50/100; deleting that
exact record removed the badge. Both transitions completed inside the
five-minute cache lifetime without intervening preference, profile or key
changes. Independent reads confirmed restoration of all contributions and
unchanged server metadata, watched/resume histories and original lists.
This does not establish exact request counts, in-flight scope revocation,
server-selected rating overrides or other-platform acceptance.

The real episode case exposed and then verified a separate identity fix.
The server episode supplied episode IDs but neither a parent TMDB ID nor
confirmed TMDB ordering. After scoped parent enrichment and exact independent
identity verification, its own detail displayed the independently read 50/100
Overall score. Native deletion of the exact temporary contribution restored
all four original contributions and removed the badge. Eleven final-binary
native passes cover opt-in/empty, preparation/publication, positive lookup,
deletion/empty, movie/show regressions and opt-out; independent server metadata,
histories and original lists were unchanged. This episode result uses ordinary
relaunches, not a same-process TTL test. TV composition compiled, but native
TV/iPad and other-provider episode acceptance remain separate work.

## Explicit community contributions

Shared title controls support labeled movie/show/episode rating submissions,
exact-rating deletion, and contribution votes. Every mutation requires
confirmation, connection fencing and independent readback. Ratings invalidate
cached aggregate requests after a mutation attempt.
Ambiguous creation is not retried. Deletion rechecks the observed value,
contributor and revision and addresses only that exact record. The server
authorizes deletion; contributor names and vote state never establish ownership.

New rating labels cannot contain whitespace. The live API rejects such labels
with HTTP 422 even though its parameter documentation describes a generic
string. Single and batch publication validate this before requesting approval
or sending requests; existing contributions remain readable without relabeling.

Rating browsing validates identities, unique records and returned/total counts
without treating a capped collection as complete. The page discloses the limit.
Managed creation and deletion still require complete, unfiltered snapshots:
an omitted record cannot establish absence or confirm deletion. The live show
endpoint has returned 30 of 35 contributions while ignoring pagination
parameters; label filtering is not a substitute for complete management reads.

The shared contribution pages own their asynchronous reads outside the lazy
result rows. Long rating lists previously restarted the load as rows appeared;
the iOS and tvOS hosted regressions require one read while rendering, one
additional read on explicit refresh, and cancellation/reset when an optional
scope is disabled. Real production-iPhone-simulator browsing matched all 21 movie,
30 returned show and four episode contributions against independent API reads;
IDs, labels, scores, revisions and aggregates remained unchanged afterward.
Native refresh and ordinary relaunch repeated those checks.

Single-rating acceptance on that production iPhone simulator also covered
publication and deletion confirmation/cancellation for a real movie, show and
episode. Independent reads verified each exact new record, unchanged original
contributions and `Overall` aggregate, and complete restoration after deletion.
The capped show refused publication without creating a record. An uncapped
26-contribution show supplied the positive show case; a repeated round trip used
matching detailed server reads to verify metadata and history preservation.
No temporary rating remains. Source/destination histories, tracker histories
and original lists were unchanged. This is scoped single-rating acceptance,
not proof of all stale/ownership boundaries, season/batch
mutations or other-platform native real-data workflows.

A real concurrent-replacement check also passed. After native preparation of
an owned rating's deletion, an independent client deleted that exact test record
and created a new record with the same title, label and score. Confirming the
stale native action treated only the old ID as absent and left the replacement
unchanged. Native cleanup removed the replacement; all original contributions,
aggregates, server metadata, histories and lists were restored or unchanged.
Seven native passes include preparation, confirmation, cleanup and disabled
lookup after relaunch. This proves an already-deleted ID cannot retarget a
same-value replacement, not same-ID edit races or negative ownership enforcement.
The documented rating API exposes creation/deletion, not an update route; no
other person's contribution was used to test ownership.

Vote reads request only the authenticated user's records and require an explicit
`userVote` field. Neutral (zero) and absent (null) remain distinct. A fresh vote
must match the observation approved on screen before it can be replaced; the
server's subsequent own-vote read, not aggregate popularity, confirms the result.

Title routes preserve existing server titles and IDs. Missing/conflicting TMDB
identity, unconfirmed episode numbering and multi-episode files cannot trigger
guessed tracker requests. Seasons require the parent-series namespace and
confirmed TMDB numbering. ID-only records use the catalog resolution and normal
title navigation described above, not fabricated server identities.

## External-ID contributions

Title controls expose all external-ID contributions without choosing a winner
when values disagree. Reverse lookup preserves distinct movie/show namespaces
and multiple matches; it does not enrich or replace server identity.
Complete reads reject wrong title/type, duplicate record IDs, unknown database
groups, missing values and inconsistent totals.

Publishing first shows the existing forward mappings and every reverse match
for the proposed ID, including conflicts. Confirmation captures the connection
and both observations; changed observations block dispatch. A single creation
must return its exact ID and pass independent forward readback. There is no
automatic retry, replacement, or claim of a transaction against concurrent
edits. Exact-record deletion and voting reuse the common contribution controls
and server-side ownership checks. No operation here changes server metadata,
starts history reconciliation or changes playback routing.

## Anime mapping management

Show controls retain grouped recommendations, logical seasons, inclusive episode
ranges, specials and cross-show chunks. Complete reads count chunks rather than
groups and reject duplicate identities, unknown source types and inconsistent
totals. Recommendations are attributed to PublicMetaDB, not applied to server
episode ordering or playback matching.

Users review all chunks before explicitly publishing a replacement for their
logical season. The documented upsert replaces all chunks owned by the current
key, not whichever contributor happens to be displayed. A fresh complete
snapshot must match the review before dispatch; returned chunk IDs and values
must then appear together in one matching member group.
Local mutations for the same show/connection cannot overlap: a replacement,
whole-season removal or chunk deletion holds that scope through readback.

Whole-season removal explicitly selects the current key's contributions for a
logical season, not an inferred author. It requires the server's deletion count
and a complete readback showing exactly one whole matching member group removed,
with other chunks preserved (or a confirmed zero-change result). A missing
acknowledgement cannot be reconciled by guessing ownership from contributor
names. Exact single-chunk deletion and per-chunk voting remain separate actions.

The documented five-minute read cache may prevent immediate confirmation.
Stale cached results remain unconfirmed; they never authorize a blind write
retry. These are API-contract and fixture guarantees, not authenticated proof
of live cache invalidation or ownership behavior.

Season browsing validates the full grouped response, individual records and
per-label aggregates. The live API groups season aggregates under lowercase
labels while retaining each contribution's original label. Validation uses
those normalized groups, including combined counts for mixed-case labels,
without rewriting contribution labels or exact IDs. Missing, extra, split or
inconsistent aggregate groups still fail closed.
It rejects the potentially capped 5,000-record response
rather than calling it a complete season. Rated episodes are not presented as
an authoritative episode roster. Explicit batch submission/deletion supports
up to 50 unique episodes/record IDs and independently checks the complete season
afterward. Partial HTTP 207 outcomes retain confirmed IDs and unconfirmed
episodes/IDs, block blind replay, and never become a full success. Deletions
recheck every selected record before dispatch and never become season-wide resets.

Real production iPhone-simulator acceptance compared all ten rated episodes of
one season against independent API reads. Two explicitly selected episode
ratings were published through the native batch form, independently identified,
and removed through native exact-record selection. Both publication and deletion
cancellation preserved remote state; relaunch readback confirmed restoration of
all 40 original contributions and aggregates. Server metadata, watched/resume
histories and lists stayed unchanged, and optional rating lookup remained off.
This establishes that bounded round trip, not 50-item publication, partial-failure,
ownership or native TV acceptance.

A separate real batch-deletion race replaced one selected test contribution
with a new ID from an independent client while native confirmation remained
open. Approving the old selection removed only the remaining original selected
ID; the replacement survived unchanged. Native selection then removed that
exact replacement, restoring all original season records and unrelated controls.
This proves replacement-ID safety, not a same-ID edit or negative ownership
check; no other person's contribution was targeted.

Connected iPhone and iPad native-form checks also reject blank, zero, negative
and duplicate episode numbers and whitespace-bearing labels without approving any write.
Invalid values display input feedback, not a server-response error. The form
accepts 49 additions to its initial row, disables Add at 50, re-enables it after
one removal, and disables it again after replacement. Independent remote reads
confirmed all original records, aggregates and unrelated controls unchanged.
This proves the native entry limit, not a real 50-record publication or acceptance
of fabricated episode coordinates.

The same production mobile binary also completed the two-record round trip on
a separately onboarded iPad simulator, using normal server login and encrypted
browser-code connection. Both publication and deletion cancellation preserved
the exact remote state; exact deletion and relaunch readback restored all 40
original records and aggregates. Unrelated histories, lists and metadata stayed
unchanged, and optional rating lookup stayed off on both installations.
The native driver handles iPad's adaptive tabs, compact scroll containers and
frontmost confirmation backdrop; iPhone navigation, input and cancellation
regressions passed. This is platform UI coverage, not an independent-destination
history-sync round trip or proof of the remaining ownership/lifecycle boundaries.

Real production TV-simulator acceptance now verifies the same two-record season
round trip using native remote navigation. Publication/deletion cancellation
preserved the exact remote state; exact deletion and a final native read restored
all 40 original records and aggregates. Unrelated histories, lists and metadata
remained unchanged. Saved-key relaunch and disabled optional rating lookup also
passed on the final TV build.

That workflow exposed the automatic TV score picker's unreadable 101-segment
layout. Both single and batch forms now use accessible native menus. Actual
0/100/50 selection passed on TV, and 49/50 selection passed on fresh iPhone and
iPad builds, alongside real season reads, invalid-input and cancellation
regressions. These are simulator platform checks, not physical-device delivery,
partial/refused-result coverage or ownership/lifecycle-race acceptance.

## Reviewed multiple-play deletion

The account history screen supports selecting up to 50 records from a page.
Confirmation captures their exact IDs, observed dates and connection. All
selected records are rechecked before the first deletion; each then uses the
same exact-record preflight/readback as an individual removal. No title-wide
delete is substituted, so a concurrent rewatch is not part of this approval.

The first unconfirmed result stops subsequent records. The typed failure retains
confirmed IDs, the stopped record, unattempted IDs and the underlying error.
The UI reports partial completion and requires refreshing/reviewing a new
selection rather than replaying the old one. Cancellation/profile changes never
roll back confirmed remote deletions or claim the remaining records succeeded.
Media-server writers and tracker-import routes are not involved.

## Opt-in playback reporting

For a share resume import, the one-second edition check uses an engine-measured
duration only after rechecking the opened file's revision. A single verified
file can therefore supersede a rounded NFO runtime. A replacement, multiple
cuts, or a transport with only size and mtime provides no verified resume
runtime. SMB rechecks the exact file's index, size and raw change/write times
without querying every entry while browsing. Older watch records still drive
local progress bars and resume buttons.

Playback consent is separate from key connection, list consent and history imports.
It is device-local, profile-scoped, and bound to a verified key connection plus a
new consent identity. Both player shells capture that identity before playback.
Turning reporting off immediately fences requests; enabling again cannot replay
old sessions under the new consent.

`WatchProgressReporter` emits bounded player-clock samples with one viewing ID
across engine recovery. Metadata runtime is not playback evidence. The existing
watch outbox retains these sessions separately from coalesced server-state writes:
manual watched toggles, imported history and another tracker's updates cannot
manufacture a viewing. Library-channel requests suppress reporting. External
players are not wired to this actual-clock path.

The adapter supports TMDB movies and individual episodes with explicit TMDB order.
For other or missing server orders, it verifies the exact TMDB episode and parent
external IDs against the server at the same season/episode coordinates.
Conflicting IDs or aliases, inherited show IDs, differing coordinates and
multi-episode files remain unsupported. It does not relabel the server's order,
translate numbering systems, or change the playable server identity.
Verified proof stays with the viewing receipt across reporter recreation.
The shared runtime honors current metadata preferences, credentials and profile
authorization; unavailable proof does not authorize a guessed report.
Resume uses milliseconds,
with the service's 2%/80% rules; watched plays use Plozz's 90% threshold and the first
completion timestamp. Distinct viewing IDs preserve rewatches. Receipts are saved
before dispatch and read back independently. Uncertain writes park that session
instead of replaying it, including after relaunch. Unsupported identities,
conflicts and unconfirmed deliveries are visible in playback settings.

Newer remote progress/completion blocks older offline progress. A possible watch
already reported by a server plugin blocks another watched POST. This is not
server-side compare-and-swap or idempotency: concurrent external reporters can
still race. The consent asks users to disable duplicate reporting elsewhere.
