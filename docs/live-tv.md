# Live TV

Live TV combines IPTV playlists, server tuners and scheduled library channels
in the active profile’s guide. See the [feature map](features/live-tv.md) for
what viewers can do on each platform.

## Source access

An account, its enrollment in the guide and permission to watch are separate.
Removing a server from the guide suppresses automatic enrollment for that
profile. It does not sign the viewer out. After a server check, read the
current authorization, enrollment and suppression again before saving. A
viewer may have removed, disabled or renamed the source during the request.
Never replace an unreadable source document with an empty one.

An explicit `false` suppression record means the profile enrolled the
account. No record means no decision. Use that distinction for automatic
mobile tab visibility and restoring tuners in Settings. A synced server
descriptor alone neither enrolls a tuner nor grants access.

A visible row is not permission to tune. Recheck the profile, source approval
and effective server user after asynchronous work. Release any stream opened
under an authorization that no longer applies.

When switching channels on the same engine, wait for the old source to
close before probing the new stream. A single-connection provider can
reject the probe itself. The engine bounds the wait at five seconds.

Home reads a local snapshot, not the lineup. Require the actual active profile
in the roster before showing its cards. A fallback display profile cannot
grant approval. Scope saved cards to persistent credential revisions, not
temporary Plex Home overrides or token hashes. Logo URLs can contain secrets.
Reject plaintext cards with URLs and treat a missing decryption key as a cache
miss. Send selections to Live TV for authorization and tuning.

## Diagnosing disappearing sources

Use **Send Diagnostics** before removing or re-adding the account. The report
captures the current account selection, profile and storage namespaces, saved
sources and enrollment suppression without refreshing the provider.

Compare the source journal’s storage reads with the enrollment decisions and
catalog imports for the same account. A missing source, a failed read and a
saved source excluded from the guide need different fixes. Check storage
errors and discarded events before inferring that no change occurred. The
journal keeps at most 48 hours, 512 events and 256 KiB across launches.

## Channel-name presentation

**Clean channel names** changes IPTV display text only. A custom name wins.
Use original names for guide matching and keep distinct feeds separate even
when their labels look identical. A quality label is provider text, not a
measurement of the stream.

Settings samples come from the authorized, loaded catalog. Exclude hidden
and renamed channels. Do not fetch a playlist for a formatting preview.

## IPTV catalogs and guides

A valid `#EXTM3U` event playlist can have no channels between events. Keep
it enrolled. An HLS manifest describes one stream, not a channel per segment.
A failed refresh is neither an empty playlist nor a reason to discard the
last committed catalog. Its age determines when to refresh, not when to stop
showing channels.

Xtream live channels use the provider's positive integer `num` for display
and channel-number sorting. Missing or invalid numbers fall back to lineup
position. Older saved lineups open immediately and refresh in the background.

Live-only M3U imports leave out on-demand titles. An explicit live or radio
type wins over file and duration hints. IPTV accounts still import movies
and episodes into their libraries. When channels share a name and filename,
keep saved channel IDs tied to the same stream across playlist reordering.

Channel import and guide preparation finish independently. Dismissing the
progress notification does not cancel the import. Scope the account’s XMLTV
index to the profile, its storage namespace, the account and the credential
revision. A successful login does not establish that any listings matched.

- A playlist can declare a guide on another origin. Send account headers only
  to configured account origins and extra guide headers only to the first
  explicitly configured guide’s origin.
- With multiple XMLTV feeds, later feeds supply channels still missing from
  earlier ones. Do not interleave competing schedules for one channel.
- Trust guide IDs alone only when the same account supplies both lineup and
  guide. With an independent guide, a reused ID can denote another station.
- Without an explicit guide, Xtream uses its own XMLTV feed and requests
  uncovered channels individually. `get_simple_data_table` takes the native
  stream ID, not the XMLTV channel ID. A failed batch request is not blanket
  permission to send a request for every channel.

Keep scan results separate from manual hides. Only repeated evidence of a
missing stream can hide it automatically. A timeout, a permission failure or
unsupported media is not that evidence. A changed stream invalidates the
old result even if the channel ID stays the same.

## IPTV programme archives

