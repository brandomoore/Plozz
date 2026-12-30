# SimklService

Profile-scoped Simkl connection, playback reporting, watchlist destination and
on-demand server-history comparison. Credentials stay in the existing token
store; a comparison does not enable playback reporting, ongoing history sync,
or server mutations.

## Dropped shows

Plozz's dropped-show sync reads `/sync/all-items/{shows,anime}/dropped` and
moves a show with `/sync/add-to-list` to `dropped`, or back to `watching`.
Simkl doesn't report when a show was dropped, so those reads carry no date.

## History comparison

`SimklService.historySnapshot(expectedConnectionID:)` binds every GET and its
response to the current connected profile generation and credential identity.
Switching away and back, reconnecting, or replacing the grant invalidates an
earlier comparison. Cancellation and HTTP failures remain failures.

`SimklHistoryReader` checks `/sync/activities` while loading the last complete
snapshot for this profile and activation. Unchanged activity needs only that
request after relaunch. A first read loads shows, movies and anime sequentially.
Later comparisons check activity first and fetch only
changed history categories, passing the previous snapshot's exact `all` value
as `date_from`. An explicit null means that activity has never occurred; a
missing required field is still an error. Without both an old and a new `all`
timestamp, or if a changed list timestamp does not advance past the prior
watermark, the reader takes a full snapshot. Export comparisons keep list
evidence in memory only.
Only a complete, validated read replaces the cache. This is not
a background poller or a durable synchronization engine.

Reads request `extended=full`, `include_all_episodes=original`,
`episode_watched_at=yes` and `episode_tvdb_id=yes`. Simkl builds each unpaginated
response in full; a documented `max_items` rejection splits that type by status,
and failure of any split rejects the comparison. Missing categories in an empty
object are valid; malformed, duplicate, unrelated or partially read categories
are not. Before/after activity must agree. This is activity evidence, not an
API-provided cross-request transaction.

Removal activity triggers a fresh IDs-only reconciliation. Removing an item or
an episode from Simkl removes read evidence, never fabricates an explicit
unwatch or resume-clear instruction. Changed playback activity or watched state
refreshes the current paused-playback set because a delta cannot reveal removed
sessions. Reaching its 10,000-record limit rejects a potentially truncated read.
Paused percentages strictly between 0% and 100% may be applied to the measured
duration of the matched media-share file, never a managed server.

Completed movies are watched-state observations, not individual play counts.
Only originally recorded episode rows become episode observations. For display
in tracker-only mode, a single numbered episode with only parent IDs can match
by show identity and season/episode coordinates, as with Trakt. Imports need
matching, distinct episode and parent IDs plus matching coordinates. Bulk show
completion and anime counters remain aggregate observations. The unknown-watch
date sentinel (`1970-01-01T00:00:01Z`) stays unknown. No rewatches or episode order
are invented, and PRO/VIP rewatch-session reads are not requested.

