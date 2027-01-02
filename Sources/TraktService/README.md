# TraktService

Register `https://plozz.app/auth/trakt/callback` exactly. Set only the public
`TRAKT_CLIENT_ID` in `Config/Secrets.local.xcconfig`. OAuth uses
`auth.trakt.tv`, not the media host `api.trakt.tv`. Refresh requires the
same redirect as sign-in.

## Shared profile authorization

Use [CoreTrackerAuth](../CoreTrackerAuth/README.md) for every token consumer,
including queued writes. Capture the connection context before starting
device or browser authorization. Carry it through publication so a delayed
approval cannot undo a sign-out.

Devices can share an access token, but only one may exchange the single-use
refresh token. With shared refresh enabled, wait for the conditional cloud
write to succeed before exchanging it. Retry publication from the local
journal, not the exchange. A lost successor can require reconnecting the
profile. Expiring the claim cannot make the old token safe to reuse.

## History reads

Keep movie and episode watches and pauses separate. A watch-date cursor
misses backdated plays, deletions and replacements with the same play count.
The watched-title summary identifies titles to recheck, not individual
plays. Trakt can return a headerless summary. If pagination is advertised
but does not prove the summary fits one page, read the category instead.
Refresh changed playback lists in full. There is no pause deletion cursor.
On an unchanged read, reuse the validated in-memory snapshot only after
checking live activity, the account, connection and cache generation.
Bind write verification to the new read, never a cached access token.
Retry at most one unreachable or transiently failed GET per history read.
Do not retry a server error with `Retry-After`. Rate limits use their own
cooldown. Never replay a mutation.

History and playback pages require pagination headers, unique record IDs
and stable activity timestamps. For long filtered histories, check the last
page in the first concurrent batch and consume it in order if the reported
total holds. If filtered pages overlap or totals change, discard them and
try the complete list once. On an automatic cold Home read, also probe the
combined tail. If it is empty and the preceding page is the corrected end,
finish validating the current batch and switch to independent ranges.
Skipping pages never produces a complete snapshot. Require at least the
corrected count and all known plays before using those ranges for display.
After a watch or removal, pages can overlap or disagree on the total.
Never append a stale page.

For a long first read with Trakt as the only tracker, Home can show
recent progress before the scan finishes. Check pauses against the
ordered first page. Show only playable cards newer than the page boundary
and every unresolved episode. A rewatch can suggest a successor only
after checking the leading show's history fits one validated page and
honoring its pauses. Run that check alongside pagination and cancel it
when the full read finishes. Provisional progress never seeds the cache,
widgets, Upcoming or tracker writes.

Upcoming can use that first page to find candidate shows, not to infer
unwatched episodes. Verify the show's complete history, unchanged activity
and the authorized server roster before displaying a future release.
Keep it out of saved and widget results until the normal refresh confirms it.
On relaunch, show the same viewer's saved dates instead of scanning for a
preview. Recheck the calendar when history settles.

Verify the count and known IDs with independent date ranges. After the
first four concurrent pages agree, read up to eight range pages together
and validate them in order. Overlap by one
second for exclusive boundaries and accept only identical duplicates in
that overlap. If range membership disagrees, read movies and episodes
separately. After a truncated tail, check the larger category first so
another shifting total can stop the scan early. Require every known play
ID, including disputed page IDs confirmed by the ranges, and either the
original count or exact agreement with the range records. Recovery must
retain cached plays in categories
whose activity did not change. Never merge inconsistent reads.
This recovery is not for playback or export.

If category totals still shift or disagree, tracker-only Home may display
the two validated date ranges when they cover every known ID. Validate
pause pagination and recheck activity and authorization before display.
If individual records fail validation or have malformed fields, Home can
use the remaining observations. Record IDs must still decode and be unique.
Ignore a malformed ID only when the other IDs and the observation still
validate. Report affected counts, not titles or IDs. Store partial results
separately, never replace a complete read with them, and require a
complete snapshot for sync, unwatch and remote pause removal.

For 15 minutes, even across relaunches, automatic Home reads can reuse
display-only observations for the same activation. Read the disk baseline
alongside live activity; recheck its scope, generation and expiration
before reuse. A pause change fetches only the affected playback category
and saves pauses separately from watches. Read the files together only
when their original save time and watch stamps agree. When watches
change, compare title summaries and replace changed titles, falling
back to a wider read when the delta can't be established. Recheck
activity after fetching changes. The result remains display-only.
Explicit Retry, a new grant and the first and final
post-write checks bypass this reuse. Intermediate post-write checks
refresh pauses even if activity is delayed. If a pause disappears,
read watches in the same check so a completion isn't missed. Playback
and title updates do not extend the watch deadline.

Trakt stores dropped shows in `/users/hidden/dropped`, not the watchlist.

## Playback and historical writes

For unwatch, verify every matching play again, then remove only those
history IDs. A later play can keep the title watched. After a write,
retry a delayed activity read, never the write itself.

A scrobble stop at 80% can record a watch. A scrobble 409 means the play
was already recorded, possibly by another client. Do not retry an accepted
scrobble because its diagnostic receipt was unreadable.

`/sync/history` does not deduplicate equal item/date submissions. Export
only one native movie or episode with a known watch date. Bind the receipt
to the owner's UUID, media kind and native ID. Check current playback and
watchlists too: a planned season protects episodes in that season.

Reauthorize after waiting for the export writer. Do not follow redirects
or replay a lost reply. Require one addition, no updates or missing titles,
and independent readback of the same play date. Presence alone cannot show
which client wrote the play.
