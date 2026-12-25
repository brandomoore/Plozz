# Plozz testing: data-driven selection & build-once policy

Purpose: run the *right* tests fast during the agentic inner loop, and the full
sweep only when it matters — speed without sacrificing quality. All target/suite
knowledge is **derived at runtime** from `swift package dump-package`; nothing in
the test tooling hardcodes the target list, so new targets (e.g. the WebDAV work's
`MediaTransportWebDAVTests`) are picked up automatically.

Performance investigations use the opt-in [simulator performance lab](performance-lab.md),
not ordinary correctness-test durations. Its runner builds optimized selected
workloads once, keeps five measured repetitions, checks work-count invariants,
and compares source-identified baseline/candidate evidence without hardware
deployment or automatic retries. Normal suites skip those opt-in probes.

When available, supplement fixtures with an automated run on physical hardware
using representative media or an authorized real provider. This is optional,
not a merge gate. Record the device model, data source, and what was observable;
keep device identifiers, credentials, and private media URLs out of shared results.

State/lifecycle coordination follows [state management](state-management.md).
Drive it with a deterministic harness (fake clock and synthetic foreground/
surface transitions), not UI timing. Run the same scenario matrix for each
platform profile. Shared fixtures and constants live in `Tests/TestSupport*`.

Tests use named constants or shared fixtures for repeated values, thresholds,
surface identities, item IDs, and expected actions where sharing improves the
test. Keep expected values independent of production code when that behavior
is what the test verifies. Hosted adapter tests complement the pure lifecycle
harness; the latter cannot prove real notification delivery or task cancellation.

Render-dependent playback transitions belong in the app-hosted suite. Use a
mounted video surface and a real HLS fixture for native-player continuity; a
local MP4 may select the software decoder and cannot prove AVPlayer item reuse.
Capture a native pause baseline from `AVPlayer.currentTime()`, not the engine's
last periodic progress notification.
Keep decoded-frame sampling independent of concurrent guide/network requests so
their retry waits are not counted as video stalls. Hosted focus comparisons must
establish the starting focus and observe presented geometry, not just a layout
target published before an animation finishes. Top-bar chrome fixtures open
Settings through the mounted destination handoff and request focus through the
containing native owner, not directly from an unfocused leaf. Fade captures must
prove an intermediate rendered state; screenshot capture time can allow a later
sample to reach the final state sooner than its nominal sleep interval suggests.

Asynchronous transport fixture waits use bounded elapsed deadlines, not a count
of `Task.yield()` calls. Yield counts do not guarantee that cancellation,
shutdown, or lease-release workers have received time to finish.

Plex authentication tests await `waitForPlexPINRequirementCheck()` before
asserting switch completion. The switch includes off-main offline PIN-verifier
generation; yielding the test actor does not wait for that work to finish.

Native subtitle coverage adopts externally selected HLS renditions both
immediately and after fixed callback-scheduling delays. Every case must retain
the paused position and fence the previous extraction output; the delays are
separate required cases, not retries. Failure diagnostics retain decoded cue
timing, visible text, and the actual native selection, plus the last 32 cue
updates with their selection phase, extraction-output identity, and native
rendering suppression. This distinguishes missing delivery from cues that
arrived and were subsequently cleared without logging production captions.

## Muted tvOS stream timing probe

On an authorized TV, install the Debug `PlozzFocusHost` from `PlozzTVProbeTests`,
not the shipping app. Supply a credential-free HTTP range URL for a movie
longer than 21 minutes with an embedded, non-forced subtitle track and dialogue
around 10:00 and 20:00. Keep authentication on a temporary, TV-restricted
relay and close it after the run. Never put server credentials in launch arguments.

```sh
DEVICECTL_CHILD_PLOZZ_SYNC_STREAM="$RELAY_URL" xcrun devicectl device process launch \
  --device "$TV_ID" --console --terminate-existing --timeout 145 \
  com.thatcube.Plozz.FocusHost --stream-sync-probe
```

Capture `SYNC` lines only. Stop the console after `SYNC finished` or `SYNC failed`.
The probe plays muted from 10:00, seeks to 20:00 after 35 seconds and stops at
65 seconds including seek time. Compare the same source unshaped and with
120 ms per request, a shared 34 Mbps cap and delivery suspended from seconds
5–24 after `SYNC selected`. Check for a stationary playhead and subsequent
progress rather than assuming a network pause exhausted the buffer.

Compare cue starts and ends with the subtitle layer's downsampled alpha pixel
count. A change at a fixed playhead can reveal an old bitmap replaced after a
seek. Sampling roughly every 40 ms can miss short flashes; it does not capture
the final HDMI image. `frameMS` measures decoded video relative to the native
item clock when available, and `muxMS` is the producer's audio restart gap.
Neither measures audible lip sync. This direct-stream test bypasses provider
negotiation, watch reporting and server transcoding.

## Live Emby transcoding

The Emby cases in `ServerLiveTranscodingTests` in the iOS presentation suite are
opt-in real-server checks, not hermetic CI fixtures. Supply `PLOZZ_LIVE_EMBY_CONFIGURATION` to the
test process as JSON containing `baseURL`, `username`, and one to three explicit
`itemIDs`. Use an authorized passwordless, non-administrator internal test user;
never supply a personal owner's identity or external review credentials.
Do not commit the configuration or put a token in it.

Choose representative SDR, HDR10, and Dolby Vision sources. The H.264 case uses
`JellyfinProvider`; the HEVC case uses the production `JellyfinClient`, rendition
bounds, and authenticated locator with an explicit HEVC-capable device profile.
Simulators can report no hardware HEVC support, so that second case verifies
the capable-device protocol and native decoder, not hardware detection.
Both use the app's authenticated resolver and `NativeVideoEngine`.

The checks inspect the actual decoded codec, retain secret-free range/dimension
and startup measurements, and require more than ten seconds of progress in a
twelve-second interval after AVPlayer enters playing. A displayed first frame
is not proof that cold-encoder buffering has finished. The server's returned
range is recorded rather than assumed to be SDR from a request parameter.
Each owned encoding session and test login is released, including on failure.

The mid-title quality-switch regression uses `PLOZZ_LIVE_EMBY_SWITCH_CONFIGURATION`
with the same JSON shape, but exactly one disposable 1080p title longer than
26:40. It starts at 25:09 and switches through the player's 720p and 480p
controls, checking resume position and decoded-frame continuity for 20 seconds
at each quality. It restores the test user's item data before logging out.

The native presenting layer must be ready and attached to the active player.
Where the OS supports PiP, the test also starts and stops the real controller.
Where it does not, the evidence explicitly records that limitation; layer
readiness is not a successful PiP activation. These bounded smoke checks do not
establish physical-device HDR output, long-duration performance, or correctness
for every item on the server.

### Live Plex and Jellyfin transcoding

The same suite has forced H.264 and HEVC playback cases for Plex and Jellyfin,
using the authenticated resolver and native player. H.264 uses the production
providers; HEVC exercises the production clients and rendition locators with an
explicit HEVC-capable profile because simulator hardware detection reports no
HEVC support. This does not verify physical-device capability detection.
The cases require
more than 28 seconds of playback progress over a 30-second measurement after
playback starts, verify the decoded codec and H.264 SDR output, and record the
actual dynamic range, AVPlayer stall/dropped-frame counts and transfer bitrate. Select explicit
SDR, HDR and Dolby Vision sources; an SDR original does not prove tone mapping.
PiP uses the same conditional activation checks and simulator limitations as
the Emby cases above.

Set `PLOZZ_LIVE_TRANSCODE_BROKER` to a bounded, private loopback HTTP endpoint.
Its `/plex` and `/jellyfin` responses contain `baseURL`, `username`, `userID`,
`serverID`, `deviceID`, `token`, and one to three explicit `itemIDs`. The broker
must validate dedicated internal test identities, resolve credentials into
memory, disable request logging and response caching, and close when the run
ends. It owns any temporary login and releases it after the test process exits;
the tests maintain and release each encoding session. Never put passwords or tokens in
environment variables, command arguments, configuration files or attachments.
The broker endpoint must use an unguessable run-specific path and bind only to
`127.0.0.1`; never publish it as a preview or expose it to the LAN.

### Playback before and after signing in again

The iOS presentation tests `testJellyfinAutomatic720pAcrossSignIn` and
`testEmbyAutomatic720pAcrossSignIn` use `PLOZZ_PLAYBACK_SIGNIN_BROKER` with the
same loopback and credential protections. `GET /<provider>` supplies an existing
dedicated test login, exactly one `itemIDs` entry and its nonempty `mediaSourceID`.
Only after the first playback attempt and encoding cleanup, `POST /<provider>/reauth`
signs the same test user in again and returns the same server, device, item and
version. The broker owns both sessions; never log out a household or tester session.

Both attempts request Automatic codec at 720p / 2 Mbps without forcing a codec
or changing the saved quality. Each records negotiation time, delivery mode and
time from request to the first video frame on a muted native surface. Choose
an above-limit source to exercise conversion. Record whether the first token
was long-lived or created for the experiment: a successful fresh-login pair
cannot establish why signing in again helped a particular tester.

### Plex Live TV

`ServerLiveTranscodingTests.testPlexLiveTVChannelSwitchAndReopenRealPlayback`
uses `PLOZZ_LIVE_TV_BROKER` with the same private `/plex` broker contract.
Supply exactly two authorized synthetic channel IDs in `itemIDs`, rather than
library item IDs. The test checks channel and guide discovery, tunes each channel,
then reopens the first. Each tune must produce a decoded video frame and more
than ten seconds of playback progress over a twelve-second measurement.
Supply H.264 first and MPEG-2 second to assert direct playback and compatibility
conversion respectively. Live TS playlists do not always expose the native
engine's output-codec diagnostic; this check requires rendered frames and sustained
progress rather than interpreting missing diagnostics as a playback failure.
The test closes each lease on success or failure.

The operator owns provisioning and removal of the temporary tuner/guide and must
stop its synthetic streams and broker after testing. Virtual tuners exercise
Plex's real DVR APIs but do not establish hardware-specific HDHomeRun behavior.

### Live channel tune timing (tvOS)

`LiveTuneTimingHostedTests` runs cold, muted player sessions against a fresh
authenticated IPTV lease for raw TS, rolling TS HLS and fragmented-MP4 HLS.
The TS HLS master-playlist case adds 80 ms to each rendition response; compare
it separately from the direct media-playlist case. The corresponding continuity
test counts upstream rendition reads before the first media request.
The timer starts just before `openLiveTVChannel` on an already discovered
channel, not at sign-in or on a simulated remote press. It includes the
committed lease's preconnect, which overlaps player startup. The first picture is
sampled from the render surface. The next four seconds measure changing images
and the longest gap, including the tail. The raw fixture delivers media in
two-second bursts: its absolute times are not predictions for real providers.

Select `-only-testing:PlozzFocusTests/LiveTuneTimingHostedTests` in the hosted
runner. Set `TEST_RUNNER_PLOZZ_TUNE_PAIRS` (1–30) to enable the probe and choose
the number of rewind-on/off pairs per format; `TEST_RUNNER_PLOZZ_TUNE_FIRST_PAIR` can split
a long run into blocks. Pair order alternates. Set
`TEST_RUNNER_PLOZZ_TUNE_PREVIEWS=1` to measure guide preview startup instead
of fullscreen when testing a preview change. Neither arm records local history
while previewing; the rewind-on arm prepares for an in-place expansion.
For cross-version comparisons, use the same optimized probe, fixture bytes and
destination; keep simulator and physical Apple TV results separate. Rotate revision order across blocks and
exclude pilots. Compare median and p95 startup,
paired differences, failures, and gaps per format. A fast first still image
doesn't establish smooth playback or working rewind. `IPTVContinuityHostedTests`
separately verifies replay of previously seen frames, Go Live, provider
eviction, and reconnects.

For an already playing behind-guide channel, run the
`LiveTVPlaybackEntryHostedTests/testPlayingBehindGuideChannelKeepsItsItemAndMotion`
cases (default rewind and rewind off) and the corresponding master-playlist
case with default rewind. They measure frame gaps across Select on
the original player item and check for loading and a visible fullscreen spinner.
A faster warm Select is not evidence that a cold tune got faster.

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
source type. Collection-only, playlist-only, and mixed-container rows check
deduplication and retained native member identities without a library feed
masking missing content. Fixtures must be provisioned separately with permission;
the tests never create or modify server content.

Native Silo coverage uses the broker's `/silo` response with the common fields
plus ephemeral `siloTokens` and `siloProfile` objects. It validates library and
native server-row composition through the production provider, not the Jellyfin
compatibility port. It does not claim Silo collection, video-playlist, or
file-share coverage. Fresh Silo credentials must outlive the bounded run; an
unexpected rotation fails rather than changing the broker-owned login.
The broker owns temporary logins and must close and revoke them after the run.

For the ordinary Home **View All** route, set `TEST_RUNNER_PLOZZ_LIVE_VIEW_ALL_BROKER`
to the same kind of private broker. The four `LiveHomeContentTests/testLive*ViewAll`
cases exercise a TV library's Recently Added row and a server Home row on Jellyfin,
Emby, Plex and native Silo. They check opening order, complete shelf membership,
both Name directions, restored source order and zero requests for warm sort changes.
`testLiveMixedViewAllKeepsBothProviderInventories` checks a combined Jellyfin/Plex
row against both accounts' native TV inventories with other libraries hidden.
Read counts are per browser operation; discovery and reference reads are separate.

The separate `PLOZZ_LIVE_DISCOVER_BROKER` opt-in exercises Search and Discover
on the four video servers, individually and combined. Use the same private
broker safeguards and per-provider routes; `/catalog` supplies a TMDb read
credential as a JSON string and `/seerr` a non-admin viewer's `baseURL`,
`userID`, `permissions` and in-memory session `cookie`. Never log these
responses. Discover compares ordered titles and scoped playback targets for
split and unsplit pages, including known-positive and hidden-library controls.
Search checks an actor surname against real title mentions, the native credits,
and Seerr's known-for results; it also checks the explicit documentary title.
Missing required data is not a pass.

The opt-in performance scenarios `home-live-{jellyfin,emby,plex,silo,combined}-queries`
use that same broker via `PLOZZ_LIVE_HOME_BROKER`. Each sample starts a fresh
production provider/pager, completes one movie and one TV library per account,
and includes two populated collections and playlists for Plex/Jellyfin/Emby.
Traversal is capped at 600 source-page calls per sample. They verify all four
saved sort fields in both directions, media/watch filters, preview/grid agreement,
cancelled query replacement and zero warm page refetches. Timings distinguish
fresh client inventory loading from eight warm query projections; the server's
own caches are not cleared. Main-actor wake-up gaps are simulator scheduling
observations, not rendered-frame or physical-iPhone evidence.

