# WetrakrService

Register `https://plozz.app/auth/wetrakr/callback` and set the public
`WETRAKR_CLIENT_ID` in `Config/Secrets.local.xcconfig`. Use
[CoreTrackerAuth](../CoreTrackerAuth/README.md) with the separate
`wetrakr.oauth` account. A 403 can mean the request was blocked before
authorization. It does not prove that the grant expired.

## Request limits

WeTrakr reports `X-Quota-Reset` in seconds until reset, not Unix time.
Without it, use the next UTC midnight relative to the server's date.
Zero app or user quota stops requests even on success. The plan counter
`X-Quota-Remaining` is advisory until `QUOTA_EXCEEDED`. Keep app-wide
and credential cooldowns separate.

Run network authorization before entering the serial export write gate.
Authorization uses the same gate and would deadlock inside it. Recheck the
captured scope and cancellation inside the gate before sending.

## Planning list

`last_activities` can advance before journal entries appear. Overlap reads
and deduplicate by event ID. An empty journal can advance only to its
visibility watermark. Discard the baseline on expiry and before every
write, even if the response is lost. Otherwise a delayed addition can look
like a native removal.

Keep native IDs scoped to media kind. A missing external ID cannot prove
absence. Bind each batch retry key to the delivery identities and exact,
deterministically encoded body. Check counts by kind and match failures to
individual titles. An ambiguous reply cannot settle the whole batch.

## Playback and history

Live episode reports use series IDs and coordinates, including season zero.
A queued completion can use an episode ID instead. Keep the original
capture time and retry key. Ordinary watches allow rewatches; reviewed
exports do not. For an unknown export date send `tracked_at_unknown: true`,
not the current time.

Compact history uses opaque `X-Pagination-Next` cursors. Exhaust them and
check the stable item count. Refresh playing lists even when activity is
unchanged: playback clocks can move without a new stamp. Accept compact
and nested pause records. Reuse watched history only with a matching stamp.

For unwatch, remove matching play IDs, not a title ID. Require the full
deletion count and no missing IDs. Refresh without the old watch cache.

For export, verify media type even on the movies route. Check episodes
against the parent, by-number lookup and native detail. A single play
proves presence. Only an empty first page with zero total and no further
pages proves absence. Missing interactions are not evidence of an empty
history.
