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

## IPTV lab (optional)

No account, package install or running daemon is needed. From the repository root:

```sh
python3 tools/iptv-lab.py
```

Add `http://127.0.0.1:8684/playlist.m3u` as IPTV in a disposable profile.
The XMLTV address is `/guide.xml`. For a physical device, bind to the Mac's
specific private address with `--bind "$lan"` and use the printed URL.
Use a trusted LAN: this is an unprotected fixture, not a production service.
Stop with Ctrl-C and remove the test source. Alternatively use the server root
in Xtream mode with both fixture fields set to `lab` (live categories, streams,
TS/HLS and XMLTV only), or use the M3U and XMLTV URLs on a disposable
[Jellyfin tuner](https://jellyfin.org/docs/general/server/live-tv/setup-guide/).

The default 500 channels alternate raw MPEG-TS and rolling HLS, sharing the
same media. `--channels 5000` or `--channels 20000` stress lineup import.
Each group has up to 100 channels. Every tenth channel has no listings; the
rest have two-hour programmes for `--days 1` through `7` (default seven).
`--logo local.png` exercises distinct artwork URLs with the same image.
The largest guide is about 197 MB; keep it out of routine runs.

| `--profile` | Delivery |
| --- | --- |
| `steady` | Raw packets paced by the transport clock (PCR); HLS playlist advances by actual segment durations. |
| `backlog` | Six seconds of raw media up front, or twelve HLS segments instead of six. |
| `bursty` | Raw batches every two seconds starting immediately; HLS segments released on two-second boundaries. |
| `delayed` | First raw batch after two seconds, then every two seconds; each HLS segment waits two seconds. |
| `latency` | 1.5 seconds before media response headers. |
| `jitter` | Seeded delays up to 400 ms; raw packets catch up to the media clock. |
| `outage` | Hold media from second 20 to 30 of each 30-second cycle, then catch up. Use `--seconds 60` or longer. |
| `slow` | 0.7x pacing per response, not a shared bandwidth cap. |
| `limited` | One raw connection or one HLS channel (parallel requests allowed, eight-second idle lease); overlaps return 429. |

Use `--media .build/iptv-lab/sample.m3u8` for a local recording you can use.
Keep it private. For a single programme with compatible codecs and regular keyframes:

```sh
mkdir -p .build/iptv-lab
ffmpeg -i "$RECORDING" -map 0:v:0 -map 0:a:0 -c copy -f hls -hls_time 2 \
  -hls_list_size 0 -hls_flags single_file .build/iptv-lab/sample.m3u8
```

Use the resulting single-file TS playlist with explicit byte ranges, not
equal-sized chunks. HLS marks loop discontinuities; raw TS rewrites timestamps
and continuity counters at wrap. Prefer recordings longer than the observation
when measuring steady playback. See [Apple HLS authoring](https://developer.apple.com/streaming/hls-authoring-specification-for-apple-devices.html)
and [FFmpeg HLS muxing](https://ffmpeg.org/ffmpeg-formats.html#hls-2).

`--public` instead serves **only** `/public.m3u`: ABC News Live, Arirang TV
Korea and France 24 English from the [public playlist corpus](../tools/iptv-playlist-corpus.py).
The player contacts broadcasters directly. Only use where available and
permitted. URLs, regional availability and content change; never pool these
results with controlled runs. Neither mode contacts a subscription service.

### Apple TV benchmark

Set `tv` to the approved hardware UDID and `lan` to the Mac's private IPv4
address. Run the first command on the baseline, then the second on the
candidate with `baseline` set to the printed evidence path. Use identical
probes, device, OS, network and options. Alternate order for repeat trials.

```sh
python3 tools/performance.py iptv --device "$tv" --bind "$lan"
python3 tools/performance.py iptv --device "$tv" --bind "$lan" --baseline "$baseline"
```

The runner builds the optimized test host, starts a temporary server, takes the
device lock, runs muted and saves a private log. `--xctestrun` reuses a built
device plan on unchanged code. Ordinary tests skip the device workload.
Each of five passes tunes raw TS then HLS for 12 seconds each. `--preview`
changes the tune mode. `--public` uses the three external feeds instead.
Use `--pairs 1` for a smoke check, at least three for comparisons. Prefer
bounded runs: a lost device connection invalidates the entire capture.

`IPTV_GUIDE` times the first guide query, not rendering. `LIVE_TUNE` includes
post-picture stall and rebuffer phase entries, frame changes, and the engine's
final distance from its live edge (not glass-to-glass latency). Static scenes
can look like frame gaps. Inspect both phase and frame evidence. A completed
run with stalls is not proof of smooth playback.

After tuning, the same host moves focus in a 240-row fixture while the
IPTV provider plays HLS (first broadcaster in public mode). All 24 moves in
each of six passes must land and the same player item must advance. This tests
browsing during playback, not remote channel switching or rendering the full
imported lineup. Discard the warmup pass for guide metrics.

Compare saved logs with `python3 tools/iptv-compare.py "$baseline" "$candidate"`.
Exit 0 means within budget, 1 a regression, 2 incomplete or inconclusive.
Guide p95 display-link gap and CPU use a 5% median budget; tune timings use
10%. Both use the performance runner's 1 ms floor and three median absolute
deviations (MAD); excessive scatter is inconclusive. Tune p95 also gates at
the larger of 100 ms or the median allowance. Below 20 passes p95 is the
maximum. Steady, backlog and limited streams must have no post-picture stalls,
rebuffers or gaps of a second or longer. Other profiles compare event totals.
Investigate flagged runs before attributing them to a code change.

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