`home-live-{jellyfin,emby,plex}-row-filters` checks each source separately,
including library Recently Added, expanded global Recently Added and, on
Jellyfin/Emby, TV Next Up. Every row is loaded with Date Added descending, then
checked in source order and both directions of all four sorts for each of the
nine media/watch filter pairs. Scoped rows also get a separate default preview
with a fresh pager. The workload compares paged Jellyfin/Emby library Recently
Added membership and order with a single native shelf response (up to 6,000
items). Each sample allows at most 600 client GETs, including discovery and
reference reads; warm projections must use none. An empty Next Up is valid,
but is not evidence for populated Next Up. See the [performance lab](performance-lab.md#live-server-row-filters)
for timings and coverage limits.

`LiveWatchProgressTests` in `AppRuntimeTests` exercises production Jellyfin,
Emby and Plex resume writers, metadata reads, Continue Watching feeds and the
shared Home admission policy. Set `TEST_RUNNER_PLOZZ_LIVE_WATCH_BROKER` to a
private, run-specific loopback broker when invoking Xcode. Its provider routes
return `baseURL`, `username`, `userID`, `serverID`, `deviceID`, `token` and
`allowWatchStateWrites`. Follow the credential-broker protections above and
require dedicated internal identities with explicitly authorized disposable
watch history. These tests are skipped without the broker.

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

Use a fresh owned iOS simulator and a read-only demo directory containing an
MP4. Each share check uses production account persistence, provider browsing,
detail resolution, and network-file playback. Browsing is bounded to eight
folders and thirty entries per folder. Playback must render a frame within
forty seconds, advance more than three seconds in five seconds, and remain
stable while paused. The Subsonic check signs in, browses albums and tracks,
and verifies audio playback progress and pause. Tests retire their share
runtime and stop their players; the operator owns broker and simulator cleanup.
These checks do not establish physical-device audio/video fidelity, cloud
credential delivery, exhaustive format support, or offline download behavior.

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

`WatchlistCloudReplayTests` separately exercises the production `SyncLedger`
and file-backed `WatchlistModel` with controlled incoming cloud records. It
does not contact CloudKit. Its restart-before-publish and missing-sync-ledger
cases ensure older cloud removals cannot overwrite newer uncaptured local
actions. The media sync channel supplies persisted local-capture digests, so
already-captured actions continue to use the sync ledger's logical-clock result.
Device-local authorship is saved atomically with the intent and cleared by a
remote apply; a peer's `.local` origin is not evidence that this device edited
the item. Legacy files without authorship data remain readable but do not
invent that evidence.
Preserved actions are captured for upload again, rather than silently diverging
from the cloud. The controls cover newer remote removals, clock disagreement,
uncaptured local removals, native re-add supersession, native imports, empty
fetches, profile isolation, alias redirects, consecutive remote deliveries, and
two-peer convergence. This verifies the reproduced failure mechanism, not
attribution of an individual user's report or actual CloudKit delivery.

## The two speed wins

### 1. Build once, run many (`tools/run-tests.sh`)
The old runner looped `xcodebuild test` **once per test target** — 23 separate
build + simulator-install + launch cycles. Since the tests themselves execute in
well under a minute of CPU, ~all the wall-clock was 23× compile + simulator
orchestration. The runner now builds once with `xcodebuild build-for-testing`,
then runs `test-without-building -xctestrun` against the generated manifest:
- **Full sweep:** build `Plozz-Package`, then run every test bundle.
- **Known subset:** generate a scoped scheme containing just the requested test
  targets, so only their dependency subtrees build.
- **Other selectors:** build `Plozz-Package` and preserve each `-only-testing`
  selector in the manifest-driven test invocation.

The test invocation does not reopen a scheme or SwiftPM workspace. This avoids
Xcode 27 invalidating package test-bundle blueprints during a mid-run package
graph refresh. Build failure, a missing manifest, or multiple matching manifests
fail closed rather than selecting potentially stale test products.

Build-once relies on the existing self-heal: a stray generated `Plozz.xcodeproj` shadows the Swift package
and blocks `Plozz-Package`; the runner moves it aside when needed and restores it
on exit.

`-only-testing` alone filters which suites **run**, not what is **built**; scoped
schemes additionally reduce compilation for known subsets.

**Flake guard:** if the single run reports specific failed suite bundles, each is
retried **once** in isolation; a suite only fails if it fails twice. A build/compile
failure or an incomplete matrix is not retried. Failed targets are read from
`xcresult`, including tests that crashed before XCTest restarted their bundle.
This covers the occasional
`ProviderPlexTests` StubHTTPClient timing race.

`PLOZZ_PARALLEL=YES` opts into `-parallel-testing-enabled YES`. It is **off by
default, and measurement says keep it that way**: a full parallel sweep on this
Mac had not reported a single bundle result after *8 minutes* (versus ~1m45 total
serially), because xcodebuild clones the tvOS simulator per worker and the boot
cost dwarfs anything it could overlap.

`PLOZZ_LOG_DIR=<dir>` keeps xcodebuild's raw log instead of discarding it. The
per-test `Test Case '-[Suite testX]' passed (N seconds)` lines only exist there,
so this is how you find out which individual tests are slow:

```
PLOZZ_LOG_DIR=/tmp/prof tools/run-tests.sh
grep -Eo "Test Case .*passed \([0-9.]+ seconds\)" /tmp/prof/main.log | sort -t'(' -k2 -rn | head -20
```

### Where a full sweep's time actually goes (measured, warm DerivedData)

| Phase | Cost |
| --- | --- |
| arch-guard + test-hygiene + `dump-package` | ~6s |
| incremental build check + first bundle install | ~15s |
| **per-bundle simulator install/launch, 38 bundles × ~1.0s** | **~38s** |
| test bodies actually executing (4663 tests) | ~27s |
| verdict grace before reaping xcodebuild | ~6s |

The single largest line is **not** the tests — it is the fixed ~1s the simulator
charges to install and launch each of the 38 `.xctest` bundles. That is the price
of the module granularity that makes *scoped* builds cheap, and it is charged per
selected suite, so the inner loop (`test-fast.sh`, 1–3 suites) pays ~1–3s of it
rather than 38s. Consolidating test targets to dodge it would make every scoped
run compile far more than it needs to — a bad trade for the loop that runs
hundreds of times a day. Don't chase it; use `test-fast.sh`.

### 2. Change-scoped selection (`tools/test-fast.sh` + `tools/test-impact.py`)
`tools/test-impact.py` builds the package's internal target dependency graph from
`swift package dump-package`, computes for each **test** target the transitive set
of source targets it reaches, and inverts that into `sourceModule → covering test
targets`. `tools/test-fast.sh` maps your `git diff` to a selection and runs only
those suites via `run-tests.sh` (build-once).

Because `CoreModels`, `CoreNetworking`, `MediaTransportCore` etc. are depended on
by many targets, a change to one of them naturally selects everything that depends
on it — **"foundational escalation" falls out of the data with no hardcoded list**.

**Guardrails (never silently skip):** `test-impact.py` forces the **full matrix**
whenever a change could invalidate the map itself or is otherwise unmappable —
`Package.swift`/`Package.resolved`, anything under `tools/` or `.github/`,
`project.yml`/`Config/**`, `*.xctestplan`, or any changed code path it can't map to
a test target. Pure docs/asset changes select nothing. Every run prints the chosen
suites and the reason each was selected.
This automatic fallback is conservative input to the agent's assessment, not a
requirement to run the full app matrix for a Python-tooling or documentation edit.
Use explicit relevant suites/checks when the actual impact is narrower.

### Main-gate execution and reuse

Ordinary main landings use **risk-based agent judgment**, favoring the smallest
justified validation rather than a blanket full matrix. Inspect the actual diff,
affected behavior, and existing source-matched evidence. Already validated
tooling/test-only changes usually need no new app tests or builds; a narrow UI
change may need its hosted regression; shared behavioral or build-graph changes
may justify wider coverage. Explain the choice briefly. Do not use a filename
category alone to force a full run, and do not skip a known relevant failure.

Use one runner, recording the assessment, selected checks, prior evidence
references, timings, and omitted suites. Cheap architecture, test-hygiene,
localization-source guard, catalog validation, snapshot consistency, clean-tree,
and fresh-main checks remain. Choose full suites or signed builds only for a
concrete coverage gap/risk or an explicit request. Focused passing results are
reported as focused results, never as a full-suite pass.

When translatable source/copy, comments, plurals, or permission text changed,
complete extraction and the reviewed delta pipeline in `translations.md` before
publication. An empty delta needs no artifact assembly/import. Distribution
uses the risk-based release selection below; signing, archive verification,
localization, and release-note approval remain required.

An interrupted landing may reuse a completed phase only when its consumed
source/configuration, toolchain/SDK, package workspace, simulator runtime, and
command recipe match. `tools/lib/l10n_freshness.py` derives consumers from the
current Swift package and XcodeGen dependency graphs. A TV-only hosted fixture
edit reruns TV hosted tests, not package tests, iOS hosted tests, or app builds.
Shared production changes invalidate every consumer. Unknown paths, configuration,
and tooling are conservatively shared inputs; ordinary documentation and the
completed localization snapshot do not invalidate compilation. Documentation
explicitly consumed as a target resource still does.
An unrelated XcodeGen template (for example, a UI probe) does not block
validation. If a selected scheme reaches an unexpanded target, scoping fails
rather than reusing evidence with unknown dependencies.
Run whole-tree architecture and test-hygiene guards on every invocation,
including when package-test evidence is reused.

Keep the authoritative passing summary and expected-bundle
evidence, not just a success marker; missing or changed evidence reruns the gate.
Package integrity scans have a two-minute per-checkout bound for large dependency
trees; metadata reads retain their 30-second bound. A timeout is never clean evidence.
A failed fresh attempt invalidates an earlier success. Inputs changing between
phases prevent the combined candidate from being declared ready. Invalidating a
cached full-suite result does not itself require running that suite: reassess
whether the changed behavior needs it.

Local main publishers use `tools/main-landing.py`'s shared Git-directory lock
from the initial main preflight through the verified push, releasing it before
device delivery. The hook reenters an inherited lock and checks the source guard,
current catalog, and source snapshot without invoking extraction builds.
Source extraction is part of relevant development/localization work, not every
push. Feature pushes do not wait. This coordinates participating
linked worktrees, not old runners or other machines. A standalone hook owns the
lock only during its checks, not Git's subsequent network update. Fresh-main
verification and non-force publication remain mandatory.

Signed products additionally require matching build identity, executable and
resource-seal fingerprints, and fresh signature verification before reuse.
After the selected checks pass, recheck `main` and publish the authorized update **before**
independent physical-device installation. Unavailable-device retry budgets stay
unchanged but are not part of the main-push prerequisite. Keep the enclosing
build lease through remaining delivery and retain exact artifacts as usual.

For hosted UI speed, replace setup sleeps only with observable readiness.
`waitForHostedLayout` bounds waits for stable layer geometry and completed
animations in static library/multiview matrices. Stable geometry does not mean
tvOS has assigned focus: the PIN keypad fixture waits for native focus inside
its host before settling the layout and capturing each appearance. Keep loading/shimmer waits and
negative focus-observation windows intact; continuously animated fixtures are
not candidates for this helper. Viewport, Dynamic Type, OCR, and pixel assertions
must remain unchanged. Record actual timings rather than assuming a shorter
sleep improves a run.

### TestFlight: risk-based checks and a frozen candidate

Lifecycle coverage must include an older supported runtime, not only the newest
simulator. With Xcode 27.2, `isolated deinit` back deployment aborts in Swift's
task-local cleanup on tvOS 26.2 while the same tests pass on tvOS 27.0.
Use the existing captured-resource main-actor cleanup pattern instead: clean up
synchronously on the main thread, otherwise enqueue the captured resources on
the main actor without retaining the object being destroyed. Preserve cancellation,
observer removal and ownership checks. Theme music, video surfaces, source
admission and the Home sampler have lifecycle regression coverage.

TestFlight preparation is not an automatic full-matrix main gate. Select checks
from the net change since the last distributed build and the evidence already
collected during development. Record the selection, evidence, omitted suites,
and remaining stages before starting expensive work.

| Change | Default additional validation |
| --- | --- |
| Narrow UI change | Affected hosted tests on the affected platform |
| Shared behavior | Relevant package suites and affected platform integration tests |
| Broad or high-risk change, inadequate evidence | Expand to the necessary full suites |
| Release tooling only | Offline orchestration tests, then the real archive/export checks |
| Notes or ordinary documentation only | Catalog/rendering and relevant integrity checks; no app test sweep |

Run cheap release preflight first: verify credentials without printing them,
symbol-upload prerequisites, release identity, and catalog validity. After
release-tooling changes, run `python3 -m unittest discover -s tools/tests -p
test_fastlane_pipeline.py` before app tests or archives. The offline suite must
exercise real helper registration, not only mocked lane implementations.

Integrate the intended main revision once, complete requested fixes and
localization, commit the notes, and freeze the candidate before approval and
expensive validation. Record its exact commit and approved platform renderings.
Do not pull subsequent main changes into a frozen release automatically. If new
content is explicitly added, reassess only affected coverage and renew content
approval rather than restarting every stage.

Reuse passing evidence when its consumed source/configuration and execution
inputs match. A commit hash or conservative cache miss alone does not justify
rerunning every suite: inspect the delta and record a narrower coverage decision.
Do not label stale results as current or a focused run as a full-suite pass.
Tooling, test, or documentation-only changes do not invalidate app behavior
evidence when their lack of effect on its inputs is demonstrated.

Recover at the failed stage. Diagnose an assertion before rerunning tests;
rerun the affected scope after a fix. Retry an infrastructure failure in a new
bounded invocation without cleanup, preserving completed independent results.
Do not restart passing platforms or package suites just because another stage
failed. Stop and report a repeated infrastructure failure instead of entering an
unbounded retry loop.

The signed distribution archives are the release compile/signing checks; do not
require two additional Debug device builds merely to permit them. Local device
delivery is a separate operation and may reuse a verified exact-source Debug
artifact. An unavailable device must not block TestFlight. Keep project writers
serial in a worktree; independent device installation and upload checks may run
alongside work that does not mutate their artifacts.
Archives use Xcode's incremental build instead of an unconditional clean.
Artifact identity and export checks still apply to both platforms before upload.

Always retain localization freshness and reviewed translation requirements,
explicit note approval, both-platform archive/export identity and signature
checks, symbol uploads, and actual processing/distribution verification.
Never skip a known relevant failure. Selected-release retries retain their
version/build and use partial-upload receipts instead of starting another build.
Report the current stage and blocker when the plan changes; do not present a
main merge as completion of a still-pending TestFlight release.

### 3. Fail fast — you learn a result in seconds, not minutes

Most tests execute quickly, but `xcodebuild` on this Mac
routinely stalls for minutes in teardown (result bundle + simulator shutdown)
after the tests have already finished. Two things used to turn that into a
~7-minute wait for an answer that existed at second six:

- The stall looked identical to a wedged build, so the no-progress watchdog
  (`PLOZZ_HANG_SECS`, 180s) killed it…
- …and a watchdog kill triggered the from-clean self-heal, which wiped
  DerivedData and **recompiled everything to reprint the same failures**.

`run-tests.sh` now tracks how many test bundles have reported a bundle-level
result (`Test Suite 'X.xctest' passed|failed`). Those lines are flushed as each
bundle finishes — unlike the final `** TEST FAILED **` banner, which is
block-buffered and often only reaches the log once the process is killed. Once
every expected bundle has reported, the script
waits `PLOZZ_VERDICT_GRACE` (default 6s, polled every `PLOZZ_POLL_SECS`=2s) for a
clean exit, then checks for a finalized `xcresult` before reaping teardown.
A watchdog timeout fails the run without wiping DerivedData or retrying a
cold build. The separate retry for completed, failing suites is unchanged.

The poll interval matters as much as the grace: at the original 10s granularity a
20s grace could take 30s to fire, so every *green* run paid up to half a minute
of pure waiting after the last bundle had already reported its verdict.

Measured on `ProviderShareTests` (416 tests): a failing suite went 6m53s → 1m12s
(including the isolation retry), a passing suite ~10min → 29s.

Set `PLOZZ_VERDICT_GRACE=0` to check results as soon as the bundles report.
`PLOZZ_RESULT_TIMEOUT` (default 660 seconds) bounds result finalization after the
last bundle reports, allowing Xcode's 600-second simulator diagnostic collection
to finish. This is a ceiling, not a fixed wait. A readable result bundle is
always required; reaching the grace period alone never interrupts its writer.
After the writer exits, the final summary read has a separate 180-second limit
for large package shards. A timeout or unreadable summary still fails the run.
If finalization or the no-progress watchdog times out, the run fails even if a
later summary becomes readable after termination.

Large scale fixtures emit unbuffered checkpoints from completed work. The
million-programme XMLTV test reports preparation phases and every 10,000 indexed
programmes, so a slow, progressing import is not mistaken for a stalled build.
The 800,005-entry IPTV HTTP import likewise reports every 10,000 staged entries
and every completed 10,000-row database-copy batch through the real importer
progress callback, followed by commit/query/reopen checkpoints. All copy batches
remain inside one transaction; a failure or cancellation restores the previous
catalogue and freshness state, and other connections cannot see partial results.
Both workloads, their assertions, and the no-output watchdog remain
intact. No timer emits artificial progress while an operation is stuck.

### Simulator readiness and authoritative results

`NavigationLibrariesDetailViewTests` hosts the navigation arrangement editor
inside a `List` without a navigation environment object. Both shells must pass
their current profile's `NavigationStyleSettingsModel` explicitly. The test also
checks that an unrelated ancestor model cannot redirect edits to another profile.
On iOS, Settings can be hidden from the tab bar because page-header controls
remain available. The default tvOS policy still keeps Settings visible.
`NavigationStyleSettingsStoreTests` covers cross-platform persistence, the
last-destination safeguard, and iPhone overflow labels when six tabs are enabled.
On compact layouts with overflow, UIKit's More list pushes the existing tab
stacks. Check placement before selecting a row: Search should already use its
subpage header, and the same placement should survive the push and return.
Typing in Search opened from More must reach results or the empty state even
when UIKit pushes the page without changing the SwiftUI tab selection.
A pending More row selection must not push another page once the list has left
or while it is returning. After Back settles, the same row must open again.
More uses the same page background as Search, including the flat fill when
Gradient Backgrounds is off, both on entry and after returning from a row.
Settings opens its existing sheet directly.
Opening Live TV from More must load its catalog even when SwiftUI does not
change its tab selection. Returning to More stops the hidden Live TV preview,
and changing the enabled order re-resolves the current destination.
Regular-width iPad tabs remain native.

The focus host and test bundle share one `AppShell` package product. Overlapping
direct products can promote `CoreUI` into a separate framework on XCTest's
`DYLD_FRAMEWORK_PATH`, shadowing Apple's private framework and crashing UIKit
asset loading; different package roots can also duplicate runtime classes.
The default hosted build directory is `focus-shared-root-derived-data`, keeping
stale frameworks from the old graph out of the loader path without deleting them.
Hosted runs preserve raw output, reuse an explicitly configured package checkout,
and disable automatic system-diagnostic collection without skipping tests or
result bundles. An unreadable result preserves the original command failure.

Before starting XCTest, the runner waits for `simctl bootstatus -b` to finish,
including BackBoard and the system app. A simulator marked Booted can still be
initializing those services; starting SwiftUI image rendering too early can
abort or hang inside UIKit's display initialization. Startup is bounded by
`PLOZZ_SIM_BOOT_TIMEOUT` (300 seconds by default), and a failed boot stops the run.

Bundle-level console summaries only trigger the teardown grace period. XCTest
can restart after a crash, skip the crashed test, and print a passing summary
for the survivors. Every invocation therefore gets a unique retained result
bundle under `$PLOZZ_TEST_RESULTS_DIR` (by default `.build/test-results/`),
outside DerivedData and Xcode's rotating log store.
The runner reads its structured summary with `xcresulttool` and fails closed
when results are missing, unreadable, empty, or failed. Reaping a completed
driver cannot turn a recorded crash into success. Named failures can receive
the normal isolated retry only after every requested bundle reported.

Runner verdict regressions use the existing host-side unittest runner:
`python3 -m unittest discover -s tools/tests -p 'test_xcresult_summary.py'`.

### Opt-in tracker acceptance

`PlozzTrackerConnectionTests` and `PlozziOSTrackerConnectionTests` drive an
already-installed normal app on an explicitly selected owned simulator.
`PlozzTrackerStateTests` and `PlozziOSTrackerStateTests` provide independent,
read-only share-history observation inside that app's normal signed host.
The observer requires one explicit profile and share, preserves the existing
Keychain access groups, and accepts only item-not-found as absent history.
On tvOS it uses the production user-independent Keychain namespace, with no
per-system-user fallback; omitting that query attribute reads a different store.
Use these alongside real native actions and source/build provenance; a passing
readback alone does not establish that the expected history was present.
SMB source-selection drivers require the exact declared fixture before changing
any switches. The Emby-only methods are separate from the Emby/Silo/NFS methods;
missing sources must not silently reduce the scope of an acceptance run.
Native share watch-state actions also require the declared share account and
content type. Revocation checks should use a fresh remote change against an
eligible local state, not a conflict that would already prevent delivery.
Tracker snapshot changes reject imports before dispatch with a page-level error;
destination changes detected during dispatch have per-row outcomes. Native race
checks must assert the appropriate rejection and independently verify that the
destination history stayed unchanged.
Label controlled runtime edits separately from authentic playback evidence.
Compatibility checks should cover the inclusive limit and the next representable
value outside it, not just a large mismatch.
Use exact real tracker identities for unmatched-library checks. Distinguish
discarding an unconfirmed selection on relaunch from cancelling an in-flight
delivery; the former is not evidence of queued-mutation recovery.
For active-playback checks, correlate sync diagnostics with native player
open/close times and independently compare saved progress with the real player's
position. Calibrate capture with an observed attempt and respect the automatic
interval. If foreground admission postpones the attempt until player dismissal,
record that separately from a per-item playback skip; only the skip diagnostic
proves that guard ran. Unchanged history alone proves neither.

When pausing an acceptance campaign, preserve its task/dependency ledger, exact
source identity, uncommitted test changes, independent state snapshots, raw
results and attachments outside any removable worktree or session directory.
Keep credentials and private evidence out of Git. Separate reproducible build
products from historical evidence: use reusable incremental build directories
and immutable per-run result directories. Restoring evidence does not restore
simulator state, credentials or runnable manifests. Rebuild the required current
driver, recheck external state and rerun affected scenarios; never promote an
old result or an incomplete task to a fresh pass.

## App-hosted focus integration

The guide’s elapsed-time boundary test runs in the app-hosted targets: tvOS’s
native button labels and scroll views need a scene-backed capture. It samples
both sides of the time line for an empty row and a gap before a later listing.
The pinned-rail fixture measures the hero through loading and the page bounds
through native guide entry, when the category pane intentionally collapses.

Episode-panel fixtures activate native window focus before reissuing their
SwiftUI Browse entry request. Repeated window handoffs must start on Browse and
still allow the playing episode to receive actual native focus.
The rapid native-tab and Live TV Sources editor fixtures wait for each real
navigation push and pop to finish before issuing the next stack mutation or
tearing down their window. The native-tab fixture also verifies that a subsequent
window receives focus. Mutating or removing a stack during its transition can
leave UIKit focus updates postponed and contaminate unrelated hosted tests.
Library return-scroll geometry is measured after the native scroll reaches its
original offset, not after a fixed delay or merely remounting the target cell.

OCR fixtures preserve point-scale measurements when cropping rendered content.
Recognize settings within their page bounds, and reprocess merged version-badge
rows even when their observation box is taller than the individual glyphs.
Profile alignment uses OCR to locate each title, then measures its rendered ink:
character boxes can interpolate across an adjacent icon misrecognized as text.
Copy, minimum glyph sizes, and alignment tolerances remain asserted.

Hero return-focus checks wait for the native handoff before synchronous OCR,
then still require the focused frame to contain the originating link. Backdrop
fixtures mount their overlay with normal child-controller containment after the
source controller has appeared; replacing a root during its appearance can leave
UIKit focus postponed in subsequent tests. Episode fixtures declare Browse as
their native default entry and wait for its actual focus, not just its SwiftUI
binding while a row still owns focus. Their
window-handoff coverage also returns to Browse and waits for native focus
animations to finish, ensuring an earlier entry request cannot steal focus back.
The scroll-guard restoration fixture needs a window-backed view hierarchy, not
a visible key-window controller appearance. The circular-tile pixel fixture
explicitly requests its native monogram and verifies that exact focused item
before capture; it measures the focused rendering, not automatic window entry.

`PlayerSkipMarkerHostedTests` compares one live scrub track before and after
adding skip boundaries, at the same screen coordinates. Separate native-glass
instances at different positions are not pixel-identical reference materials.
Retain extended-range capture precision before converting to comparison pixels.
Capture at the window's native display scale and sample every backing pixel in
the asserted point ranges. Downsampling a 2x TV render to 1x introduces ringing
even around plain opaque capsules; a separate capsule fixture protects snapshot
fidelity. Native-resolution captures retain three consecutive unchanged-frame
comparisons within a six-second capture budget; pixel tolerances stay unchanged.

`SettingsSubtitleContrastHostedTests` measures rendered text and glyph contrast
while native focus moves between shared settings rows in Black, Dark, and Light.
It covers the media-share discovery subtitle, leading icons, manual-entry chevron,
explicit primary text, and `SettingsIconLabelStyle`. Shared `.plozzForeground`
tiers must inherit the inverted row foreground, then return to the normal palette
on blur; text outside a row must remain unaffected. Body text requires 4.5:1
contrast and supporting glyphs require 3:1 against their rendered surface.

`ShareFolderBrowserHostedTests` opens the real unified share screen with 1,551
instant-response folders, bounds main-actor stalls, and verifies returning to
the original root without widening its browse boundary. Deep scrolling must
realize onscreen native focus targets. The bounded folder viewport uses recycled
native cells: fewer than 20 are visible for the large fixture, short lists retain
their natural height, and the table/cells do not clip horizontal focus overflow.
Before each folder open, the root's presented geometry and finite animations
must settle. Fixture presentation is outside the unchanged 150 ms navigation
ceiling; the timed window still includes the folder request and its resulting
native layout. The worst sample also reports wake delay and forced-layout
duration separately; neither component is subtracted from the asserted delay.
This is isolated UI coverage, not a live-server network benchmark.

`ShareFolderNavigationTests` launches `PlozzFocusHost --share-folder-fixture`
with the same 1,551-folder production picker. It drives real remote Down input,
checks exact item advancement, opening/returning to a folder, and primary-action
focus restoration. Its Black-mode screenshot checks both focus-card overhangs
outside the label bounds. Native `XCTHitchMetric` collection requires tvOS 26+
and physical hardware for meaningful timing; inspect the retained duration,
count, and time-ratio measurements separately from XCTest's functional verdict.
One measured eight-press iteration also runs XCTest's eight-press warmup.
Accessibility queries and screenshot capture stay outside the measured window.
For an attached profile, `PLOZZ_FOLDER_REUSE_FIXTURE=1` requires the fixture to
already be foreground and avoids launching/terminating it.

`DiagnosticRecordingStatusHostedTests` exercises real Darwin notifications and
the visible acknowledgement, preserving native focus while showing the badge.
It checks the render-server expiry animation, eventual removal, and receipt
while a full-screen presentation detaches the app root from its window. Recorder
control tests run with
`python3 -m unittest discover -s tools/tests -p test_trace_device.py`: failed
readiness/visibility must not send input, a sustained recording permits exactly
one input, app-bound runner metadata is refused, and sample verification must
resolve the target PID rather than count unrelated system activity.
`PhysicalDiagnosticInputTests` is opt-in; it never launches the app and remains
outside ordinary unattended test runs. `tools/trace-device.sh` controls the
single-Select recording path. Its separate repeated-Down test requires
`PLOZZ_CAPTURE_FOLDER_DOWN=1`, `PLOZZ_CAPTURE_BUNDLE_ID`, an already-foreground
app, the subfolder heading, and a focused folder row. It supports the legacy
folder-icon buttons and the native `share-location:` cell identifiers. XCTest
adds a warmup, so expect sixteen Down presses in total, not eight. Host shell
variables need the `TEST_RUNNER_` prefix when forwarded through `xcodebuild`.
Its separate status-inspection method uses `PLOZZ_CAPTURE_INSPECT_STATUS=1`
and `PLOZZ_CAPTURE_BUNDLE_ID` to retain the actual TV badge screenshot and
accessibility tree without sending input.

For iPhone Duo captures, build the host with the **iOS 27.1 SDK or newer**.
Selecting a 27.1 simulator alone is not enough: a 27.0-linked host runs in a
678 × 386 pt compatibility window on the folded 678 × 466 pt landscape display.
Select Xcode per command with `DEVELOPER_DIR`; verify the installed host's
`DTSDKName`. Do not change the deployment target or compensate with player insets.
Launch `PlozziOSPresentationHost` with `--player-layout-fixture --live-player --video --capture-player-landscape`
for a repeatable live-controls capture; use `--capture-player-landscape-left`
instead of `--capture-player-landscape` for the opposite camera corner.
`PlayerLayoutInteractionTests.testLandscapePlayerCaptureFillsPhoneDisplay`
compares the app frame with the raw display before any screenshot resizing.
`testLandscapePlayerMarginsInBothRotations` checks the main and behind-live
controls against both edges and the folded Duo's reserved camera corner,
including both time-label edges, their alignment with the ellipsis, and clearance
for the full 44-point hit area. Use its AX frames for measurements.
`testCompactLivePresentationRowDropsFullscreenCameraClearance` collapses the
same Live player with its presentation-controls row over the upper-left corner.
The fullscreen row must clear the camera; the compact row must use only its
preview-local spacing.

For a folded Duo Home return, start a Continue Watching title directly in
landscape, close it, then tap the profile avatar to open Settings. Repeat on a
warm launch and in the opposite orientation. Check that the avatar stays visible
at its original position through the slide and remains a single hittable button
after the portrait snapshot is gone.

For visual evidence capture the whole folded display with
`xcrun simctl io "$PLOZZ_SIM_ID" screenshot --display=1 player.png`, not an
XCTest app crop. For the Big Buck Bunny footage capture, place a rights-cleared
excerpt of the [Blender Foundation trailer](https://download.blender.org/peach/trailer/)
in the test host's `Documents/player-capture.mp4` and add `--capture-open-movie`
to `--video`. Omit `--live-player` for the main player. Credit the film and
its [CC BY 3.0 license](https://creativecommons.org/licenses/by/3.0/) with the captures.

For tabletop playback, select Partially Open in Device Hub and rotate the
inner display to portrait. Use `--player-layout-fixture --tabletop-player`
with `--capture-open-movie` for a muted widescreen excerpt or without it for
the bundled 4:3 clip. Capture `--display=3`. Check both with controls hidden
and revealed, then unfold to verify the original fullscreen layout returns.
For a standalone movie, set `PLOZZ_SHOTS_FILM_METADATA` to the simulator path
of a JSON-encoded `MediaItem` alongside the capture. The player uses its
movie details and cast, and reads chapter markers from the excerpt. Add
`--capture-movie-info` to start with the Info panel open. Leave
the variable unset for the synthetic episode and playlist controls.

The `PlozziOSPresentationTests` scheme supplies a separate iOS app scene for
native Form/picker and sheet rendering. Run it on an explicitly owned iOS
simulator under the shared build lease, with a lane-private package workspace
and retained result bundle. Its host and tests share only the `AppShelliOS`
package product. `ServerSetupPresentationTests` checks rendered primary-button
text in all themes, the native provider picker's logo bounds, and transparent
WebDAV badge edges. `SettingsCommunityPresentationTests` renders the actual
compact Settings root on phone-sized windows and the regular About page in
both themes, checking that Discord, GitHub, and the QR disclosure remain
reachable. The host includes the app's logos and release-note catalog so these
checks exercise the real settings content, not an isolated QR-card fixture.
The received-setup summary is exercised with 25 servers,
multiple sign-ins per server, and 40 profiles on compact/large phones, landscape,
iPad-sized windows, accessibility text sizes, and right-to-left layout. Its
primary action stays in the bottom safe area while the full summary scrolls;
server names, usernames, profile names, and the final instructions wrap.
Empty and single-profile summaries keep the same reachable action. These tests
use synthetic received data, not pairing services or stored household credentials.
Package-only UIKit snapshots cannot replace this gate:
without an application scene, `drawHierarchy` returns an empty image.

`SystemAppearanceTests` changes the scene's device appearance while keeping the
same window and pushed sheet alive. System leaves the window override unspecified
and follows light/dark changes; explicit Light, Dark, and Pure Black remain pinned.
The iOS root owns UIKit appearance from the selected theme, not its resolved
palette. Sheets inherit that window instead of freezing the opening appearance.
`PlayerSurfaceAppearanceHostedTests` and `PlayerGlassAppearanceInteractionTests`
compare player panels against stock regular Liquid Glass in each appearance,
rather than requiring a fixed dark compositor output.
`PlayerLayoutInteractionTests` measures actual iPhone 16 Pro Max portrait and
landscape control frames against the native-player reference, including the
different skip spacing, edge margins, and non-stretching tabs.
`PlayerTransportPositionTests` also checks VOD/Live resizing and compact
landscape clearance. Grouped glass must span adjacent controls without merging
their actions; compositor coverage checks the bridge and both tap targets.

`PlayerOrientationTests` checks the UIKit player owner's close path without
another update from the hidden SwiftUI presenter, including disappearance
cleanup, closing during presentation, reopening, and stale close callbacks.
Its dismissal-frame regression checks that browsing is already portrait and
untransformed when revealed from portrait or either landscape direction on
iPhone, including a full-size, one-axis slide for landscape exits. Player
entry checks landscape bounds from the first presented frame, without a
portrait-first player or a second orientation change after opening.
Its in-place Live TV fixture checks real scene rotation for Landscape/Portrait,
Auto and preference changes, restoration on collapse, per-window ownership,
stale-owner teardown, and retained content lifecycle across expansion. The
mobile Guide rendering check compares its actual header bounds with the
standalone grid and checks the current-program surface pixels with normal and
reduced transparency at phone/tablet widths and larger text.
`PlayerRotationInteractionTests` verifies actual X taps and return to a hittable
presenting screen across rotation preferences and nested navigation. Its
pre-play cases finish or cancel version selection inside the already-presented
player, and its slow-player case compares loading and ready Close-button frames.
Its near-end local-video fixture also checks natural end-of-video dismissal in portrait
and landscape, without synthesizing an engine-ended event. Its
synthetic Emby-quality fixture serves local HTTP video so quality changes are
available; cancelling preserves the rendition, and applying a changed selection
reloads once before X closes the player. This is presentation coverage, not
evidence for real Emby transcoding or Aether loopback transport.
The failed-playback fixture also taps the actual Back button inside nested
navigation and reopens the player, covering the shared error screen's handoff
to the UIKit presentation owner.

`ProfilePickerPresentationTests` covers compact/adaptive avatar sizing, small
and large households, themes/gradients, landscape, iPad, accessible names and RTL.
Hosted animation frames check native presentation readiness, individually
staggered reveals without a capped batch, settled scale, and six or sixteen
avatars substantially settled within one second. Launch preserves its visible
cascade after presentation; manual switching must already be revealing avatars
when the native cover finishes opening. Reduce Motion
reveals every tile immediately. Scrolling a 40-profile household also checks
that newly realized cells do not inherit long entrance delays.
`ProfilePickerInteractionTests` exercises
selection, cancellation, reopening, Edit/Done, long-press editing, separate
adult/kids creation entry points, and launch/restricted management visibility.
Its selection fixture keeps the real picker and PIN components mounted across
profile-scoped content identity changes. Actual taps cover Plex cancellation,
profile-to-Plex PIN sequencing, launch selection retention, and choosing again
after cancellation targets a locked fallback. Existing profile locks and Plex
requests must leave the picker visible until a profile is explicitly tapped;
choosing another profile must not show the old target's PIN.
Slow Plex verification moves the selected Plozz avatar/name into the PIN layout
without an avatar spinner, server-user identity substitution, or premature
keypad. Cancellation must suppress late PIN presentation and restore the
original tile position; confirmed unprotected users complete without a PIN page.
Failed checks retain identity and allow retry/cancel. The native keypad reveal
must be ordered and bypass its movement/delays with Reduce Motion.
Hosted PIN layouts cover phone/tablet portrait and landscape plus accessible
long names: no horizontal overflow, no truncation, and a reachable Cancel.
A contrasting Home backdrop must stay covered
and untappable until selection completes. Fixtures disable sync and use only
synthetic host-sandbox profiles and in-memory Plex credentials.

`DownloadActivityLifecycleTests` and `DownloadNotificationDeliveryTests` cover
continued-processing admission, expiration, profile retirement, real-progress
finalization, and durable notification replay without requesting notification
permission. Their scheduler and notification clients are injected. The opt-in
`testSystemActivityReceivesRealHTTPDownloadProgressOnDevice` additionally requires
an owned physical iPhone/iPad on iOS/iPadOS 26 or later and
`TEST_RUNNER_PLOZZ_VERIFY_SYSTEM_DOWNLOAD_ACTIVITY=1`. It uses the host's own
continued-processing identifier and a bounded loopback HTTP fixture, never
stored accounts or user downloads. Simulator runs skip this system-admission
check; that skip is not device proof.

Activity progress tests distinguish the current item's measured stage from the
equal-weight overall indicator. Native subtitle checks cover episode and legacy
metadata, unknown sizes, preparation, finalization before completion, parallel
work, and completed/paused/failed queues. Episode handoffs must update the same
activity only after the preceding record is finalized; do not round an unfinished
transfer up to 100% or select an arbitrary item when several are active.
Native title/subtitle assertions keep media names and episode codes out of the
progress line. Sequential work uses a one-based current step, independent of
registry ordering; paused/failed peers and parallel work use explicit completed
counts instead. Preparation and finalization must never be labeled transferring.

`DownloadNotificationNavigationTests` checks versioned, credential-free routing
payloads, exact item generations, batch/show/season destinations, cold-start
readiness, profile authorization and cancellation, deleted profiles, and
single-consumer delivery. Its hosted tab check opens and replaces notifications
through direct, More, and manually hidden Downloads layouts without changing
saved navigation preferences. Only the rebuilt navigation stack may consume a
tap; a retiring Downloads view must not steal it before the new page appears.
Back navigation must not reopen a consumed notification. These checks do not
claim physical notification-center tap coverage.

`ManagedDownloadResumeTests` exercises the real background HTTP engine and
download queue against a bounded local fixture, with and without an ETag.
It checks that pause/resume preserves progress, issues no second full-body GET,
and produces byte-identical output. Descriptor checks cover legacy JSON ordering
and escaping, malformed identities, and profile/item/file isolation. HTTP and
HLS task lookups, callbacks, cancellation markers, and persisted HLS locations
must use the same canonical identity, including for tasks saved by older builds.

`DownloadPresentationTests` checks that changing rates and ETAs do not change the
active-queue summary's height at phone and tablet widths, with separate coverage
for accessibility text and right-to-left layouts. Live storage and transfer
sections own their record observation: progress must not invalidate the settings
view that constructs native picker menus. Actual preference changes must still
update those controls.
Compact download rows have bounded normal-text heights, expanding failure text,
and accessibility/RTL coverage. Hosted library and show checks verify visible
row density and season metadata. Native tab checks drive progress, completion,
reordering, and removal/reinsertion: only Downloads may change its image, while
Watchlist keeps its bookmark.
`DownloadsInteractionTests` taps the production library and episode menus,
checks 44-point targets and the compact queue control, returns through one Back
step, and cancels then confirms season deletion without navigating by accident.
Completed library and episode rows retain a spoken "Downloaded" label on the
shared filled download glyph, without visible completion copy or disclosure
chevrons beside their menus. Receiving 100% of bytes still does not confer the
completed state before finalization.
Native geometry checks keep episode artwork aligned with season headings in
both card styles; the framed surface must not add a second content inset.

The `PlozziOSInteractionTests` scheme adds real native touch coverage for Settings
on both an owned iPhone simulator and an owned iPad simulator. It launches the
same presentation host with an explicit settings-fixture argument, exercising
production views rather than copies. The fixture disables cloud sync in its own
sandbox before creating the app model; it does not need shipping entitlements
or stored accounts. Normal presentation-test launches still use the blank host.
The UI-test target depends on that host, not additional package products.

`SettingsInteractionTests` checks navigation from compact and split Settings,
Cards and Display Size, independent theme and playback menus, caption previews
and per-view overrides, and neighboring Home, subtitle, spoiler, Circadian Mode,
and Live TV controls. These tests must synthesize taps: direct accessibility
activation and screenshots alone miss a native List cell intercepting a
neighbor's tap. Collection-section coverage selects a collection, changes its source
and layout, saves it, and reopens it. Its fixture passes card settings through the
production Home settings page, not above the navigation stack, so missing nested
destination dependencies still crash the test host.
Featured-card touch coverage includes the logo, metadata, bottom padding and
vertical scrolling with the native context menu attached. Shared hosted pixel
coverage checks black, white and dark coloured logos in both page themes.
Keep the shared lease, private package workspace, serial
execution, and retained `xcresult` used by the presentation suite; select
`-scheme PlozziOSInteractionTests -only-testing:PlozziOSInteractionTests/SettingsInteractionTests`
with the explicit owned iOS simulator destination.

`tools/run-focus-tests.sh` runs the `PlozzFocusTests` scheme in a minimal,
separate `PlozzFocusHost` app. It uses the same package code but supplies a real
foreground window scene, which package logic tests cannot provide. The suite
exercises native focus on a loading episode slot and its handoff to an episode
near the end of a 1,000-item row. It uses local fixture artwork, not media servers.
Its 40-minute xcodebuild bound includes cold CI compilation as well as XCTest;
the CI job retains its separate 60-minute outer bound.

Pass `PLOZZ_SIM_ID` to select a simulator. Run `tools/generate-project.sh` after
changing the host or test target. Results are retained under
`.build/focus-test-results/`; the runner requires an authoritative passing
`xcresult` just like the package runner. Both runners execute in CI.

`DetailTopNavigationHostedTests` pushes a full-height detail hero through native
top tabs, the native sidebar, and a standalone navigation stack. It checks the
physical top edge and horizontal gutter after navigation, late metadata, action
focus changes, scrolling to Cast, and reopening. The shared
`DetailTopSafeAreaBreakout` must remove the actual navigation inset rather than
subtracting a fixed overscan margin. Its artwork-first reveal is checked with
rendered pixels and live focus targets, including the Reduce Motion path.

`CinematicDetailTransitionHostedTests` exercises the card-to-artwork compositor
over a real navigation stack. It checks the actual expanding and shrinking
frames, artwork-only pause, ordered foreground stages, early Back, direct-play
bypass, missing/replaced source fallback, nested-page ownership, and removal of
input guards and visual covers. Real framed and borderless poster tests also
check that the source crop excludes the caption under Reduce Transparency.
The entrance uses 400ms for the zoom, a 100ms visible-artwork pause, and overlapping
450ms foreground reveals spaced 90ms apart. Shows reveal the episode browser
after the controls, retaining the navigation guard through its final 720ms fade;
movies do not acquire that extra stage. Back uses a 280ms return without
the pause. Reduce Motion bypasses the custom sequence and its input wait.
Source snapshots are per-activation, not per-frame; full-window covers are
released at the artwork handoff, and the small return-card image is scoped to its page.
The opening uses an asymmetric cubic curve with a quick pickup and gentle landing,
without overshoot. The early artwork blend belongs to that same property animator,
so pausing or canceling the zoom also pauses or cancels the blend. Foreground
reveals use the matching curve with 10-point travel; timings and reveal order are
unchanged. Hosted checks cover curve monotonicity and coordinated pause behavior.
Cancellation regressions deliberately keep the main actor occupied until each
reveal sleep expires, then finish the entrance before its continuation resumes.
Ready actions, disappearance, and immediate completion must retain `.complete`,
paint the metadata and controls, and release covers/input guards. This is an
ordering test, not a frame-pacing benchmark. Source replacement during entry
must neither hide the destination nor return to the replacement's artwork.

`DetailTransitionVisualRegressionTests` uses the production show page and real
poster cards. It asserts that the outgoing thumbnail is transparent within the
first third of the zoom and is never reused as a loading backdrop. The resolved
detail image joins the expansion as soon as it is available. Reverse endpoints
are compared against rendered focused-artwork pixels for framed/borderless and
outlined/highlight cards; corner radii scale with the artwork and use continuous
corners. The source's focused rectangle and radius are captured at activation;
native UIImageView artwork uses its public `focusedFrameGuide`, since the painted
focus expansion need not appear in the image layer's transform.
Back starts toward that shape immediately while native focus restores underneath.
A replaced source or changed window size uses a nonspatial fallback. A temporarily
unrealized source still returns to its captured shape without waiting for focus.
The episode browser keeps its layout while masked until its final reveal and
cannot take entry focus during a whole-show or episode-context entrance.
Both routes must reach the actual native Hero Play control; Reduce Motion
retains the same entry destination.
Its rendered keyline check waits for native focus completion and the artwork's
painted width to settle, then compares artwork and About in one captured frame.
The settling condition is independent of x-position, so real misalignment still
fails. Native/custom focus paint can outlive focus callbacks; fixed sleeps and
separate snapshots can compare different stages of that return. Retain the exact
measured images and the one-pixel alignment tolerance.

When its real backdrop is ready, opening motion starts in card/router activation,
before creating the detail page. An empty destination must not animate: a cold
request keeps the existing source image until the real preview is available,
then starts the same zoom. There is no substitute image or added loading screen.
A late destination adopts an in-flight entrance rather than replaying it.
Render-server snapshots avoid a full-window bitmap draw on the main thread.
The hosted tests also delay destination mounting and withhold return focus to
verify that neither creates a new pre-animation wait.

Prepared title routes use `withCinematicDetailNavigation` to commit the real
stack change without a second native navigation animation. Unprepared routes
retain their normal animation. A UIKit appearance observer keeps the opening
cover until both the artwork has landed and the destination has appeared.
Production detail pages also wait for a displayed backdrop preview before
starting the artwork pause and title/button reveals. Full-resolution upgrades do
not restart that sequence. Exhausted artwork candidates release the cover and
controls without a picture; Back remains available while artwork is pending,
and a playing trailer satisfies backdrop readiness without waiting for a still.

Known movie/show backdrops warm after 80ms of stable card/hero focus, with only
one unclaimed focus warmup active and image work on the background lane. The
warmup preserves provider priority rather than pinning a provisional fallback.
The exact preferred preview is retained under its policy-qualified preview key
and can paint the first frame at selection. If selection happens during lookup,
navigation adopts that lookup and uses foreground image loading; it does not
start another provider lookup or let focus loss cancel the selected request.
Blur/disappearance cancels unclaimed work. A full-quality upgrade keeps the
chosen reference, including when the upgrade fails.
The row's older library-only backdrop warmer skips these movie/show cards,
so it cannot compete with the policy-selected request for a different image.

Selection starts any still-needed first-paint request, scoped to the navigation
and joined by the destination. Its preview can feed the expansion before the
page mounts. Poster-only discovery still waits for its authoritative
enrichment. `ArtworkResolutionState` relays the displayed image itself (including
cached and fallback previews) and terminal failure, rather than making the
transition wait for a final-resolution URL callback and another cache lookup.
Focused regressions check request adoption, preview delivery within 500ms,
late-artwork ordering, failure, trailer readiness, and Back during the wait.

`PlozzHomeFixtureTests` builds the real Home view with local provider/artwork data
and drives native left/right/up/down movements without manual input. It is an
isolated simulator workload, not an emulation of an older TV's processor.
`ArtworkLatencyDiagnosticsTests` is separately opt-in: explicit environment
paths identify a sanitized Home snapshot and a local configuration bundle; its
attachment records provider lookup/image durations, never credentials.

`LibraryChannelActionsRemoteTests` drives real guide menus and playback controls
with local channel data and a test engine. It checks show/movie identity delivery,
player teardown on navigation, and display-policy permission across preview,
fullscreen and return-to-guide. These are policy/UI checks, not measurements of
an HDMI handshake. Native menu actions are accessibility cells, while the channel
menu's actual focus can belong to a descendant of its labeled button.
`LiveChannelOutputGroupTests` covers independent audio/display ownership and
prevents uncommitted previews from inheriting a departed display owner. Library
schedule/session tests cover original-account navigation, paused program
identity and immediate authorization revocation.
They also reproduce a ready decoder with a provisional zero clock, readiness lost
during a corrective seek, and exact three-second end-boundary tolerance.
`ChannelPositionReadinessHostedTests` generates its own small local video and uses
the real Plozzigen decoder in a visible window. It checks nonzero-start readiness
and retained preview/display-policy reloads without mistaking them for movie
completion. Its temporary media is removed after the test; it is not an HDMI
hardware acceptance test.
`GuideVerticalNavigationRemoteTests` uses the production recycled guide with a
wide movie above shorter programs. It checks current-program Up/Down entry,
offscreen rows and no-guide content, deliberate horizontal handoff to native
navigation, and the Now reset. Row focus eligibility participates in the cached
row revision so only affected visible rows are rebuilt. The collection's optional
focus delegate has no superclass implementation to call.

Back restores the captured source page behind the moving artwork immediately,
not a snapshot of the outgoing detail page. The popped content stays hidden
through teardown. The cover remains until both reverse motion and the real pop
finish; source scroll offsets and focus are restored beneath it before removal.
The return waits for UIKit's transition coordinator and crosses one render
boundary before requesting focus: navigation's deferred after-commit focus reset
must finish first, or it can overwrite an already-focused source card. This is a
one-shot display callback, not a timed retry or navigation cooldown; forced
teardown and app deactivation cancel it. Recreated cards are resolved by stable
item identity within the surviving source scroll container, then by captured
geometry. Non-card routes retain their captured focus target.
Home and detail hero focus handlers ignore these restoration events rather than
starting another scroll/recede animation. Ordinary user-driven timing is unchanged.
Coverage deliberately delays the pop by 700ms (longer than the reverse animation),
checks both spatial and nonspatial covers, restores a displaced scroll offset,
and observes actual UIKit navigation animation flags. Window-scoped ownership
keeps the return alive after the SwiftUI page is removed, then releases it at
handoff. The source snapshot is also released on a memory warning.

Pinned navigation's passive arrow/swipe observers must honor the cinematic
input gate: a consumed Left is not an unresolved page boundary. Capture the
window's input epoch at gesture start and recheck it before any deferred rail
action, so work queued across a transition cannot open navigation afterward.
The native Search boundary observer and explicit sidebar-open requests use the
same gate. Visual completion does not release a held press or touch: suppression
drains through its end/cancellation and the rest of that event's observers.
Fresh input works without a cooldown; Back remains native, and app deactivation
or forced teardown removes the guard immediately. `PinnedReturnInputHostedTests`
covers blocked/queued Left, held and mixed input, swipe epochs, fresh navigation,
and the real pinned-edge callback changing UIKit focus.

Input filtering is not enough to exclude native Up/Down focus moves. The pinned
shell registers its observable `NavigationChromeModel` with the window:
opening hides the rail immediately; return can draw the rail but disables every
row and page button through input release. Those visibility changes do
not run a second chrome animation beneath the cinematic cover.
Presented detail sessions also hold chrome ownership independently of delayed
stack-depth reports, releasing it on dismissal/disappearance. A late appearance
callback cannot let a closing page reclaim that ownership. Source layout is
resolved before focus restoration. Native commands have distinct generations,
wait for an attached, sized, enabled control, and announce the SwiftUI focus owner
only when that control is eligible. Repeating a request does not depend on a
Boolean changing from false to true. Ordinary native focus observations remain
separate from commands, preventing navigation snapback.
`PinnedChromeTransitionHostedTests` queries the real rail's native focus targets,
checks hiding through zero-depth reports, and covers explicit source-focus
requests and recreated-card lookup. `NativeFocusRequestHostedTests` covers repeat,
pre-mount, and disabled-control commands with a competing native card.

Fresh processes start on Home with the pinned rail's real rows unfocusable until
explicit navigation entry. Scene selection remains available during same-process
root reconstruction (including add-server/profile flows); explicit routes and
standalone Live TV admission retain their priority. `DetailReturnFocusRemoteTests`
starts on the production Home hero with navigation closed, then opens and closes
real detail pages repeatedly, including moving to a neighboring source card.

Pinned rail ends use non-focusable layout spacing, not invisible focus bumpers.
Up at Profile and Down at the last destination retain the actual item's focus;
there is no deferred bounce/recenter or artificial held-focus styling.
`PinnedRailBoundaryTests` drives repeated and held native remote input against
short and long production rails, checks both ends, and verifies Right still
returns to page content. It also captures the profile name after top-boundary input.

`NavigationDestinationHandoffTests` records native content-button focus while
the production rail switches between delayed Home, Music, and Settings pages.
It rejects any focus visit to the outgoing page, covers reselecting the current
page, and holds readiness explicitly while replacing a pending destination or
pressing Right. The rail remains usable until the latest matching page is
presented; no invisible focus target or fixed navigation delay is introduced.
New-page completion requests the first visible content control while retaining
the focused navigation row until that request runs, instead of dropping focus
into the expanded rail's nearest neighbor. A multi-card fixture checks that the first card,
not the second card beside the expanded menu, receives entry focus. Right-return
to the already-selected page retains its existing behavior.

`NativeSidebarHandoffTests` distinguishes Select from Right using stock native
tabs and the production Home hero. Select must enter the chosen destination
without visiting Home's measured focus region. Right closes native navigation
and returns to the current page without selecting a different highlighted tab;
that return also acts as a positive control for the recorder. The incoming test
control deliberately occupies a disjoint region, because retained tab content
can share a hosting ancestor. These focus checks do not rule out a transient
visual highlight or establish physical Apple TV behavior.

Native Sidebar wraps every content destination in `NativeSidebarFocusDestination`.
Selection begins a generation-checked handoff before the binding changes; inactive
and not-yet-presented pages cannot accept focus. The shared presentation anchor
waits for `viewDidAppear` and a render boundary before enabling the selected page.
Native tab transitions and sidebar controls remain system-owned. Revisited tabs
use the same gate; reselecting the current tab does not wait for another appearance.
Hosted tests hold destination mounting while checking outgoing focus eligibility,
and remote tests reject focus arriving before the handoff completes.

Card focus has three independent options: System (native tvOS projection),
Highlight (custom sheen/lean) and Outline (custom glass). Absent per-profile
preferences use System; saved `highlight` and `outlined` values are not migrated.
The System path uses actual TVUIKit media controls: `TVPosterView` for media
Posters and `TVCardView` for composed Cards and read-only information. Images are
assigned to `TVPosterView.image`, never directly to its internal image view.
The shared artwork loader remains responsible for caching, provider selection
and spoiler-safe sources; a stable poster control stays mounted while it loads.
Native poster controls render artwork only, without a TVUIKit footer.
`SystemPosterCaption` owns the title/subtitle layout below the image;
actual native focus observations select primary or secondary text brightness.
Its fixed-height slot reserves the density-scaled caption drop. A separate
vertical animation moves the labels down on focus and returns them on blur,
reversing from the current presentation position when interrupted. The model
always contains the latest focus destination, not a deferred completion write.
Reduce Motion applies the destination without animation.
`MediaRowEpisodeEntryHostedTests` samples caption pixels from the window's
presentation-layer tree rather than repeatedly snapshotting the whole UIKit
hierarchy during the short focus animation. A separate animated-marker/jump
control verifies that the sampler detects real intermediate positions without
inventing them. Glyph travel, row stability, and Reduce Motion assertions remain
unchanged.
Short captions are centered; overflowing captions reuse the existing marquee
speeds and reading pauses. Plain labels own a removable Core Animation
translation with a resting model position, so blur restores the text immediately
without awaiting a task or retaining an interrupted SwiftUI scroll.
The native image carries accessible title/subtitle metadata, while the visible
caption is hidden from accessibility to avoid duplicate announcements.
Badges and resume controls live in the documented image overlay. Series artwork
extension and spoiler blur are content preparation only, not focus effects.
`PosterCaptionRemoteTests` measures painted text bands in screenshots before
and after held/reversed navigation and metadata changes. It requires inactive
captions to be dim, the focused caption to be bright, and title/year baselines
to follow only their own focus, returning fully after rapid reversals.
A long-title case verifies that the marquee
still moves, resets on blur, and does not widen the artwork. Only the artwork's
focus expansion, projection and lighting remain system-owned; captions no longer
depend on interrupted native footer animations or appearance resets.
Prepared poster images use the displayed content size in points and the device
display scale in pixels. TVUIKit derives focus growth from the image, so raw
high-resolution cache dimensions must not become the poster's logical size.
For original artwork, adjust UIImage point-scale metadata without redrawing the
pixels or changing their alpha channel. Only extended/blurred content is rendered.
Pin decorations to the native overlay container with constraints; do not rewrite
their frames during native focus layout.
`TVCardView` hosts live content in its documented `contentView`. Neither control
overrides `focusSizeIncrease`, adds transforms or manufactures lighting/outlines.
Home Libraries use the shared `NativeArtworkPoster` in System focus, with 16:9
artwork owned by `TVPosterView` and `SystemPosterCaption` outside the native
surface. Neither library nor server text may become part of a `TVCardView`.
The native artwork carries accessible names (including localized synthesized
library names) and the original selection action; the caption reserves its own
focus travel without scaling or changing the row footprint. Existing music
callers retain the shared poster's square default.
Custom Highlight/Outline Library cards keep their inner artwork clip so
fill-scaled images cannot cover card padding or caption spacing.
`NativeLibraryCardHostedTests` loads controlled loopback artwork into real Library
cards inside lazy rails, checking aspect ratios, unchanged slot widths, caption
separation, native activation, missing artwork, and custom card geometry across
framed/borderless modes and standard/compact density.
The documented `cardBackgroundColor` uses the active theme's raised surface,
and hosted text retains that same theme rather than being forced into Light.
TVUIKit still owns the state-dependent alpha, projection and lighting. This keeps
detail information and attribution surfaces from becoming pale platters in a dark
app. Borderless information groups retain padding inside the native surface,
without borrowing the custom focus style's extra column gutter.
Card fitting
honors finite width proposals; unspecified-width probes must not install the
10,000-point expanded fitting size as the card's content width.
Sizing queries are read-only: SwiftUI can ask for a zero/minimum width after it
has already measured the eventual placement. Changing `TVCardView.contentSize`
inside that query shrinks live content to the probe (for example 135pt inside a
300pt slot), cropping labels and replaying apparent reveals on later layout passes.
Only `NativeTVCard.Container.layoutSubviews` commits the actual placed bounds.
Hosted information-card regressions repeat those probes under animated parent
updates, require stable pixels and dimensions, and verify real score changes still
render. Do not suppress all child animations or discard metadata updates to mask it.
Loading shimmer's repeat must be scoped to its gradient stripe with
`.animation(_:value:)`, not started by a broad repeating `withAnimation` in
`onAppear`. A device reproduction showed native Details/Playback text opacity
and rating-label bounds cycling every 2.3 seconds with **zero** card updates,
fitting calls, or layouts. That was a separate fault from sizing probes: the
loading repeat had escaped into native-hosted content. Isolating the stripe
stopped both the observed symptom and the recorded layer changes.
Hosted tests also keep the shimmer itself animated, exercise deactivate/reactivate,
and require sibling information pixels to remain stable. The existing Reduce Motion
branch remains a static dim without an animated stripe.
Simulator refresh tests alone did not reproduce that device-only leakage.
Unspecified-height queries use compressed Auto Layout fitting, not an expanded
height: flexible rating labels otherwise become 10,000 points tall and inflate
the About column's text measurements. A non-focusable container reports the visible
content size to SwiftUI and positions TVCardView's intrinsic focus outsets outside
that slot. The resting plate therefore aligns with its section heading; native
focus can still expand beyond it without changing layout.
The poster adapter likewise keeps native horizontal focus outsets outside its
SwiftUI width. Its container lays out the native control at its intrinsic size
but reports only the requested artwork width. Otherwise a surrounding stack
feeds the outsets back as artwork width, enlarging posters and consuming row
spacing. `NativeFocusRequestHostedTests` compares artwork sizes and gaps in
production `MediaRowView` rows against the pre-caption-separation adapter for
portrait, landscape, and Continue Watching layouts. It also checks caption
animation interruption, unchanged layout height, and Reduce Motion.
`ProductionHomeNavigationTests` exercises Continue Watching press-and-hold with
actual remote input across System/Highlight/Outline focus and Posters/Cards.
Movie cards and portrait/landscape episode cards must open the watched-state
and removal actions at both 0.6- and 1.2-second holds, without playing or
navigating; dismissing must restore focus, and ordinary Select must still play.
`LiveJellyfinHomeRemoteTests.testContinueWatchingMenusWithRealPlexLibrary` is an
opt-in, read-only counterpart using the production Plex provider and action
coordinator across focus styles and episode layouts. Supply
`TEST_RUNNER_PLOZZ_JELLYFIN_HOME_BROKER` using the private loopback broker
protections above, with a `/plex` response and an authorized internal account
whose first Continue Watching item has a resume point. It opens and dismisses
menus without selecting actions or starting playback. Simulator success does
not establish physical Siri Remote behavior. Repeated live-Plex runs have also
shown intermittent missing menus alongside multi-second simulator rendering
stalls, so a failed run alone does not establish a physical-device regression.
`NativeInformationCardHostedTests` covers
the actual information grid with a long synopsis and four ratings, checking
bounded, stable card dimensions. `NativeFocusRequestHostedTests` compares the
actual resting `contentView` bounds against its SwiftUI layout container.
Native card measurement also supports unspecified-width proposals from horizontal
music rails, using the content's intrinsic size rather than a zero-sized container.
Poster containers remeasure when TVUIKit settles its intrinsic focus clearance
during native layout, preserving artwork height as well as width.
Fixed-width information cards retain their constrained measurement path.
System-focus music artwork uses the same native poster and separate caption
components as video cards, without a generic card platter behind the captions.
Music browse actions are ordinary native buttons rather than cards wrapping
another background. Music rails allow native focus overflow.
The standalone native monogram adapter prepares square, circular-alpha image
data; production avatar controls use the scoped custom treatment instead.
System bypasses app-defined focus surfaces, edge strokes, resting shadows and
focused z-index changes. Custom Highlight/Outline retain their styling.
Horizontal rails do not clip native focus overflow.
Caption movement is independent of the genuine native artwork focus effect.
The season bar's outer reveal mask preserves the same focus overflow as its
scroll boundary, so a focused edge chip is not clipped during the reveal.
In the season episode row, the System focus owner encloses only the thumbnail
and its artwork badges, not the title or synopsis below it. The episode thumbnail
and interactive loading/retry placeholder use TVPosterView under System.
Cast/artist portraits and
profile avatar controls use the existing circular Outline treatment when System
is selected. `plozzCircularFocusStyle` scopes both the focus owner and its visuals;
it does not change the saved preference or ordinary media-card focus. Existing
Highlight/Outline selections remain unchanged. Regular media poster captions retain the existing density-aware
title/subtitle font sizes. Captions add no resting gap below the native image's
reserved focus frame. This zero-point gap is constant across display densities;
focus travel has its own reserved space.
Neither animation progress nor native footer insets resize the caption layout.
Rows that reserve a subtitle line keep it even when the year/subtitle is absent,
so folder and media cards retain equal heights. Captionless episode controls
keep their existing geometry. Custom Highlight/Outline retain
their existing whole-column focus routing and artwork-only visuals.
`CastFocusRemoteTests` uses the real cast row with full names and portrait-shaped
images, checks focused image/label bounds and circular corner pixels, and verifies
Select still opens the person. A square image with no name is not sufficient
coverage for this native-monogram regression.

The user-driven device trace captured a `UIKitFocusableFillerItem` owned by the page's
scroll view taking Down while the entrance gate was active. Page scrolling is
disabled during that entrance, then restored on completion; hiding or disabling
lower leaf content did not remove the scroll container's filler.
The browser stays mounted for its staged episode reveal: a 48-point upward
movement and 0.72-second fade at default timing, with a gentle start and stop.
Logo, metadata, and controls use a symmetric ease-in/ease-out curve over 0.45 seconds,
starting after a 0.10-second artwork pause with 0.09-second stage spacing.
Episode duration is independent of those foreground timings. Artwork pickup,
reverse motion, and episode travel remain unchanged, and entrance input stays
gated until the episode reveal finishes.
Lower detail content first mounts after the episode row has received focus and the browser's recede
animation has completed, so rapid early Down presses cannot enter its blank
scroll region. The page remains at least one viewport tall before that reveal.
Episode-context entry keeps the hero visible and the prepared episode unfocused;
Reduce Motion uses an immediate completion. Once revealed, lower content remains mounted so later
navigation preserves its state. No extra hosting controller divides native
button focus from the original page tree.
`DetailTransitionVisualRegressionTests` also moves horizontally between real
episodes during the production browser reveal. The outer page must remain at
zero, the compact logo must retain its 72pt top clearance, and normal scrolling
must be restored afterward. Pixel checks compare the season pill's outer edge,
resting episode artwork, and About's leading keyline. Coverage includes all
card focus styles, explicit episode entry, and scroll-guard
removal without disabling nested rails or overriding an existing entrance gate.
Single-season round trips through the lower information sections must preserve
the horizontal episode offset, restore the page to the browser's vertical stage,
and settle native focus without leaving scrolling disabled. The isolated
episode-row regression repeats re-entry across all card focus styles and retains
the browsed card while its entry geometry remounts.
`testRelatedReturnsDirectlyToVisibleEpisodeWithoutSeasonFocus` separately returns
from the second Related poster straight to the episode, without a season-chip
handoff. Across every focus style and three round trips, actual native focus must
remain on the episode, its full frame must be onscreen, the page must return to
zero, and the horizontal row offset must remain unchanged. Screenshots retain
the rendered result; testing only the focused item misses an offscreen selection.
Presentation-layer samples also require at least eight intermediate positions
and 300-600ms between 5% and 95% of the normal-motion return. The 0.6-second
page animation must not inherit the much shorter focus-effect duration; its
visible duration must match an unforced native downward reveal within 150ms.
Compare native Up and Down over the same settled endpoints, separately from
the manually positioned deep-return cases. Both directions retain 1.2 seconds
of samples and verify the captured endpoint has settled; a partial downward
trace must not redefine the 5%-95% distance.
Nine-move native-focus bursts at 0, 30, 80, 150, and 300ms intervals end on each
row, across all three focus styles. The final focused item must be fully visible,
its page destination correct, and scrolling enabled. These exact-target bursts
exercise animation races, not directional candidate selection.
`DetailReturnFocusRemoteTests.testEpisodeCastDirectionsRevealTheFocusedRow`
separately uses actual remote Up/Down on the production series detail. First
entry must focus the first cast member; after one Right, re-entry must focus
the second. Remote calls may wait for idle; the hosted burst matrix supplies
the rapid timing.
Its sparse-row cases use real remote directions from left, middle, right, and
horizontally scrolled episode positions. A single cast member must receive
focus before Related; without cast, a single Related card must be reachable.
An empty Related row must not block Cast. Both directions and all card focus
styles are covered.
`testRapidPassThroughEpisodesPreservesTheBrowsedEpisode` moves among Cast
columns, immediately sends three Up presses through Episodes and Seasons to the
hero, then returns Down. Across every focus style, actual native focus must
return to Episode 1 (then a deliberately browsed Episode 4), rather than
replacing its remembered selection with Episode 2 during the upward pass.
Remote calls in the reproduction arrive about 220ms apart, before the page
animations finish.
System Reduce Motion must reach the same destination without the full-page animation.
The production browser-layout test also samples the rail's presented position
after completion: it must stay within one point of its final position. Checking page offset alone
misses the spring's measured 7–8.5pt post-completion movement of the whole browser.

`NativePosterComparisonTests` is an opt-in, simulator-only comparison, enabled by
`TEST_RUNNER_PLOZZ_NATIVE_POSTER_COMPARISON=1` on `PlozzHomeRemoteTests`. It captures
compositor screenshots of bare TVPosterView controls and the production adapter
with the same source pixels/content size in Default and High Contrast modes.
Red image landmarks and yellow overlay landmarks distinguish scaling from
edge cropping. It also isolates initialization order, subclassing, SwiftUI
hosting and overlay-hosting choices without changing production styling.

On tvOS 27, accessing `TVPosterView.imageView` while `image` is nil reproduced a
zero `focusSizeIncrease` that persisted after assigning an image. Image-first
construction retained the native 20-point horizontal / 11-point vertical
expansion defaults for the 400x225 fixture. Reading intrinsic size, subclassing,
SwiftUI hosting and adding a SwiftUI overlay after the image did not cause that
zero. Bare native controls also showed slight image-edge cropping under High
Contrast, so that observation alone is not proof of an app-authored transform.
The production adapter therefore initializes TVPosterView with its image before
accessing imageView. While artwork loads, a cached opaque placeholder supplies
the correct image geometry; it is content, not a replacement focus effect.
Replacing that placeholder keeps the same native control and expansion defaults.

The same opt-in comparison includes `TVMediaItemContentConfiguration.wideCell()`
in stock collection-view cells, updated with the native cell configuration state.
On the tested tvOS 27 runtime, image landmarks grew about 11% in Default mode;
under High Contrast they became about 3% closer while a white outline appeared.
Overlay landmarks stayed almost unchanged under High Contrast. This reproduced
the contrast-specific behavior without Plozz's media adapter or custom focus
styling. The focused frame guide alone is not evidence of actual image growth:
use the captured image/overlay landmarks and screenshots.

Media-card focus uses `PlozzCardFocus`: native focus notifications update ordinary
observed state, while explicit focus requests remain separate. A TVUIKit focus
notification must not write back into `FocusState` and reset the containing scope.
Surfaces with independent focus chrome retain ordinary SwiftUI focus.
`SystemDirectionalFocusTests` drives real remote arrows through production media
rows with a preferred hero above, including horizontal scrolling, direction
reversals and vertical row changes in both card layouts. Programmatically
requesting the next focus target is not an adequate substitute for this test.

`NativeFocusProjectionTests` covers the perspective/Z transform that ordinary
2D layer conversion loses. Real card tests compare the projected artwork's
rectangle and rounded corners against painted pixels through a native pop.
The opt-in `FocusStyleSettingsCaptureTests` runs only on a disposable simulator,
sets the real High Contrast Focus Style, checks the on-screen ring and circular
shape, checks its accessibility label, verifies Select fires once and long press
opens a context menu without selecting, then restores the original setting. Run it
with `TEST_RUNNER_PLOZZ_SYSTEM_FOCUS_CAPTURE=1` on the `PlozzHomeRemoteTests`
scheme after building/installing `PlozzFocusHost`.

Hosted coverage includes actual projected circular artwork, framed/borderless
return geometry and loading-row overflow. These are correctness checks, **not
Apple TV performance evidence**. Before calling System an improvement, compare
all three options on the same physical TV, profile, warm artwork and navigation
sequence (horizontal/vertical moves and rapid reversals). Use the
[performance playbook](performance-debugging.md) to compare hitch ratio, frame
times, main-thread stalls and memory, while checking clipping, captions and
Reduce Motion. Keep Home movement/backdrop timings and networking fixed in the
comparison; do not remove either custom option based on simulator results.

## Managed Jellyfin stream authentication

`ManagedAuthenticatedHTTPResolver` uses Jellyfin's supported `ApiKey` query
parameter, not the legacy `api_key` spelling that newer servers reject when
legacy authorization is disabled. This applies to Music, theme audio, video,
and other managed resources. Emby's `api_key` and Plex's `X-Plex-Token` remain
unchanged. `ServerToggleTests` asserts the canonical Jellyfin parameter alongside
fresh-account resolution and stale-credential rejection. On a Jellyfin server
with legacy authorization disabled, a selected Music track must start and advance
past 0:00 rather than fail with `NSURLErrorDomain -1013`.

## Library held-direction navigation

tvOS library grids retain lazy, paged rendering and use six columns at Default
density; other density presets and Search's column count are unchanged. The
existing bounded metadata-fetch budgets remain independent of this layout change.

On tvOS, System-focus libraries use a `UICollectionView` with reusable
`NativeTVLibraryCell` focus owners and `TVMediaItemContentConfiguration`.
Recycling a focused-control-origin `TVCardView`/`TVPosterView` ended a held Down
gesture after three or four rows even with all 500 items loaded. Reassigning
enabled state, adding focus sections and forwarding presses did not correct it.
Retaining every card corrected the symptom but is not acceptable for large
libraries. The interim SwiftUI-focus/content-configuration bridge preserved the
hold but lost visible native artwork focus on the physical TV. Real UIKit cell
focus and UIKit-delivered configuration state are required; manually setting a
configuration's focused flag is not equivalent.

The native collection observes individual visible `LibrarySlot` objects, reuses
decoded artwork, and cancels cell work on reuse/disappearance. Captions and the
scrolling SwiftUI header stay outside the artwork's projection. Custom focus
styles and iOS retain their existing grids. The shared view model still owns
provider-neutral paging, collections, sort generations, and the A-Z index.

`LibraryHeldScrollTests` drives real remote holds through the production grid,
measures the actual scroll view's offset, checks both framed/borderless native
presentations with preloaded and paged data, and verifies selecting a real item
after fast scrolling. Pending metadata must not prevent the native index from
continuing to scroll. A focused native fast-scroll index is not a lost-focus
failure; requested focus or loaded-slot counts alone do not prove traversal.
After leaving fast scroll, delayed metadata arrival must preserve the current
viewport rather than restore an old offscreen focus preference. Explicit detail
return requests remain separate from this passive preference.
System-grid loading cards use plain gray artwork and caption bars, without
visible loading copy or playback glyphs. They retain their real cell focus
identity and announce Loading to accessibility; selection and context actions
stay disabled until metadata arrives. Skeleton caption lines reserve the normal
font metrics, so filling a card never changes its layout height.
The remote fixture also bounds resident cells and exercises context-menu
navigation, return focus/scroll position, switching to Collections, and a
600-member collection. `NativeGridMediaHostedTests` compares actual painted
poster bounds before/after real collection-cell focus, checks caption separation,
and compares the detail-transition source rectangle with those pixels. Ordinary
non-grid native lockup controls are unchanged. These simulator checks do not
establish physical touchpad behavior or Apple TV frame-time performance.

For the shared System grid, `see-all-grid-scroll` checks a complete simulator
traversal, not display timing. On an approved physical TV, use
`tools/run-physical-home-rows-first.sh` with the isolated, optimized
`com.thatcube.Plozz.FocusHost` (`--build-grid-fixture`, verified install,
then `--build-runner`). `--check-grid` exercises held and repeated inputs,
the alphabet rail in both focus paths, delayed pages and detail return.
`--measure-grid` with `PLOZZ_GRID_ARM=control` must register the injected
stalls before comparing `swiftui` and `native`. Alternate the order of paired
runs. Compare median `XCTHitchMetric` milliseconds per second only for complete
14-row routes at 700 ms per input. The 168 titles share cached art to isolate
scrolling; this does not measure provider latency or cold image decoding.

For paged Browse, alternate `PLOZZ_GRID_ARM=hold500` and `hold500k` with
`--measure-grid`. Each arm generates only requested pages, warms up once and
measures four continuous four-second Down holds from the first row. Compare
rows traveled, scroll offsets, loaded titles, sampled resident cells, physical
memory and native hitch metrics together. Reversing direction must take one
press. `--check-grid` also jumps to item 250,000 in the larger catalog, opens
and returns from detail, crosses the letter boundary and holds Down again.
This tests sparse indexing, not loading half a million images or traversing
the entire catalog.

`NativeLibraryRefreshHostedTests` covers count corrections while scrolled,
same-count catalog updates, cell/selection identity, and retained native focus.
Count-only changes insert/remove tail slots without resetting the collection.
Catalog refreshes update existing `LibrarySlot` objects in place, including the
pages visible when the refresh commits; they must not strand cell observers on
discarded objects.
The issue #15 regression uses 2,178 items and the default 28/42-item paging plan:
load index 1,750, scroll away, refresh the catalog, and return without reopening.
Both the shared model and the hosted native grid must refill the invalidated
off-screen page; the native placeholder must update in place and select the
refreshed item after its delayed page response arrives.

The displayed grid's `contentGeneration` is separate from the first-page/refresh
request token. Only replacing the browsing order invalidates cell callbacks.
Failed background refreshes leave existing callbacks and in-flight page loads
usable, while successful refreshes cancel old page loads before publishing new
slot contents. Mode/sort tests still require retired callbacks to be rejected.

## Extras artwork

Extras rails on tvOS and iOS opt into the shared `CardArtworkPolicy.extra`.
The extra's primary artwork precedes server backdrop selections and legacy
fan-art fallbacks, without changing its provider kind or playback identity.
Generic movie-title artwork enrichment is disabled for extras, including when
online artwork is preferred. Their image-resolution identity is separate from
ordinary cards so an earlier online winner cannot leak into an extra's image.
Rendering and remote prefetch use the same ordered, deduplicated candidates.
Ordinary movie, episode, and spoiler-safe artwork policies remain unchanged.

`ExtrasArtworkPolicyTests` covers distinct thumbnails with a shared parent
backdrop, explicit artwork selections, missing and failed primary images,
authenticated URL preservation, network-file artwork, both online preferences,
and actual rendered pixels after a generic card has cached the wrong image.
Plex, Jellyfin, and Emby provider fixtures independently verify that extras keep
their own primary image paths before the presentation policy selects them.

## Server-defined collections

Movie/TV libraries expose the same horizontal Titles / Collections control for
Plex, Jellyfin, and Emby. Both options stay visible, selection stays distinct
from focus, and moving the remote focus alone does not switch the page.
On tvOS the options form one connected control with a readable material backdrop
(opaque when reduced transparency is enabled) and a selected-segment fill,
without checkmarks or underlines. The library header scrolls with the grid rather than
remaining pinned; mode switching stays available in loading, empty and error
states. The iOS mode control likewise scrolls with loaded content.
Opening a collection uses the same full vertical poster grid as library/folder
browsing, not a detail hero with a horizontal contents rail.
Native Jellyfin/Emby BoxSet roots remain browseable; Plozz
does not add synthetic Collections libraries. Previously cached synthetic Plex
shortcuts are filtered on read and future writes without clearing other Home
or navigation data.

`MediaProvider.collections(in:page:)` discovers collections belonging to a
specific library. It is distinct from collection membership: listing collections
must never filter a collection's contents down to other collections. Mode
switches isolate page counts, sorts, letter offsets and pending requests; stale
callbacks cannot change the newly selected mode. Merged-library providers keep
separate title/collection buffers and forward each original library ID. A failed
collection source remains a retryable error rather than an empty or partial
success.

`MediaProvider.collectionMembers` preserves server ordering. A collection-member
browser loads its first page and fetches later pages as the grid needs them;
it must not fetch the entire collection before displaying its first posters.
Member scope is explicit and distinct from a native Collections library root.
Unavailable sorting and title-letter offsets must not be offered for a
server-ordered member list. Both shells distinguish loading, empty and failed
states and retain retry, navigation and scroll restoration. Server/account ownership stays attached
to every item; a collection's external catalogue ID does not make another user's
collection an interchangeable playback source.

`PlexCollectionBrowsingTests`, `MediaBrowserCollectionBrowsingTests`,
`CollectionDetailBrowsingTests`, `CollectionIdentityTests`,
`LibraryCollectionModeTests`, `AggregatedLibraryCollectionTests`, and
`RetiredCollectionShortcutTests` cover discovery, static/smart membership,
pagination, mixed member kinds, account isolation, retry/cancellation,
mode-switch races, snapshot migration and server-defined ordering.

## Edition and file selection

A named movie edition selected from an individual library card retains its
account/item identity when opening detail. A merged Home/Search representative
is not an explicit edition choice and retains automatic source recommendations.
Both use the same combined detail page and version menu; explicit menu choices
can still switch to another edition or file.

Before opening detail, iOS Home cards and context-menu navigation use
`PlaybackSourceSelection.bestDetailItem`. Applying playback ranking first would
replace the clicked edition before the shared detail policy could preserve it.
Direct-play rows still use `bestPlayItem`; merged and unlabelled detail cards
still receive normal recommendations. `PlaybackSourceSelectionTests` covers
these entry-point distinctions and physical collection/folder identity.

Provider edition labels survive single-file synthesis and persisted metadata.
Picker identities qualify the account, backing item, and intrinsic media ID;
playback receives the owning provider item and its original media ID, never a
synthetic picker ID. Remembered choices must resolve against both qualified
detail candidates and raw provider candidates without crossing owners.
Transient opening intent must not be serialized as a lasting playback choice.
Sparse refreshes preserve known edition facts only for the same source/file.

`EditionPlaybackRoutingTests`, `EditionDetailSelectionTests`,
`EditionDetailViewModelTests`, and `PlexEditionIdentityTests` cover separate
editions with multiple encodings, colliding IDs, synthetic/stale source refs,
explicit overrides, merged-card defaults, snapshot refresh, and exact Plex
playback routing. Existing same-account grouping and version preference tests
remain part of the regression selection.

## Shared custom-dialog appearance

App-owned tvOS guidance, expanded-overview, title-overview, and startup-release-note
dialogs use `PlozzDialogBackdrop` and the shared `.overlay` surface. Dark and Black
dim the underlying page by 85%; Light retains 40%. Startup release notes retain
their 72% minimum in Light and follow the stronger shared dimming in Dark/Black.
Border, solid fill, and shadow come from `ThemePalette.overlay`, including the subtle
Black-appearance hairline (13% opacity). With Gradient Backgrounds enabled, the
shared dialog style uses the theme's opaque mesh instead of the solid fill.
`plozzSheet` uses the native presentation background on iPhone/iPad and a clear
full-screen presentation with the shared card/dimmer on tvOS, avoiding the glass
sheet's refracted edge strips. Existing custom cards use `.floatingCard` to
avoid double surfaces/dimming. `plozzFullScreenCover` resets page-background
ownership when a new full-screen flow opens inside a dialog.
Native alerts and mobile sheets retain system-managed dimming; anchored playback menus are
not blocking dialogs and do not gain a screen-wide dimmer.

`DialogSurfaceTests` verifies rendered backdrop pixel values, preserves the
stronger minimum, and checks that the Black border is visible but subtle without
changing layout. It also checks gradient/solid surface parity, clipping, page
background ownership, and appearance forwarding across hosting boundaries.
`DialogPresentationHostedTests` runs in both native hosted targets and opens the
real profile actions dialog across Dark/Black/Light, gradient on/off, and normal/
reduced transparency. Edge pixels must match the shared surface, not the
contrasting presenter; retained images include the panel geometry. The suite
also covers Boolean/item bindings, native dismissal callbacks, explicit
appearance overrides, nested full-screen background ownership, TV focus, and
single-dimmer floating cards. Remote guidance tests retain scrolling and dismissal coverage.

## Common Sense Media guidance

The Ratings section keeps Common Sense Media age recommendations separate from
certification labels such as PG-13. Basic `CommonSenseMedia` data comes from the
Plex item-detail response; the full review is requested only when its tile opens,
through the fixed Discover host and global Plex GUID. It is not fetched for
every poster or copied into the external critic-score list.

The tile emphasizes age using the app's standard non-rounded typography, with no
adjacent quality fraction. The supplied Common
Sense mark retains its original colors, with a dark backing on light surfaces.
The disclosure chevron sits inline at the trailing edge of the Common Sense row,
vertically centered with its label, rather than floating in the tile's corner.
The tvOS dialog pins its age/title/summary above separate topic and reading
viewports. Its two-column grid places age beside title/branding, then aligns the
recommended-age caption with the synopsis's first baseline. Wrapped and missing
synopses must preserve that structure without overlapping the reader; touch
layouts retain their vertical stack. Only the selected topic's explanation is
visible. Review scores have
their own page and star treatment; content levels use ticks and retain real zero
versus missing values. On tvOS a clear full-screen presentation hosts one themed
panel over a dim backdrop; do not nest that panel inside a second glass sheet.
Use the shared overlay surface, including its subtle Black-appearance border,
and the theme-aware panel-header button style for Done's focused contrast. Common Sense
branding lives in the header, not a duplicate footer. iOS navigates from the
overview into individual sections.

Hero/header previews default to the Common Sense age plus up to five available review
scores. The age never consumes a review slot or replaces the official
certification. Home and details share the profile's review limit, order and
source choices but keep independent visibility switches. Verify priority after
merging scores, sparse-title fallback only for default selections, Unlimited,
and saved overrides across upgrades. Global hiding/spoiler rules still apply. Full title information
retains all ratings. Existing hero detail enrichment carries basic guidance
without fetching cloud reviews. Episode Home slides use their represented
show's guidance, while the episode play target remains unchanged.

`PlexCommonSenseMediaTests` covers movie/show summaries, absent and episode data,
full category mapping, zero versus missing scores, invalid values, global-ID
validation, and restricted versus unavailable versus failed requests.
`FamilyGuidanceServiceTests` verifies Plex Home uses the active person's cloud
credential, never the owner's fallback, and discards responses after profile,
credential, or source-access changes. Full reviews are sheet-local rather than
shared or persisted across profiles.

`FamilyGuidanceRemoteTests` exercises the real Ratings section with native tvOS
focus: Select opens the review, Menu restores the tile, failed requests can be
retried, and restricted access never renders invented category scores. Opening
long content must keep the large age and summary visible. Both pane viewports
are focus sections; while reading, only the selected menu row remains eligible
for Left return, and the rest reopen when menu focus returns. Arrow presses
scroll the native text reader, alongside its standard swipe handling; regressions
measure paragraph movement in both directions, not just focus retention. Up scrolls
while the reader is below its top edge; once at the top (including short text),
Up can move natively to Done. Down remains in the reader, while Left and Menu retain
their normal exit behavior. The full-width header is also a focus section so Up
from Overview reaches Done. Menu content stays inside its viewport, and the reader
extends into the space freed by removing the footer. Black, Dark, and Light
fixtures cover the sheet edge and readable viewport.
The native text reader must have a rectangular clipped viewport: tvOS gives
`UITextView` a 20pt corner radius by default, which cuts glyphs beneath the heading
when text uses the card's existing padding. `FamilyGuidanceReaderHostedTests`
checks pixels at both top corners, focused and unfocused across scroll offsets,
while ensuring below-viewport content remains clipped. Only the outer card keeps
rounded corners; do not fix this by changing text padding or disabling clipping.
Header regressions cover age-only data, quality-without-age, two-score defaults,
per-profile persistence, hydrated hero-cache invalidation, and touch wrapping at
large Dynamic Type sizes.
The same tile and sheet content are used by iOS; unsupported providers simply
have no guidance tile. New interface copy is localized through the app catalog;
review text and category labels are provider content.

## CI pipeline

Validate workflow edits with `actionlint .github/workflows/ci.yml` before
pushing. GitHub rejects invalid context references before creating a runner or
job log. CI configuration regressions run without simulator builds:
`python3 -m unittest discover -s tools/tests -p 'test_ci_pipeline.py'`.

### CI lanes and required check

CI first runs every deterministic preflight guard and host-side regression
suite. Successful preflight unlocks **three independent `xcode-27` runners**:
the tvOS simulator app build, the complete package test matrix, and app-hosted
focus integration. A failed preflight stops expensive work; a failure in one
build/test lane does not suppress either sibling. There is no change-scoped CI
selection, cache-hit test skipping, or parallel XCTest worker cloning.

The final **`Build and test tvOS app`** check keeps the existing required-check
name. Its `always()` job requires success from preflight and all three lanes.
Failed, cancelled, skipped, missing, or unexpected dependencies fail closed.
Push-to-main, pull-request, manual triggers, and per-ref cancellation remain
unchanged.

Each test runner selects its own tvOS simulator matching Xcode 27's SDK; no
simulator or mutable build directory crosses runners. A missing runtime fails
instead of choosing an older installed runtime. The full package matrix has a
60-minute combined build/execution deadline inside an 80-minute job budget.
Run `39888935447` spent about 23 minutes on setup and compilation, then passed
41 complete test bundles before the former 40-minute limit interrupted the
still-progressing CoreModels bundle. The longer total budget preserves the
runner's result-finalization checks and leaves outer headroom for setup,
termination, and retained diagnostic uploads. Cold Swift batch compilation has
a ten-minute no-output limit. When the built test manifest starts executing,
the silence clock resets and the three-minute test limit applies. Neither
phase gets more time on the combined shard deadline.
Hosted integration builds once with
`build-for-testing`, then runs `test-without-building`, with separate build/test
deadlines and retained build/test logs and result bundles. It uses optimized
Debug (`-O`) so the large-catalog main-thread budget measures optimized code
without losing `DEBUG` test seams or relaxing its one-second threshold. Package
logic tests retain their ordinary Debug configuration. For hosted tests, cold
compilation must not consume the test execution budget: run `38059892922` spent about 19 minutes
building before the former combined 40-minute limit killed still-progressing
tests. Run `39857697957` also exhausted a full 40-minute execution window while
still progressing through the expanded hosted suite. Both attempts of run
`41421118241` reached the 40-minute compilation deadline before tests could
start; the retry was still compiling the hosted test target. CI now allows
60 minutes for compilation and 120 minutes for hosted execution, within a
200-minute job limit including setup and evidence retention. Run `43265633256`
completed 966 of 1,131 hosted methods before the former 90-minute execution
limit interrupted a still-progressing streaming test. Its completed methods
alone consumed 88.4 minutes; the native-reopen case completed rather than
hanging. The longer suite budget does not change individual-test allowances,
test assertions, or performance thresholds. Local build and execution defaults remain 40 minutes unless
`PLOZZ_FOCUS_BUILD_TIMEOUT` or `PLOZZ_FOCUS_TEST_TIMEOUT` is set;
test failures, timeouts, and unreadable `xcresult` summaries still fail closed.
Individual hosted tests also have a ten-minute XCTest execution allowance,
with failure diagnostics enabled. This exceeds the 330-second rolling-playback
scenario while preventing one blocked AVFoundation call from consuming the
entire suite deadline without a test verdict. It does not replace the outer
build/execution deadlines or turn a timed-out test into a pass.
Each lane uploads
uniquely named diagnostics on success or failure, retained for seven days.
The simulator app build also retains its raw log without replacing a build
failure's exit status with the log writer's status.

Baseline CI run `35167378428` / job `105031390432` took 45m7s: approximately
6.3m app compilation, 22m package tests, and 14.7m hosted tests. Only about 2.8m
of the hosted stage was test execution. Parallel lanes remove the sum of those
stages from the critical path; this is not a measured new end-to-end time.
Separate runners cost more concurrent macOS capacity and still repeat some
compilation on a cold cache.

### CI cache ownership and compatibility

`.github/actions/ci-prepare` initializes storage through `tools/ci-cache.py`,
using `GITHUB_WORKSPACE` and `GITHUB_ENV` after checkout, not a job-level
`runner` expression or the machine's shared developer caches:

- `.build/ci/<lane>/DerivedData`: a separate app, package, or hosted build root.
  The cache allowlist contains only `Build`, `ModuleCache.noindex`,
  `SDKStatCaches.noindex`, and `CompilationCache.noindex`.
- `.build/ci/<lane>/SourcePackages`: that lane's private mutable checkouts and
  binary artifact extractions. It travels **only with that lane's compiled
  snapshot**, preserving dependency timestamps for incremental compilation.
- `.build/ci/<lane>/source-timestamps.json`: SHA-256, file mode, size, and
  nanosecond timestamps for that successful build's tracked source inputs.
  It travels with the same lane's compiled snapshot, never a separate cache.
- `.build/ci/swiftpm-cache/{repositories,artifacts}`: compressed SwiftPM
  repository/download caches. Every job restores its own copy. Only a
  successful app-build job seeds the remote compressed cache.

No live directory has concurrent writers across lanes; immutable Actions
snapshots are not a shared writable filesystem. Hosted host/test products
remain owned by the single `AppShell` umbrella product. App and package
products must never be copied into the hosted build root: an old independent
`CoreUI.framework` can shadow Apple's private framework and crash UIKit.
The new cache namespace deliberately starts cold rather than importing any
old DerivedData graph.

Keys include the Xcode build, selected developer/SDK paths, SDK version/build,
runner architecture and macOS build, workspace path, XcodeGen version,
`Package.swift`, and canonical `Package.resolved`. Compiled compatibility
additionally hashes `project.yml`, generated project/schemes, configuration
files, CI actions/workflow, and build runner/generator inputs. Metadata
enumeration and reads use no-follow workspace-relative descriptors; linked
configuration or generated-project inputs fail key computation. Only generated
marketing/build **version values** are normalized for the cache fingerprint;
the actual freshly generated project is never rewritten for caching, so Xcode
still rebuilds anything affected by those values. Each compiled snapshot has
an exact commit key and can fall back only within the same lane and complete
compatibility prefix. There is no broader Xcode/SDK/manifest fallback.
Source files are freshly checked out, and every build/test command executes
after restore. A checkout gives unchanged
files fresh timestamps, which can otherwise defeat restored DerivedData.
After restore, `ci-cache.py` reinstates a saved timestamp **only** when a file
is still tracked, its bytes have the same SHA-256, and its size/mode match.
Scope is limited to `Sources`, `Tests`, `App`, `TopShelf`, `Widgets`, `Config`, and the
root package/project manifests. Changed, new, deleted, untracked, or
out-of-scope files are not assigned an old timestamp. Directory/file symlinks,
hard links, absolute paths, and traversal are rejected; descriptor-relative
file operations prevent following a swapped symlink outside the workspace.
Missing or corrupt timestamp snapshots leave fresh source timestamps intact.
Only successful trusted-main cache publication records a new snapshot.
Xcode remains responsible for incremental dependency checking.

Restoring a cache is **not proof of avoiding compilation**. Retained package
checkout timestamps and content-verified source timestamps make unchanged
compiled work eligible for reuse, but Xcode may invalidate it for other
reasons. The helper reports how many tracked timestamps it restored; compare
actual compiler tasks and lane durations on real CI runs before claiming a
measured compile-time improvement. No build-free effectiveness claim is made.

Only successful `main` push/manual jobs explicitly save snapshots. Pull
requests and non-main manual runs are restore-only; they can read compatible
default-branch snapshots but do not publish them. This also relies on GitHub's
cache ref scoping: an untrusted pull-request workflow cannot write a cache
visible to trusted main. Checkout credentials are not persisted. There are no
secret inputs, signing identities, profiles, keychains, simulator state,
result bundles, or broad home-directory caches in the allowlist.

Cache misses and eviction must remain ordinary cold builds, never reasons to
skip checks or relax timeouts. Lane-private checkouts/extractions trade storage
and transfer time for reuse of compiled dependencies; three compiled snapshots
can pressure the repository's Actions cache quota. Measure cache hit rates,
restore/save time, and lane duration on real runs before expanding the
allowlist. No cleanup of local/shared caches is part of CI acceleration.

## Guards that run before the compile

Native typography tests compare against the runtime's `UIFontMetrics` behavior:
older tvOS versions keep those metrics fixed, while newer runtimes scale them.
Both paths assert the matching geometry rather than skipping older runtimes.

Both are host-side Python (the tests run inside the tvOS Simulator sandbox and
cannot read the repo tree), both are wired into `run-tests.sh`, `test-fast.sh`
and CI, and both are skippable via an env var for debugging:

| Guard | What it catches | Skip |
| --- | --- | --- |
| `tools/arch-guard.py` | forbidden module edges, layering cycles, vendor SDK leaks | `PLOZZ_SKIP_ARCH_GUARD=1` |
| `tools/test-hygiene.py` | tests XCTest will never run | `PLOZZ_SKIP_TEST_HYGIENE=1` |

`test-hygiene.py` exists because a `func testX()` declared **inside another
function** compiles cleanly, reads exactly like a real test in review, and is
never executed — XCTest only discovers methods declared as members of an
`XCTestCase`. The audit that added the guard found three such tests, all of which
pass once hoisted, i.e. three tests' worth of authoring effort that had been
buying zero coverage. Nested XCTestCase *classes* are fine and explicitly allowed
(the ObjC runtime does register them — verified against a real run log).

## Shared test doubles

SwiftPM cannot list one file in two targets, so a double needed by several suites
has to live in its own target or it gets copy-pasted. `TestSupportNetworking`
(`Tests/TestSupportNetworking`, a plain `.target`, not a test target) holds the
ones that were already duplicated:

- `RecordingHTTPClient` — was four byte-identical copies (Trakt/Simkl/AniList/MAL),
  three of which had drifted to name the wrong service in their doc comment.
- `StubURLProtocol` — was two byte-identical copies (HTTP/WebDAV).

Consumers use `@testable import TestSupportNetworking`, so nothing in it needs to
be `public`.

## SOURCE → TEST map (illustrative — computed live, do not hand-maintain)

Each `Sources/<Module>` is covered by `Tests/<Module>Tests` when that test target
exists. Modules with **no** test target (e.g. `FeatureSettings`, `TopShelfKit`,
`CrashReporting`, the metadata `*Service` shims) map to nothing directly but are
still covered transitively by `AppShellTests` and any feature that depends on them.
Run `tools/test-impact.py --list-tests` for the authoritative current list, or
`tools/test-fast.sh --dry-run <Module>` to see what a change would select.

There are currently **38 test targets** covering **4,663 tests**. The list is not
reproduced here on purpose — it went stale the moment it was written (it claimed
23 targets, and named `FeatureSearchTests`, which does not exist). Ask the tool
instead: `tools/test-impact.py --list-tests`.

## Writing tests that stay fast

The audit that produced these numbers found 56 tests (1.2% of the suite)
accounting for 70% of all execution time, and nearly all of it came from three
avoidable habits:

1. **A production delay with no seam.** `RemoteSubtitleAcquisition` polled 4×
   with a hardcoded 700ms sleep, so exercising its exhausted-poll path cost 2.5s
   of pure sleeping. The fix is an injected interval with the production value as
   the default — not a weaker assertion.
2. **A `waitUntil` that returns silently on timeout.** It converts a real
   regression into a green test that merely takes `timeout` seconds, and it
   reports the failure as some confusing downstream symptom. Every wait helper
   must `XCTFail` when its condition never holds.
3. **Sleeping instead of waiting for a signal.** `await waitUntil(timeout: 0.5)
   { false }` — "give the task time to bail" — proves nothing and costs 0.5s
   every run. Wait on an effect the code actually produces (a call counter, a
   published state), then assert what must *not* have happened.

Genuine scale guards (`…ForOneAndTenThousandRecords`, `testLargeMovieRegroup…`,
the FTP socket-timeout tests) are worth their ~1s each and should be left alone.

## Tiered policy — which command when

1. **Inner loop (every change):** `tools/test-fast.sh` — auto-detects changed
   modules and runs only the covering suite(s). Or name them explicitly:
   `tools/test-fast.sh CoreModels FeatureAuth`. Preview with `--dry-run`.
2. **Pre-integration (handing a branch off):** `tools/test-fast.sh` already expands
   foundational changes to the affected set.
3. **Ordinary main landing:** agent-selected checks based on actual risk and
   current evidence; no automatic full sweep. See "Main-gate execution and reuse."
4. **Broad regression / distribution:** full sweep when warranted by the change
   or required by the distribution lane. Existing CI schedules remain independent.

### `tools/test-fast.sh` usage
```
tools/test-fast.sh                 # diff vs merge-base with origin/main
tools/test-fast.sh --staged        # only staged changes
tools/test-fast.sh --base HEAD~3   # diff against a specific ref
tools/test-fast.sh CoreModels …    # explicit module or suite names
tools/test-fast.sh --dry-run …     # print the selection, don't run
```

## Notes / gotchas

- **`swift test` does not work on this Mac** — AetherEngine's FFmpeg binary
  xcframeworks are tvOS-only (no macOS slice), so SwiftPM resolution fails. It
  only runs in the Linux CI container. Locally, always use `tools/run-tests.sh` /
  `tools/test-fast.sh` (tvOS Simulator).
- **`export GIT_CONFIG_PARAMETERS="'safe.bareRepository=all'"`** before any
  `swift`/`xcodebuild` invocation (the scripts set it themselves).
- **Data-driven, so it survives target churn.** When the WebDAV branch adds
  `MediaTransportWebDAV(+Tests)`, `run-tests.sh`, `test-fast.sh` and
  `test-impact.py` pick it up with no edits; a change to `MediaTransportCore` then
  automatically includes `MediaTransportWebDAVTests` in its impacted set.

## Known issues to fix (do NOT mask by weakening tests)

- **`FeatureHomeTests`** was previously quarantined (a data race in the shared
  `FakeMediaProvider` test double crashed the xctest host and hung the run). Fixed
  by locking the fake's counters; it now runs by default. No assertions weakened.
- The old "flaky Plex network-probe" tests are deterministic (injected `HTTPClient`
  doubles, fake hosts); only the occasional host-launch timing race remains, which
  the runner's retry-once absorbs.
## Opt-in provider playback

Use [the provider playback test lane](provider-playback-tests.md) for actual
Jellyfin, Plex, Emby, and native Silo negotiation → authenticated stream → decoded frames/audio
→ seek/pause/resume → owned cleanup checks. It records startup timings and exact
stream formats without treating HTTP success as playback success. It requires
dedicated fixture items/accounts and explicit simulator ownership.

Normal package runs skip the live methods. The dedicated runner requires every
selected provider to execute and pass, with zero skips, and labels synthetic
contract-fixture runs separately. Silo tests its supported server-selected
conversion, not an unsupported arbitrary bitrate policy. Local shares are out
of scope. All test players are muted before playback begins.