Replay requests a finite recording. For a programme still airing, stop at
tune time. The original start must fall within the advertised retention
window, measured in 24-hour days. Never substitute live playback when the
archive is unavailable.

- **Xtream:** Require `tv_archive=1`, a positive `tv_archive_duration` and the
  panel’s time zone. `/timeshift/` uses local `yyyy-MM-dd:HH-mm` and whole
  minutes of duration, rounded down. Reject a start between minutes or in a
  repeated local minute. The device’s time zone cannot resolve either case.
- **M3U:** Require `catchup-days` and a `catchup-source` specifying the start
  and either end or duration. Start and end are Unix timestamps in seconds;
  duration is elapsed seconds. `catchup="default"` accepts an
  absolute or root-relative URL. `catchup="append"` adds query parameters
  without replacing existing ones. Both must resolve to the live stream’s
  origin. Keep the private template out of guide rows.

## Automatic Plozz channels

Scan at most two independent servers at once. Accounts sharing an origin or
a known server identity take turns. Each server shares one page budget across
libraries and media types.

| Server | Items per page | Concurrent pages |
| --- | ---: | ---: |
| Emby | 400 | 6 |
| Jellyfin | 100 | 4 |
| Plex | 250 | 6 |
| Silo | 200 | 1 |

A short page need not be the last. Cancel speculative reads and continue
sequentially from the number of items actually received. A changing total
invalidates that server’s scan. Preserve saved groups for unavailable servers
while letting healthy servers finish.

Refresh must not move a published programme. Apply changed schedules at a
future slot boundary. If an evicted snapshot prevents reconstructing the
slots, start the replacement after the entire published interval.

Joining a channel seeks to its scheduled position, not a saved resume point.
Keep transport heartbeats and cleanup separate from library watch history.
Only actual watched coverage with current consent can mark an item watched.
Joining near the end does not count as watching the preceding content.

## Tuning and release

Reusing a live preview for full screen avoids a second provider connection.
When replacing an IPTV stream, accept the request, wait for prior IPTV leases
to close, then recheck the request before changing the presentation. Committing
the presentation early can cancel the pending tune. Multiview panes own
independent streams.

Stop accepting HTTP work before invalidating the session. A request still
starting can otherwise race teardown. Playback redirects can lead to a
different delivery origin. Do not forward account headers there.
For on-demand file seeks, reuse the redirected address within that playback
session. If it expires, request a fresh address from the provider. A second
refusal is a playback error, not another renewal.

- **Plex:** Multiple viewers can share a tuner UUID. Give each tune its own
  playback ID. Wait for outstanding timeline reports before sending `stopped`;
  a late heartbeat can renew the session. Stop only that playback ID’s
  transcode, never the shared live session.
- **Jellyfin and Emby:** Track the `LiveStreamId` values returned during
  setup, even if opening fails later. Close only those handles and stop
  encoding only for the owned play session. A stateless HTTP channel need
  not allocate a stream handle.

## Sync

Keep playlist and guide addresses and imported files in the encrypted source
channel. Server enrollment, suppression, channel preferences and schedule
inputs travel separately. An imported file is not an IPTV account’s downloaded
catalog. Install it only after all chunks match the manifest’s size and digest.

Incoming records must not undo a local removal or re-addition. Protect edits
until the sync ledger acknowledges the exact captured change. Preserve the
origin of suppression changes: a remotely applied disable is not a new local
decision when enrollment and source records arrive separately.

On rejoining schedule sync, stage all referenced snapshots before replacing
the local guide. A failed fetch is not proof of an empty shared guide. Keep
manual channels absent from the shared records unless explicitly deleted.
Their snapshots must survive cleanup too.

## Compatibility checks

To replay public playlist and XMLTV samples, capture them from the repository
root before running the provider suite. The downloads are optional and stay
under `.build/`. Import success does not establish that a stream plays.

```sh
python3 tools/iptv-playlist-corpus.py
python3 tools/iptv-guide-corpus.py
tools/run-tests.sh ProviderIPTVTests
```

Use the [native Live TV fixture](../Tests/FeatureLiveTVRemoteTests/README.md)
for remote input and full-screen presentation. The package test host lacks
the window scene these checks need.
