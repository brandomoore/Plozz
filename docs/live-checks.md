# Live provider checks

Use [dedicated accounts](features/README.md#live-test-setup) and mute playback.
Choose one section. These are opt-in setup contracts, not proof of a live run.
For decoded playback use [the provider runner](provider-playback-tests.md#run).
For tracker delivery use [tracker acceptance](testing-policy.md#opt-in-tracker-acceptance).

## Private broker

When a test requires a broker, bind it to `127.0.0.1` on an unguessable
run-specific path. Resolve credentials in memory for dedicated identities only.
Disable request logging and caching. Never put secrets in environment variables,
arguments, files or attachments. Pass only the broker address. Prefix test
environment keys with `TEST_RUNNER_` when forwarding through xcodebuild.
Close the broker and revoke temporary sessions on every exit. Before writes,
check authorization, record the original state and plan restoration.

## Live Emby transcoding

The Emby cases in `ServerLiveTranscodingTests` in the iOS presentation suite are
opt-in real-server checks, not hermetic CI fixtures. Supply `PLOZZ_LIVE_EMBY_CONFIGURATION` to the
test process as JSON containing `baseURL`, `username`, and one to three explicit
`itemIDs`. Use an authorized passwordless, non-administrator internal test user;
never supply a personal owner's identity or external review credentials.
Do not commit the configuration or put a token in it.

The mid-title quality-switch regression uses `PLOZZ_LIVE_EMBY_SWITCH_CONFIGURATION`
with the same JSON shape, but exactly one disposable 1080p title longer than
26:40. It starts at 25:09 and switches through the player's 720p and 480p
controls, checking resume position and decoded-frame continuity for 20 seconds
at each quality. It restores the test user's item data before logging out.
An explicit HEVC-capable profile checks the protocol, not hardware detection.
Record actual decoded range and sustained progress. A ready layer isn't proof of PiP.

## Plex and Jellyfin transcoding

Use `PLOZZ_LIVE_TRANSCODE_BROKER` with `ServerLiveTranscodingTests`.
Its `/plex` and `/jellyfin` responses contain `baseURL`, `username`, `userID`,
`serverID`, `deviceID`, `token`, and one to three explicit `itemIDs`. Choose
HDR input to check tone mapping. Simulator negotiation doesn't prove hardware output.

### Playback before and after signing in again

The iOS presentation tests `testJellyfinAutomatic720pAcrossSignIn` and
`testEmbyAutomatic720pAcrossSignIn` use `PLOZZ_PLAYBACK_SIGNIN_BROKER` with the
same loopback and credential protections. `GET /<provider>` supplies an existing
dedicated test login, exactly one `itemIDs` entry and its nonempty `mediaSourceID`.
Only after the first playback attempt and encoding cleanup, `POST /<provider>/reauth`
signs the same test user in again and returns the same server, device, item and
version. The broker owns both sessions; never log out a household or tester session.

### Plex Live TV

`ServerLiveTranscodingTests.testPlexLiveTVChannelSwitchAndReopenRealPlayback`
uses `PLOZZ_LIVE_TV_BROKER` with the same private `/plex` broker contract.
Supply exactly two authorized synthetic channel IDs in `itemIDs`, rather than
library item IDs. The test checks channel and guide discovery, tunes each channel,
then reopens the first. Each tune must produce a decoded video frame and more
than ten seconds of playback progress over a twelve-second measurement.
Supply H.264 first and MPEG-2 second to test direct playback and conversion.

The operator owns provisioning and removal of the temporary tuner/guide and must
stop its synthetic streams and broker after testing. Virtual tuners exercise
Plex's real DVR APIs but do not establish hardware-specific HDHomeRun behavior.

### Live channel tune timing (tvOS)

Select `-only-testing:PlozzFocusTests/LiveTuneTimingHostedTests` in the hosted
runner. Set `TEST_RUNNER_PLOZZ_TUNE_PAIRS` (1–30) to enable the probe and choose
the number of rewind-on/off pairs per format; `TEST_RUNNER_PLOZZ_TUNE_FIRST_PAIR` can split
a long run into blocks. Pair order alternates. Set
`TEST_RUNNER_PLOZZ_TUNE_PREVIEWS=1` to measure guide preview startup instead
of fullscreen when testing a preview change. Neither arm records local history
while previewing; the rewind-on arm prepares for an in-place expansion.

`InternalLiveTuneHostedTests` takes the same private `PLOZZ_LIVE_TV_BROKER`
contract as above, at `/jellyfin`, with one or two authorized video channel
IDs. It tunes each channel four times per rewind setting, with twelve seconds
of frame observation per tune, using the production provider and resolver.
The operator must close the temporary login and broker. Do not mix these
samples with the synthetic distribution; missing live sources are not passes.

## Live watch-state verification

`LiveHomeContentTests` in `AppRuntimeTests` uses the same private broker contract
with `TEST_RUNNER_PLOZZ_LIVE_HOME_BROKER`. It is read-only and does not enable the
watch-history tests. It checks production Plex/Jellyfin/Emby custom-row loading:
small successive pages for libraries, recommendations, populated collections and
playlists, then combined preview/browse pages with a real history snapshot.
It also combines all three providers' libraries and checks retained playback
references across merged titles. Page timings are recorded as live-server
observations, not repeatable benchmark thresholds or physical-device UI evidence.
Discovery samples one movie library and up to two recommendations, and requires
two discoverable populated collections and two video playlists per provider.
Missing required containers fail acceptance rather than silently dropping a
source type. Provision them separately; the tests never create server content.

Native Silo coverage uses the broker's `/silo` response with the common fields
plus ephemeral `siloTokens` and `siloProfile` objects. It validates library and
native server-row composition through the production provider, not the Jellyfin
compatibility port. It does not claim Silo collection, video-playlist, or
file-share coverage. Fresh Silo credentials must outlive the bounded run; an
unexpected rotation fails rather than changing the broker-owned login.
The broker owns temporary logins and must close and revoke them after the run.

For the ordinary Home **View All** route, set `TEST_RUNNER_PLOZZ_LIVE_VIEW_ALL_BROKER`
to the same kind of private broker for Jellyfin, Emby, Plex and native Silo.

The separate `PLOZZ_LIVE_DISCOVER_BROKER` opt-in exercises Search and Discover
on the four video servers, individually and combined. Use the same private
broker safeguards and per-provider routes; `/catalog` supplies a TMDb read
credential as a JSON string and `/seerr` a non-admin viewer's `baseURL`,
`userID`, `permissions` and in-memory session `cookie`. Never log these responses.

### Progress writes and removal

To inspect a real Plex menu **without writing**, use `PlozzHomeRemoteTests`
with `LiveJellyfinHomeRemoteTests/testContinueWatchingMenusWithRealPlexLibrary`.
Set `TEST_RUNNER_PLOZZ_JELLYFIN_HOME_BROKER` with a `/plex` route and a paused
first item. This checks opening and dismissing menus, not removing the item.

`LiveWatchProgressTests` in `AppRuntimeTests` exercises production Jellyfin,
Emby and Plex resume writers, metadata reads, Continue Watching feeds and the
shared Home admission policy. Set `TEST_RUNNER_PLOZZ_LIVE_WATCH_BROKER` to a
private, run-specific loopback broker when invoking Xcode. Its provider routes
return `baseURL`, `username`, `userID`, `serverID`, `deviceID`, `token` and
`allowWatchStateWrites`. Follow the credential-broker protections above and
require dedicated internal identities with explicitly authorized disposable
watch history. These tests are skipped without the broker.

Select the matching method in [LiveWatchProgressTests](../Tests/AppRuntimeTests/LiveWatchProgressTests.swift).
Multi-source, mixed-series and cross-server checks have separate opt-ins:
`PLOZZ_LIVE_MIXED_HISTORY_BROKER`, `PLOZZ_LIVE_SERIES_HISTORY_BROKER` and
`PLOZZ_LIVE_CROSS_SERVER_BROKER`. Check the selected method's fixture requirements
before enabling writes; don't run the whole suite to prove one operation.

The bounded movie sample covers 2/59/60/61/90-second writes and restores original
watched/resume values, not all historical timestamps. Provider trailers longer
than 20 seconds in at most five sampled titles additionally exercise trailer-only
writes and unchanged parent state; absent fixtures are reported as a coverage gap,
not a trailer pass. Plex tests compare the native offset with the extra-only local
fallback and recreate the provider and durable store to verify retained progress.
These are real-server protocol checks, not decoded playback or device-UI tests.
The Plex fixture explicitly covers its observed refusal to retain stopped resume
offsets at 60 seconds or less. That native policy is separate from Plozz's adaptive
row threshold; accepting the write is not evidence that the server saved it.

The unwatched-reset cases exercise movies and episodes through the shared action
coordinator, durable outbox and actual Home loads, including previously completed
items, queued resets, fresh provider/store/model instances and an untouched control
item. The broker may supply two explicit `resetEpisodeIDs` from a bounded approved
sample. These cases verify persisted zero progress and an unplayed flag, not just
successful HTTP writes. They restore the sampled item's watched/resume values.

`LiveWatchProgressTests/testRealHomeRowDismissals` uses a separate
`TEST_RUNNER_PLOZZ_LIVE_DISMISSAL_BROKER`. Its Plex, Emby, Jellyfin and Silo
routes also provide an explicit `dismissalIDs` allowlist for every distinct
playable title in that fixture's displayed history. Seed a real untouched
successor, include a resume card where possible, and use only disposable watch
state. The broker owns fixture restoration; some native exclusions have no undo.
The test checks menu eligibility on every returned card, dispatches only the
allowlisted removals through the outbox, then recreates the provider and refetches
the merged, separate, native and library Next Up rows. An empty or partial
allowlist fails before writing to that provider.

For file shares, `LiveShareDismissalTests` uses `PLOZZ_SHARE_DISMISSAL_BROKER`
with the same private loopback protections. Each `/smb`, `/webdav`, `/nfs`,
`/sftp` or `/ftp` route supplies a scoped `baseURL` and three relative paths:
`movie`, `previousEpisode` and `nextEpisode` (consecutive in one season).
Use dedicated internal credentials (`username` and `password` where required),
the advertised `exportPath` for NFS, and the base64 `hostKeySHA256` pin for
SFTP. The test only reads remote file metadata. It builds a temporary catalog
from those entries, seeds a movie resume and a completed episode in an isolated
profile, and dismisses both displayed cards through the action menu and outbox.
It reopens the provider and checks both row layouts, watched flags, the movie's
saved position, and the remote files' sizes and modification times.

## Live share and music smoke tests

`LiveProviderSmokeTests` in `PlozziOSPresentationTests` uses
`PLOZZ_PROVIDER_SMOKE_BROKER` in the test process. Follow the private loopback
broker protections above; its `/smb`, `/sftp`, `/ftp`, `/nfs`, `/webdav`, and
`/subsonic` routes resolve only authorized internal configurations in memory.
Share routes supply the fields required by their production account setup:
`host`, optional `port`, `share` or `exportPath`, scoped `path`, or `baseURL`,
plus `username` and `password` when required. SFTP also requires
`hostKeySHA256` as a base64-encoded 32-byte fingerprint; never bypass host-key
verification. Subsonic supplies `baseURL`, `username`, and `password`.
Use a fresh iOS simulator and a read-only test directory containing an MP4
within eight folders and thirty entries per folder.

## Live WebDAV Watchlist journeys

`LiveWebDAVWatchlistInteractionTests` in `PlozzHomeRemoteTests` is an opt-in
tvOS simulator journey through the production shell, account configuration,
profile stores, WebDAV provider, and file-backed Watchlist. Ordinary runs skip
it. Use a fresh, caller-owned simulator and the `PlozzHomeFixtureTests` scheme
with normal ad-hoc simulator signing: an unsigned host cannot exercise Keychain
persistence. This fixture disables CloudKit, so it measures local persistence,
not cloud delivery or recovery.

Set `TEST_RUNNER_PLOZZ_WEBDAV_JOURNEY_BROKER` to a private loopback endpoint
following the credential-broker protections above. Its JSON response contains
`baseURL`, `username`, and `password`, resolved in memory. The authorized root
must contain `Movies/` with a playable movie and `TV/` with the demo series
`Caminandes`. Use licensed, disposable test media and dedicated internal
credentials; the test does not write to the WebDAV server.

Select `testLiveWebDAVWatchlistUserJourneys` first. It saves the series,
backgrounds and cold-launches the app three times, adds/removes/re-adds a movie,
observes playback progress, verifies separate profile Watchlists, and exits
immediately after saving. It checks restored cards as well as model counts.
The full journey requires fresh state rather than silently deleting or repairing
an earlier run's data.

For the separate reboot check, shut down and boot **that same owned simulator**
without erasing it, set `TEST_RUNNER_PLOZZ_WEBDAV_JOURNEY_RESTORE_ONLY=1`, and select
`testPreviouslySavedItemsRestoreAfterDeviceRestart`. This phase only inspects the
existing saved items; it never re-adds them. The diagnostic receipt and local
`com.plozz.app` logs identify saved counts and storage location; include info
messages and bound log capture to the run. Retain XCTest screenshots, hierarchy
attachments, and the authoritative result summary, including on failure.

Close the private broker and owned simulator after collecting evidence.
A passing LAN WebDAV journey does not prove AllDebrid behavior, physical Apple TV
power-cycle behavior, or recovery after tvOS storage eviction.
