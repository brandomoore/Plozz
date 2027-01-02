# CoreModels

Shared models and policies belong here. Keep provider wire formats behind
`MediaProvider` and presentation in the UI modules. A match suitable for
display is not necessarily proof of ownership or permission to write.

## Profile deletion and namespace ownership

Keep the stored owner of legacy unnamespaced settings even after deleting
that profile. The live `rootNamespaceOwnerID` can be nil. Clearing the stored
marker would rerun migration and hand another viewer the deleted profile's
settings and sources. Reordering profiles must not move their namespaces.
The household parental PIN and its revision do move to the surviving anchor.

Cloud deletion can arrive before the surviving profiles. Keep the local
fallback across relaunch, but exclude pending deletions from sync capture.
Publishing the fallback would recreate the deleted profile.

## Collections and paging

Collections are server-authored groups, not alternate copies of a title.
Keep their account and item IDs even when catalog IDs match. A collection
shown inside a library need not contain only that library's items. Read its
actual members in server order. A synthesized Collections directory is a
navigation target, never a playable library or a server parent ID.

Discovery progress counts candidates checked, not groups found. Only the
returned page settles discovery. For expanded Home inventories, consume
pages in cursor order. A total is a hint: server caps and filtering can move
the next offset. Discard noncontiguous lookahead rather than skipping items.
Never commit a partial inventory as a completed sort or filter.

## Watch-state replay identity

Keep queued writes, coalescing and live playback scoped to the originating
profile, account, server and server user, including the Plex Home viewer.
An unavailable viewer defers delivery; it does not authorize the current
viewer to take over. Scope is not a substitute for live consent.

Keep scope requirements in the versioned mutation ID. An older decoder
could ignore a new optional field and deliver without its restrictions.
Do not stamp legacy unscoped records with today's viewer: the original
identity cannot be reconstructed.

## Tracker activation

A credential is not a playback grant. Capture active grants with the event
and check them again at delivery. Reconnecting or resuming starts a new
interval; refreshing a token does not. Never replay activity captured while
paused. An empty admission map allows no destinations, unlike a legacy nil.

Each outbox drain reports which trackers changed. Refresh active readers
together, but wait for Trakt's activity and playback pages to catch up only
after a Trakt write. Server-led Continue Watching need not wait for trackers.

`TrackerHistoryBaseline` is disposable evidence for WeTrakr, Simkl,
MDBList and Trakt's display-only reads. Scope it to the tracker, profile,
grant and activation. Check live activity; each reader decides which revisions
and positions can be reused. A damaged or missing file costs a full read. A failed network
request cannot authorize an offline snapshot.

## Tracker Continue Watching

Keep per-library matches for scoped browsing. Within one account, rank and
deduplicate playable item IDs before limiting either a preview or a full row.
For providers with concurrent episode windows, read up to four title pages,
including Upcoming scans, indexed title batches or cached episode-ID batches
together. Consume them in request order. An access denial from any in-flight request overrides
partial success and rate limits.

Cold Continue Watching scans stop at 1,000 titles or five pages per kind.
Jellyfin and Emby read 500 titles per page and skip Collections probes for
tracker discovery. Upcoming scans the full series catalog and limits schedule
requests and episode checks separately, so slow rosters don't hold up dates.

Resolve movie pauses, shows without a reliable activity bound and two batches
of the most recent numbered shows in each eligible library first. Publish
only cards strictly newer than every unresolved show's activity across all
libraries. Defer the entire group tied at the cutoff to the full row and
scoped paging. Never cache a preview as a complete library.

Index distinct tracker title keys once per history snapshot. Upcoming can
skip just-checked shows without a continuing episode from the same Home
load, but never reuse a playable card. Reuse the verified series from
Upcoming's catalog scan. For shows already known to be watched, resolve
the next episode only for current or future releases. Still check pauses
that can add a show without a completed episode. For sparse series matches, keep
only IDs from a complete scan matching every tracked show. Recheck them in
the authorized library, and rescan on missing matches or new interests.

In a diagnostic export, follow the same `refresh` alias through `trackerHistory`,
`continueWatching` and `upcoming`. Compare the Trakt read mode and installed
revision with series matches, playable outcomes and schedule results. `homeFilter`
counts excluded releases before row categories and limits; `presentation` reports
the resolved Home rows. Timings are milliseconds per stage, not additive.
Aliases change with each export. Never record titles, watch IDs or credentials.

## Ongoing tracker import

Ongoing consent is local to the device, profile, tracker connection and
selected media shares. Reject mixed or managed-server grants rather than
silently narrowing them. Reviewed one-time imports and playback reporting
are separate permissions.

New enrollment includes existing watches and resumes in the selected
categories. Respect older exclusions. Editing a grant is different: additions
require a complete current snapshot and exclude existing observations for
the added selections. Retained pairs keep receipts and proof. Re-added
shares cannot inherit them. Publish the edited grant only after all its
ledger pages are durable.

Only advance or complete a synchronized resume when fresh destination
evidence exactly matches the saved fingerprint from a verified readback
or matching resume. Never infer proof from a legacy ledger. Rewinds,
independent edits, active playback and unresolved competing records stay
protected, even outside the current batch or selected categories. Recheck
scope and evidence at dispatch. A reviewed import can restore proof only
for its original enabled grant.

Fingerprint large snapshots off the main actor. Unmatched observations
have no write target, so flush their receipts once per dirty page per
library. An interruption may repeat comparison. A later index hit for the
item or its series allows another comparison, not a write. Keep ambiguous
review receipts held. Persist a hold before dispatch and retain it on an
uncertain outcome until readback and receipts are durable.

## Reviewed tracker export

Export watched titles from one selected server user and library, not a
reconstructed play log. A partial rewatch can preserve `hasBeenPlayed`
while `isPlayed` is false. Its recency is not the prior completion date.
List membership and aggregate counts do not prove an episode was watched.
Protect planned, paused or dropped parent entries only on exact series
identity and within any stated season.

Preflight the whole selection. Recheck server state, playback, scope and
remote evidence at each dispatch. Persist the target receipt after those
checks and before sending. Only proven non-delivery permits removing it.
Even a confirmed play later deleted remotely must not be recreated by a
retry. Readback can establish presence, not who wrote it.
