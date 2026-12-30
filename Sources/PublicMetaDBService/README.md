# PublicMetaDBService

Manual watch edits use the active tracking grant, not general account
access. Marking watched preserves pauses and existing plays. Unwatch
only verified matching plays and confirm their absence before refreshing.

## Connection and consent

The [external API](https://publicmetadb.com/api-docs) uses a personal key.
Disconnect removes the saved connection, not the key on the website.
Replacing a key creates a different connection. Old playback sessions,
list deliveries and [ongoing imports](../CoreModels/README.md#ongoing-tracker-import)
must not follow it. Check authorization after waiting for quota, not just
when queuing a request.

Browser pairing depends on the site at `plozz.app/pmdb` serving the pairing
code. The QR fragment pins the app's ephemeral public key. Manual code entry
also trusts the relay to supply that key. Neither the API key nor the
redemption secret belongs in the URL. Cancellation invalidates the handoff
locally even if the relay is unreachable. Keep direct key entry available.

## History and playback

Watched history is paginated by account, not filtered by title. Read all
pages before deciding a play is absent. A validator covers one page only:
a `304` on page one says nothing about older watches or resume pages. Never
use an incomplete read as an empty history or infer deletion from an import.

Episodes use the parent TMDB ID and TMDB coordinates. With other or unknown
numbering, require independent proof of the episode and parent at those same
coordinates. Do not translate numbering, split combined files or substitute
show IDs for episode IDs.

- Resume uses whole milliseconds. Truncate player samples before comparing
  them with readback. The API rejects fractions. Send season and episode zero
  for movie resumes: omitting them misses the existing upsert key. Those
  zeros are storage fields, not episode identity.
- Below 2% the service ignores progress. At 80% it clears the resume.
  That is not a watched play. Plozz reports completion separately at 90%.
- Omitting `watched_at` requests the current time. Explicit null means an
  unknown date. The service may return an empty string for unknown, or a
  space instead of `T` in a timestamp. A missing response field is invalid.
- Backfill can use `dedupe=true`. Real playback cannot: it would suppress
  rewatches. A partial rewatch's timestamp is not a prior completion date.

## Writes and readback

Local serialization cannot exclude a server plugin or another client.
The API offers no compare-and-swap. Recheck the reviewed values before
dispatch. A timeout, malformed success or lost connection after dispatch
can mean the write landed. Keep the attempt receipt and verify independently
rather than replaying it. HTTP 207 can include individual failures.

- For play deletion, check the whole selection first, then the exact record
  and date before each removal. Stop at the first unconfirmed result.
  Never substitute a title-wide reset or roll back confirmed removals.
- Watchlist consent covers one list and its observed visibility. Adding a
  show can undrop it. Remove the observed list item, not the list. A retry
  of a settled delivery must not undo a subsequent external edit.
- Picks exposes at most 100 recommendations even when the candidate total
  is larger. This exception does not apply to list or history validation.
- Only `Overall` contributes to the community badge. The API rejects
  whitespace in new rating labels. A capped ratings view cannot prove
  absence for a contribution edit.
- Check both forward and reverse matches before publishing an external ID.
  Anime mapping totals count chunks, not groups. Replacing a logical season
  replaces the current key's chunks, not a displayed contributor's. Verify
  the returned chunks together in one group. Contributor names do not
  establish ownership.
