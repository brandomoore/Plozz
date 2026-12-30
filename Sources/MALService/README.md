# MyAnimeList

The connected account page on TV and mobile offers **Compare with server
history**, using the shared reviewed import flow. Existing planning-list and
playback integration remain separate.

## Planning and playback writes

Planning-list Add creates only an absent entry; Remove deletes only a confirmed
`plan_to_watch` entry that is not being rewatched. Each attempt rechecks the
exact authenticated anime detail, including on replay. An omitted
`my_list_status` requires a complete authenticated list (see below); a missing
field, failed page or missing rewatch flag cannot authorize a destructive write.
A protected Add does not confirm planning membership or propagate removal on
the next refresh. Removing an imported film checks the exact planning entry
even if the import labeled it as a series. Queued work uses the latest token
for the same profile and connection; changing either invalidates it.

Playback uses an exact native or mapped catalog ID, never a title search. A stop
at 80% or later can complete a movie or advance a series from absent, planning,
watching or dropped (watching a dropped show picks it back up). Earlier episodes do not rewind progress. Only ordinary first-season
or explicitly absolute numbering qualifies; no later-season offsets or
multi-episode counts are guessed. A known final episode can complete the title.
Existing rewatch, completed and on-hold states are preserved.

These are list mutations, not timestamped play records. Local watchlist,
playback and reviewed export writes are serialized; MAL does not support a
conditional PATCH or DELETE against the status read. Another client can still
edit the entry between requests, and MAL owns completion-status side effects.

For queued episode completions without native anime IDs, the shared tracker
runtime also accepts a unique AniBridge link when TMDb and TVDb both confirm
the same first-season list number in both directions. An aired-order detail
page uses only that shared range when both series IDs match. Display-only
offsets and split seasons do not authorize these writes.

## Dropped shows

The destination reads the viewer's `dropped` list with each entry's
`updated_at` for Plozz's dropped-show sync. Dropping sets `dropped`; undropping
a dropped entry restores `watching`, or `plan_to_watch` when no episode was
watched. Entries already in the requested state are not written.

## Read-only list progress

The adapter reads `/users/@me` and every `/users/@me/animelist` page using the
captured profile connection. It omits the status filter and requests `nsfw=true`
because the default filtering can omit entries from the user's list. This does
not override Plozz parental/library admission or publish the list.

Each page must decode completely, contain unique positive IDs, and remain within
the 1,000-row/8 MiB bound. List-update dates cannot move forward in descending
pagination. A next link must have the expected origin, path and contiguous
offset; only its checked offset is reused in a freshly constructed request.
One hundred pages is the maximum; reaching the bound without explicit exhaustion
is an error. The initial owner can come from the connection check for the same
profile, grant and access token. The final owner check always goes to MAL.
Missing pagination metadata, partial records, repeated entries, changed scope,
HTTP errors and cancellation never publish a partial comparison. No retries,
activity cache or atomic remote snapshot are implied.

Status, episode count, repeats, personal score out of 10 and update timestamp
remain typed title-level evidence. Zero score is unrated, absent counts stay
unknown, and the documented legacy episode-count spelling is accepted only when
it does not contradict the canonical field. Rewatching never becomes completion.
Completed records without an explicit rewatching flag are rejected rather than
interpreted as new completion. Fuzzy start/finish dates are not exact play
timestamps and are not imported.
Only an explicitly completed movie with an exact server identity can offer a
watched flag, behind the shared per-server confirmation and source/server
rechecks. Series aggregates never become individual episode writes.

In tracker-only mode, the shared history loader maps MAL progress onto verified
TMDb season ranges using AniBridge v3. Overlap with other trackers counts once;
completing a cour does not complete a combined show. Refreshes still read the
complete list. A 429 defers further automatic reads for that connection until
Retry-After expires (one minute if unspecified), retaining its last complete
snapshot.

History uses the facade's existing token-refresh path. Its guarded save now
propagates storage errors and rejects a replaced grant or profile before storing
the result; a failed refresh does not proceed to history reads.

A separate, explicitly approved ongoing permission can import newly completed,
exactly matched movies, never series episode counts or resume points. The
[shared consent lifecycle](../FeatureSettings/README.md) preserves the stored
identity across token refresh and relaunch, replaces it on each new sign-in,
and revokes device-local permission before removing credentials. Failed saves
or removals are explicit connection errors, not success.

Contract: [official API v2 reference](https://myanimelist.net/apiconfig/references/api/v2).

## Reviewed movie-completion export

**Export server history** on TV and mobile uses the
[shared reviewed exporter](../CoreModels/README.md#reviewed-tracker-export).
Only exact MAL IDs resolving to movies qualify. The authenticated owner is
checked around target reads. An omitted `my_list_status` field does not prove
absence: that path reads the complete authenticated list, subject to the same
pagination and scope checks above. Explicit `null` represents an absent entry.
Existing planning, watching, paused, dropped and rewatching entries are protected.

After selection and confirmation, the writer sends only `status=completed` to
`PATCH /anime/{id}/my_list_status`. It sends no dates, scores, repeat counts,
notes or episode counts; MAL owns its normal completion-status side effects.
The reference's OpenAPI operation and existing client use PATCH; its legacy PUT
sample is not a separate transport contract.

The acknowledgement has no owner or title ID, so successful status alone is not
enough: an independent authenticated target read must establish completion.
Uncertain writes keep durable receipts and are never automatically retried.
Refresh uses the existing guarded token-save path and preserves connection
lineage; profile changes, replacement, cancellation and disconnect fence export.
This is movie list status, not per-play history or anime-series backfill.
