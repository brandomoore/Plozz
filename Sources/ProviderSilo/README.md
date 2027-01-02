# ProviderSilo

Use Silo's web base URL and native `/api/v2`, not its Jellyfin listener.
Check advertised capabilities for device pairing protocol 2 and playback
protocol 3. The server installation, client device and selected Silo profile
are separate identities. The server profile owns library access and history.

## Sign-in and renewal

Silo can advertise a public alias during LAN pairing. Rebuild its `/activate`
link under the selected base path with the public user code. Never forward
the foreign query. Approval consumes the code when Silo creates the login.
A lost reply followed by `consumed` requires a fresh code.

Synced enrollment requires `session_binding`. Verify the challenge and the
server, account and profile before accepting a separate device session.
Never copy a PIN proof. A `403 profile_verification_required` asks for the
saved server profile's PIN, not a new login.

Mark refresh pending before sending it. Restore the old credential only on
proven non-delivery or an explicit `503 provider_unavailable` or
`503 dependency_unavailable`. For those refusals, persist the retry deadline.
An arbitrary 503 or lost response does not make a rotating token safe to reuse.

## Media requests

Recheck `/requests/status`, the selected profile and the title before posting.
Always send explicit season numbers: omitting them requests every incomplete
aired season. Never replay a create after a redirect, lost response or sign-in.
Only a matching active receipt confirms the request.

## Catalog and Home

Silo binds `limit` into each catalog cursor. Keep it fixed through the last
page and trim locally. For two or three alphanumeric characters, `q` matches
exact titles only. Supplement it with a bounded `title contains` query.

An episode's content ID can encode its series ID, not its own external ID.
For tracker matches, use the series IDs carried from detail, never the
season's own TMDb ID.
Explicit IDs win. Personal collections use `user_collection` and do not
establish library membership. Keep them distinct from `library_collection`.

Dismissed titles can remain in `/progress`. Only Home sections establish
membership. A series card can name a different playable episode. Check the
playable content ID against enabled libraries, not the title. A row in the
layout can be absent from bulk sections. Check its items endpoint before
calling it empty. Skip a stale catalog item's 404, not an endpoint failure.

`unplayed_count` includes in-progress episodes. Missing counts stay unknown.
Prefer progress duration, then a single file's seconds, then rounded catalog
minutes. Do not choose a file arbitrarily when several versions exist.

An empty `ratings` array means the server chose no scores. Only an absent
list permits enrichment. Dolby Vision profile 8 alone does not imply HDR10.
When `dv_bl_compat_id_present` is true, an omitted value means zero. When
false, ignore the number.

## Playback and media access

Keep signed URLs in the login's in-memory session store. A signed `st` is
not account authentication. Add `token` only at resolution, for the issued
session path under an approved server base. Preserve the other signed query
bytes. Never rewrite an absolute node URL or send the account bearer to it.

Request a fixed file when supported. Even without that extension, release
plans that substitute another file, offset the source clock or prevent
seeking. Check the effective transcode recipe, not just the request. Reserve
192 Kbps for stereo AAC when applying a total bitrate cap.

Negotiate the next episode on demand. An idle session can expire before
its signed URL. Keep `/playback/` outside the browsing cooldown so a catalog
429 cannot suppress progress or cleanup. Reuse the stop ID on retry.

External players cannot refresh the bearer. For API-hosted media require
coverage for the full file plus five minutes. Check any signed expiry too.
External playback and scheduled channels request
`progress_persistence: client` so cleanup cannot invent watch history.

Channels require `original_http` starting at zero. A lost start reply can
be recovered with the identical attempt ID and request bytes. Retire pending
starts and rejected sessions before opening another channel. Stop without
sending a final position.

Consume subtitle candidates before posting. A lost reply can still cost a
download. Resolve the returned sidecar through the native API even for
node-hosted video. Pin `file_id` and `downloaded_subtitle_id`; the track
number in the URL does not identify the sidecar.

Offline copies use the device download registry, not playback sessions.
Reconcile an uncertain create against the registry before retrying. Check
the download ID, revision and file against the manifest before transfer.

## Remote control

Each control connection needs a new ticket, sent as a WebSocket subprotocol
and never in the URL. Silo can repeat a command after a reconnect, so answer
a command ID it has seen with the earlier result instead of running it again.
