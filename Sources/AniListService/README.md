# AniList

Profile-scoped anime tracking and planning-list integration retain their existing
connection and playback paths. The connected account page on TV and mobile also
offers an explicit **Compare with server history** action.

## Planning and playback writes

Planning-list Add creates an entry only when `Media.mediaListEntry` is explicitly
null. Remove deletes only the authenticated viewer's verified `PLANNING` entry,
using its list-entry ID, not its media ID. Replayed intents read again.
A protected Add leaves the local watchlist intact: a missing planning row is
not evidence of a later removal until the title is actually observed there.
Native planning imports can label a film as a series; removing that binding
checks the exact entry and its status, not its playback format.

A stop at 80% or later can complete a matched movie or advance a series.
Playback uses native or mapped IDs, never a title search. Only an absent,
planning, watching or dropped entry is eligible; watching a dropped show picks
it back up. A positive first-season number in
ordinary order, or an explicitly absolute episode number, may advance a counter;
later season-relative numbers, specials-season items, unsupported orders and
multi-episode files are skipped. A known final episode can complete the title.
An existing watching entry needs only a progress update unless it completes.
Scores, notes and repeats are not sent. Tracker completion may have its own
side effects.

For queued episode completions without native anime IDs, the shared tracker
runtime also accepts a unique AniBridge link when TMDb and TVDb both confirm
the same first-season list number in both directions. An aired-order detail
page uses only that shared range when both series IDs match. Display-only
offsets and split seasons do not authorize these writes.

Watchlist, playback and reviewed export serialize their final checks and writes
within this process. AniList does not offer a conditional status/progress update
or delete: another client can still edit the entry between read and write.

## Dropped shows

The destination reads the viewer's `DROPPED` entries with their `updatedAt`
time for Plozz's dropped-show sync. Dropping saves `DROPPED`; undropping a
dropped entry restores `CURRENT`, or `PLANNING` when no episode was watched.
Entries already in the requested state are not written.

## Read-only list progress

The history comparison issues GraphQL queries, never mutations. It reuses the
authenticated viewer ID from the current connection check when available, then
reads `MediaListCollection` in chunks of 500, including non-planning states
and private entries visible to that viewer. Each chunk must identify the same
viewer, collection owner and row owner. Entries can belong to multiple groups;
only identical observations across groups are merged. Media IDs must descend
across chunks. Every nonterminal chunk must contain 500 unique titles.
`hasNextChunk` can lead to an empty final chunk at an exact multiple. Reads
are bounded to 50,000 entries and 8 MiB per response.
Null data, partial GraphQL errors, wrong owners, repeated pages, malformed entries,
HTTP failures and cancellation reject the comparison rather than dropping rows.

Observations preserve title-level status, episode progress, repeats, the personal
score normalized to 10, and the entry's update timestamp. An update timestamp is
not a watched date. Missing progress is not zero; score zero means unrated.
The reader requests no notes or custom-list contents and does not guess IDs from
titles. Profile changes, replaced tokens, disconnect and page exit revoke work.
Read requests do not retry or refresh credentials through another auth path.

Only a completed entry explicitly identified as a movie can offer a watched-flag
import, after an exact library identity match and the shared explicit approval.
Series counts never become episode writes; planning, dropped and
rewatching states do not clear or rewind server history. Fuzzy dates, rewatch
counts and catalog durations do not become historical play timestamps or resume
seconds. The shared import owner rechecks relevant tracker evidence and fresh
server state before writing through the existing outbox, without scrobbling the
import or expanding to unselected servers.

In tracker-only mode, the shared history loader uses reciprocal AniBridge v3
ranges to display progress on TMDb seasons. It uses AniList's own numbering,
not the linked MAL entry's count. Overlapping watches count once. The mapping
cache contains no account data; refreshes still read the complete list. A 429
defers further automatic reads for that connection until Retry-After expires
(one minute if unspecified), retaining its last complete snapshot.

This is an on-demand paginated read, not an atomic remote snapshot or permission
for ongoing imports. Source activity may change between requests; duplicate/order
checks and the approval-time recheck reject detectable stale evidence. Missing
entries never cause destructive server operations.

A separate, explicitly approved ongoing permission can import newly completed,
exactly matched movies using the shared controller. It cannot import series
episode counts or resume points. Refresh/relaunch and disconnect/reconnect use
the [shared consent lifecycle](../FeatureSettings/README.md); legacy tokens
remain readable, and every new sign-in saves a new connection identity.

Contracts: [MediaList](https://docs.anilist.co/reference/object/medialist),
[PageInfo](https://docs.anilist.co/reference/object/pageinfo),
[Query](https://docs.anilist.co/reference/query).

## Reviewed movie-completion export

**Export server history** on TV and mobile is separate from imports, ongoing
sync and playback reporting. It reads the selected server user's movie library,
then requires title selection and explicit confirmation. Only exact AniList or
MAL IDs resolving to an `ANIME`/`MOVIE` qualify; two supplied IDs must agree.
Targets include the authenticated viewer and canonical AniList media ID. Missing
list-state fields, foreign owners, conflicting IDs and non-movie formats fail
closed. Existing entries, including planning, paused, dropped and rewatching
states, remain unchanged.

The [shared exporter](../CoreModels/README.md#reviewed-tracker-export) rechecks
server state and current tracker evidence before sending
`SaveMediaListEntry(mediaId: ..., status: COMPLETED)`. It sends no dates,
episode progress, repeat counts, scores or notes. It does not invent an anime
series' watched episodes or impersonate a playback session. AniList owns its
normal completion-status side effects; this is not per-play history.

Receipts survive relaunch and block uncertain retries. The acknowledgement must
identify the requested media, viewer and completed status; a separate query
then establishes current state. Transport failures and partial GraphQL errors
are uncertain, not proof of rejection. There is no automatic retry or token
refresh path. Profile changes, credential replacement, disconnect and closing
the page fence further work. Remote edits can still race these non-atomic reads.

Mutation contract: [SaveMediaListEntry](https://docs.anilist.co/reference/mutation#savemedialistentry).