Tracker-only display also looks up regular AniDB episodes in the public
[AniBridge v3 mappings](https://github.com/anibridge/anibridge-mappings).
Plozz downloads the catalog without sending history or account IDs, caches it
for a week and can reuse a stale copy offline. Only unambiguous, reciprocal
one-to-one ranges add TMDb season coordinates. A regular episode can match a
TMDb special only when a direct mapping agrees with a reciprocal range through
a regular TVDB season. Nonoverlapping absolute numbers
within a season can match the same watch without increasing the series count.
These aliases never enter Simkl snapshots or authorize sync writes.

When mappings are cached, the tracker-only loader publishes the mapped history
in one revision. A first download does not block the initial history. Unchanged
reads reuse the installed index while the same connections and revision remain
active. A mapping refresh can still update badges without new Simkl activity.

The current detailed playback documentation uses `paused_at`; some published
schemas still use `watched_at`. Both shapes can retain percentage observations,
but only an explicit `paused_at` becomes a pause date. These observations cannot
authorize server progress writes. Simkl returns only show IDs for a paused TV
episode. In tracker-only mode, Plozz can display its resume position when the
library agrees on the parent identity, single-episode coordinates and a
non-placeholder episode title. Import and export still require exact identities.

Tracker-only **Mark as Unwatched** uses [episode-level removal](https://api.simkl.org/api-reference/simkl/remove-from-history)
only for an exactly matched original TV episode. Removing a movie would also
remove the list entry. Neither a mapped anime episode nor a rewatch session
is a valid target for this operation.

TV and mobile use the shared `TrackerHistoryImportSession` and approval UI.
The destination is the exact active Plex/Jellyfin server user, not a parallel
tracker-owned history store. Existing conflict, parental authorization,
current-item revalidation, cancellation, outbox and readback safeguards apply.

**2-way sync** saves permission for selected media shares, not managed server users.
Enrollment automatically imports existing watches and eligible pauses for the selected
shares. Foreground checks and **Sync now** use the same
activity-gated reader. No background polling timer is started. Removals and
aggregate counts do not identify a resume position.
No PRO/VIP rewatch session is created. See the shared
[consent and disconnect contract](../FeatureSettings/README.md).

## Reviewed server-history export

The internal reader's opt-in `includesListStates` mode retains non-completed
movie list states and parent show/anime list states as protection evidence.
It uses the same activity-gated complete reads, delta replacement and removal
reconciliation, without additional requests or invented play/resume records.
The mode is fixed for each reader's cache lifetime. Existing import and ongoing
sync readers leave it off and retain their previous observations.

**Export server history** uses the shared source/library, selection and
confirmation page on both platforms. It currently supports exactly identified
movies in Simkl's movie catalog. Series, episodes and anime-catalog entries
are not exported. The documented episode list exposes native episode IDs but
not corroborating external episode IDs; coordinates alone are not an exact
cross-provider match. The UI states the movie-only scope.

Resolution reads an unfollowed `/redirect?to=simkl&type=movie` response without
a bearer token, then verifies the canonical movie's actual type and external
IDs. It never follows the Location URL, searches titles or treats a movie path
alone as proof. Authenticated owner checks bracket reads; source metadata stays
out of durable canonical receipt identity. Per-title checks reuse the complete,
activity-gated protected-state reader instead of guessing absence.
Playback protection covers the paused sessions exposed by Simkl, not an
undocumented view of active playback in every other app.

The historical `/sync/history` write sends only one exact movie, an explicit
known date or documented unknown-date sentinel, and `is_rewatch: false`.
It never enables `allow_rewatch`, changes ratings/memos, or expands shows.
Exact added counts, echoed identity/date, resolved catalog/status and empty
not-found buckets are checked before independent history readback. A lost or
partial acknowledgement remains uncertain; later presence is not authorship.
Simkl does not document request idempotency keys. The shared durable receipt
prevents local replay, even after history is removed remotely, but optimistic
checks cannot make writes atomic with other apps.

All Simkl clients share a serial application-scoped request gate, including
connection, history, playback and watchlist traffic. It paces reads below ten
per second and writes below one per second for the current V1 PIN integration.
Full export authorization runs outside that gate; current-scope validation runs
after pacing and immediately before dispatch. Watchlist mutations and
playback/history reporting also recheck the captured credential and the token
store's in-memory authorization generation. Switching profiles (including away
and back to identical credentials), reconnecting or replacing a grant
invalidates queued work without changing durable reconciliation identities.
Cancellation after transport dispatch retains an uncertain export receipt.

Quota refusals retain a cooldown; a successful response reporting zero remaining
quota blocks further requests until the next US Eastern midnight. There is no automatic retry or OAuth
credential/version migration. Server-side V1 limits still span other devices.

## Contracts and verification

Current official references:

- [Sync lifecycle](https://api.simkl.org/guides/sync)
- [Activities](https://api.simkl.org/api-reference/simkl/get-activities)
- [All-items response and limits](https://api.simkl.org/api-reference/simkl/get-all-items)
- [Playback records and retention](https://api.simkl.org/api-reference/simkl/get-playback-sessions)
- [Dates](https://api.simkl.org/conventions/dates)

`SimklHistorySnapshotTests` exercises read-only requests, original episode
evidence, aggregation, activity-gated deltas, removals, failed-read recovery,
caps, malformed responses, cancellation and profile/grant invalidation.
Fixture tests are not authenticated playback or tracker/server round-trip
acceptance. Those require dedicated accounts, exact allowed media and
separately authorized remote mutations.

`SimklHistoryExportTests` covers exact identity, dates, protected state,
acknowledgements, uncertain delivery and replay fencing through the production
factory. `SimklRequestGateTests` covers pacing, persisted quotas and queued
credential/profile changes. Networking tests exercise actual loopback redirects,
and the shared native export scenario covers both servers on TV, iPhone and iPad.
