# Live provider checks

Use [dedicated accounts](features/README.md#live-test-setup). Select only the
method you need and mute playback. For decoded movie playback, use the
[provider runner](provider-playback-tests.md#run).

## Private broker

Pass only `http://127.0.0.1:PORT/RANDOM_PATH` to the test. Use a fresh,
unguessable path, without user info, query or fragment. Resolve credentials
in memory. Disable logging and caching. Keep secrets out of arguments,
environment variables and attachments. Revoke temporary sessions and close
the broker on every exit. Prefix test keys below with `TEST_RUNNER_` when
forwarding through xcodebuild.

For video servers, serve JSON at `/<provider>` (lowercase): `baseURL`,
`username`, `userID`, `serverID`, `deviceID` and `token`. Use a credential-free
server URL. Additional fields depend on the check.

## Live Emby transcoding

In `PlozziOSPresentationTests/ServerLiveTranscodingTests`, Emby transcoding
uses JSON directly, not a broker. Set `PLOZZ_LIVE_EMBY_CONFIGURATION` to
`baseURL`, `username` and one to three `itemIDs`. Use a passwordless non-admin
test user. For `testEmbyMidTitleQualitySwitch`, set
`PLOZZ_LIVE_EMBY_SWITCH_CONFIGURATION` instead. Supply one disposable 1080p
title longer than 26:40. Check restoration of the original item data.

## Other server playback

- `PLOZZ_LIVE_TRANSCODE_BROKER`: `/plex` or `/jellyfin` with one to three
  `itemIDs`. A simulated codec profile doesn't prove hardware output.
- `PLOZZ_PLAYBACK_SIGNIN_BROKER`: `GET /jellyfin` or `GET /emby` with one
  `itemIDs` entry and `mediaSourceID`. Only sign in again on `POST` to that
  route's `/reauth`. Keep server, user, device, item and version identical.
- `PLOZZ_LIVE_TV_BROKER`: put channel IDs in `itemIDs`. For iOS `/plex`, use
  two distinct synthetic channels, H.264 then MPEG-2. Remove the temporary
  tuner, guide and streams afterward. For tvOS `InternalLiveTuneHostedTests`,
  give `/jellyfin` one or two distinct authorized video channels.

For synthetic tvOS timing, select `PlozzFocusTests/LiveTuneTimingHostedTests`.
Set `PLOZZ_TUNE_PAIRS` (1–30) and optionally `PLOZZ_TUNE_FIRST_PAIR` (0–100)
or `PLOZZ_TUNE_PREVIEWS=1`. Keep these samples separate from live tunes.
Compare `select_ms` (first picture) with `motion_ms` (first changed picture)
and `gap_ms` (longest gap). A quick first picture can stay frozen until a playlist reload.

## Home and history

Use `PLOZZ_LIVE_HOME_BROKER` for read-only Home checks. Give Plex, Jellyfin
and Emby a movie library with two populated collections and two populated
video playlists. For native Silo, add `siloTokens` and a PIN-free `siloProfile`
valid for the run. Use `PLOZZ_LIVE_VIEW_ALL_BROKER` for View All.

`PLOZZ_LIVE_DISCOVER_BROKER` uses the same server routes. `/catalog` returns
a TMDb read token as a JSON string. `/seerr` returns a non-admin viewer's
`baseURL`, `userID`, `permissions` and `cookie`.

To inspect a Plex menu without removing anything, give
`PLOZZ_JELLYFIN_HOME_BROKER` a `/plex` route with a paused first item. Select
`LiveJellyfinHomeRemoteTests/testContinueWatchingMenusWithRealPlexLibrary`.

### Progress writes and removal

For [LiveWatchProgressTests](../Tests/AppRuntimeTests/LiveWatchProgressTests.swift),
authorize disposable history first. Record the baseline, arrange restoration
and return `allowWatchStateWrites: true`. Restoring watched status and position
doesn't restore all timestamps. Some exclusions have no undo.

- `PLOZZ_LIVE_WATCH_BROKER`: Plex, Jellyfin or Emby. Supply `resetEpisodeIDs`
  to select two reset episodes. Read back progress: the Plex fixture expects
  stopped offsets up to 60 seconds to disappear despite successful writes.
- `PLOZZ_LIVE_MIXED_HISTORY_BROKER`, `PLOZZ_LIVE_SERIES_HISTORY_BROKER` and
  `PLOZZ_LIVE_CROSS_SERVER_BROKER` require matched titles. Check the method's
  IDs and restoration requirements before enabling it. Only promise
  `brokerRestoresHistory` if the broker can do so.
- `PLOZZ_LIVE_DISMISSAL_BROKER`: give each provider, including Silo, a
  `dismissalIDs` allowlist covering every distinct playable item displayed.
  Seed an untouched successor. The broker must restore the fixture.

## Shares and music

`PLOZZ_PROVIDER_SMOKE_BROKER` serves `/smb`, `/sftp`, `/ftp`, `/nfs` or
`/webdav` using the [share connection fields](provider-playback-tests.md#private-broker-contract),
without media IDs. Use a fresh iOS simulator and a read-only root with an MP4
within the first eight folders and 30 entries per folder. For `/subsonic`
supply `baseURL`, `username` and `password`.

`PLOZZ_SHARE_DISMISSAL_BROKER` uses the same share routes but requires a
scoped `baseURL` and relative paths `movie`, `previousEpisode` and `nextEpisode`
(consecutive in one season). Include credentials where required, `exportPath`
for NFS and the Base64 `hostKeySHA256` pin for SFTP.

### Share watch-state readback

Shares have no server history endpoint. Use `PlozziOSTrackerStateTests` with
the regular app on an owned simulator. Select
`LiveShareWatchStateReadbackTests/testReadExactAuthorizedShareWatchEnvelope`.
Set `PLOZZ_LIVE_WATCH_STATE_READ=1`, `PLOZZ_LIVE_WATCH_STATE_SIMULATOR` to
the UDID, `PLOZZ_LIVE_WATCH_STATE_PROFILE` to the authorized profile and
`PLOZZ_LIVE_WATCH_STATE_SOURCE` to its `share:` account ID. Keep the Keychain
readback private. Confirm the scope with a known UI write before treating
a missing record as evidence of empty history.

## Live WebDAV Watchlist journeys

Use a fresh, owned tvOS simulator with ad-hoc signing for Keychain access.
Select `LiveWebDAVWatchlistInteractionTests` in `PlozzHomeFixtureTests`.
`PLOZZ_WEBDAV_JOURNEY_BROKER` returns `baseURL`, `username` and `password`
at the broker URL itself. The read-only root needs a playable movie under
`Movies/` and the series `Caminandes` under `TV/`.

1. Run `testLiveWebDAVWatchlistUserJourneys` with restore-only mode unset.
2. Shut down and boot the same simulator without erasing it. Set
   `PLOZZ_WEBDAV_JOURNEY_RESTORE_ONLY=1` and run
   `testPreviouslySavedItemsRestoreAfterDeviceRestart`.

Keep the results and shut down the simulator. This checks local persistence,
not CloudKit restoration or recovery from storage eviction.
