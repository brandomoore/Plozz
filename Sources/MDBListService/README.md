# MDBListService

Register a Device Code app and set `MDBLIST_DEVICE_CLIENT_ID` in
`Config/Secrets.local.xcconfig`. Request `write` even for authenticated
browsing. Keep the issuing client ID with the grant for refresh. Never put
an API key in a URL.

Grants for the same account share quota cooldowns, not cached content.
`X-RateLimit-Reset` is a Unix timestamp. A successful request with zero
remaining allowance can block the next request.

## Lists and ratings

Fetch public `/lists/owner/slug/json` feeds without account credentials.
For owned lists, a ranked, unified response can fail to decode. Retry
without those options, not as an empty list. A network outage can justify
an expired API page; access denial or a missing list cannot.

The Supporter episode breakdown uses TMDb season and episode numbers.
Verify the order before indexing it. Never substitute the show's score.
Personal ratings use the episode's own TMDb ID and need no breakdown.

## Playback and history

Even start and pause can record a play. Send `min_progress=90` and keep
live reports below 90%. The playback outbox owns partial stops and sends
completions to `/sync/watched?report_added=true` with the original time.
Do not also send a stop for a completion. A matching `added=false` receipt
confirms an existing play.

Use `server_time`, not the device clock, for the 30-day journal window.
Rebuild when it expires or watch activity advances without a new journal
revision. Read paused sessions afresh. Retry a changing snapshot once.

Tracker-only unwatch clears a flag, not a play. Require a single dated
watch, fresh cross-tracker evidence and one confirmed removal. Reject
conflicting `removed` and `deleted` counts.
