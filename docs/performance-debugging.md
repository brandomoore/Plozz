# Performance Debugging Playbook (tvOS + iOS/iPadOS)

A field guide for diagnosing **slowness, freezes, blank/no-artwork hangs, memory
crashes, UI jank, and focus-navigation lag** in Plozz on a real Apple TV. Written
so any agent or contributor can re-run the same process from scratch. It captures
the methodology, the on-device tooling, how to read an Instruments trace without
the GUI, and two worked case studies (a memory/CPU storm and a SwiftUI re-render
storm) that this process actually solved.

For proactive, agent-driven optimization without borrowing a physical device,
start with the [simulator performance lab](performance-lab.md). It owns automated
workloads, configuration matrices, baselines, native Home navigation sampling
(`tools/performance.py profile`) and evidence comparison. This
playbook owns attribution and physical confirmation, not a requirement to deploy
every experimental edit.

> Golden rule: **get ground truth before changing code.** tvOS performance bugs
> are almost always the opposite of what they look like. "No artwork" was never an
> artwork bug; it was JavaScriptCore garbage collection pinning every core. "The
> whole app is laggy" was a single SwiftUI view re-rendering 4×/second. Measure
> first, theorise second.

## When to use this playbook (invocation)

Reach for this document the moment anyone reports — or you observe — any of:
**"laggy", "janky", "stutters", "slow", "freezes", "hangs", "navigation lag",
"focus feels heavy", "blank/no artwork", "memory crash", "gets killed", "fan
spins", "drops frames"** — or any **live-instance count that climbs and never
falls** (the diagnostics overlay's `Players N · AVPlayer M`), which is a retain
cycle: jump straight to §10.

**Focus missing until the next remote press, or landing on the wrong control?**
Start with [tvOS focus handoffs](#tvos-focus-handoffs-searchsidebar), not a CPU trace.

Most of this playbook was written against the Apple TV, but it applies to
**iPhone and iPad too** — the July 2026 leak in §10 was iOS-only. For a physical
failure, reproduce on the affected device, measure with the watchdog and/or
`xctrace`, aggregate the trace, name the subsystem, fix the source and re-measure.
For device-free optimization, follow the simulator lab's equivalent measured
loop and reserve hardware-specific confirmation for a checkpoint. Do not change
code on a hunch before a measurement names the culprit.

There are two dominant bug **classes** in this app; identify which one you're in
early (the decision tree in §4 routes you):
1. **Resource storm** — memory climbs and/or CPU pegs across cores; often a
   background subsystem (JSC GC, decode, network fan-out). See §2, §6 (Case 1).
2. **SwiftUI re-render storm** — the *main thread* is busy with the SwiftUI
   attribute graph (`AG::Graph::*`, `Attribute.init`, `*.body.getter`) and/or
   Liquid Glass (`SDFLayer`, `GlassContainer`), memory flat, no single heavy
   binary. This is what makes navigation/focus "laggy". See §7, §8 (Case 2).

---

## Downloads rendering boundary

Mobile Downloads rows read a cached artwork index and grouped library. Storage
resolution, existence checks, and artwork writes belong to the artwork actor,
not SwiftUI `body` or synchronous row getters. Refreshing Downloads revalidates
local files so removed artwork can still be repaired without changing the media.
Fatal iOS 18 Downloads samples have included filesystem metadata lookup during
episode-row rendering; a sampled UI frame alone does not prove a decoder fault
or establish that every Downloads hang shares one cause.

The completed-episode detail push also reproduced a separate main-thread
navigation/List update loop on an iPhone XR simulator running iOS 18.0. The same
four-push interaction completed on iOS 26.2, while iOS 18.0 stayed near 99% CPU
after the first episode tap and exceeded the 120-second test allowance. No
artwork files or active transfers were needed to reproduce it.

Keep the downloaded show's destination closure scoped to `[appModel]`, not the
whole view containing `@Environment(\.dismiss)`. Capturing only the model broke
the loop with the original navigation hierarchy unchanged; moving the destination
outside the conditional subtree alone did not. The native
`DownloadsInteractionTests.testCompletedEpisodeDetailsRemainNavigableAcrossRepeatedPushes`
regression uses a synthetic connected provider and the real episode detail page,
then returns through both Back levels four times. Run it on iOS 18 as well as a
current OS; this verifies navigation, not network transfer or offline playback.

## Home row navigation on iOS 18

The Home Films heading reproduced a main-thread SwiftUI update loop on an
iPhone 11 simulator running iOS 18.0, using a synthetic Jellyfin server shelf,
enabled hero, cached artwork, and the production `PlozziOSTabShell`. The first
heading tap left Home visible and the app near 100% CPU; a process sample showed
repeated Home body and AttributeGraph updates. The same fixture in a standalone
navigation stack, even with native tabs, completed four push/Back cycles.

Keep the row-browser destination's captures limited to the app model and
resolved layout inputs, not the entire Home view and its environment. This
change alone allowed the production-shell fixture to complete all four cycles
on iOS 18. The regression is
`ContinueWatchingDetailsInteractionTests.testServerFilmsHeaderWithHeroRemainsNavigableAcrossRepeatedPushes`.
Retain the production shell when modifying it. This is simulator navigation
evidence, not a physical iPhone XR result or proof of a whole-device crash.

## Sentry diagnostics and matching symbols

Crash-reporting consent gates all uploads. Automatic UI/network breadcrumbs and
performance tracing remain disabled. Reports retain a bounded history of fixed
screen categories and typed Live TV sync stages; failures include only an
allowlisted reason and, for known system errors, a numeric code. No raw source/profile
identity, playlist URL, media title, error description or user-info dictionary is
included. Repeated sync failures are reported once per profile/operation/stage
until recovery. Expected schedule deferrals and cancellation are not failures.
Numeric SDK memory measurements and its low-memory flag survive redaction;
device names, installation IDs and arbitrary contexts do not.
The SDK's original `app.in_foreground` and `app.is_active` booleans also survive.
Missing activity evidence remains absent; it is never replaced with the state
of the process uploading a recovered crash.
The `PLZLTVSYNC` local log uses the same non-secret vocabulary.

Manual **Send to Developer** reports additionally attach the persistent,
Release-capable [Live TV source journal](live-tv-prototype.md#diagnosing-disappearing-sources).
This is separate from automatic Sentry events and the in-memory performance
snapshot below. It captures pseudonymous source/account/profile transitions and
a fresh source-storage snapshot so a disappearing source can be distinguished
from failed enrollment, suppression, changed profile scope or stale presentation.
The attachment is a typed JSON report, not a copy of Recent Activity or the
free-form playback trace. It retains category/severity history, version-preparation
request/decode evidence, playback/connection failures, codecs and timings.
Library browsing, recommendations and Continue Watching additionally retain
typed section, route, decode/paging facts and numeric errors, rather than relying
on the local free-form log. These and preparation failures use bounded local
record buffers with explicit dropped-record counts.
The `connections` section records Jellyfin/Emby address validation (each candidate,
including successful fallback), password sign-in, and Quick Connect begin/approval.
It retains at most 32 attempts for 48 hours in memory, with at most four requests
per attempt; restarting the app clears this journal. Submit after reproducing,
before restarting. Facts include scheme, explicit-port/base-prefix presence,
outcome, timings, response format/status, URL error codes, and bounded underlying
error-domain categories/numeric codes (for example POSIX connection refusal).
It never contains hosts, IPs, ports, paths, credentials, response bodies, or error
descriptions, and does not infer VPN reachability from a VPN product name.
Cancelled attempts and background reachability polling are excluded. There is
no extra request, changed timeout, certificate exception, or automatic upload.
Source/account/profile/attempt references are remapped within each report,
including relationships between journals; stable local hashes and UUIDs do not
leave the device. Record times are relative ages. The optional written message
is submitted separately as written, so feedback is not guaranteed anonymous.

Search has a separate consent-scoped, in-memory journal in the manual attachment's
`search` section. It retains 32 completed source attempts and up to 32 active ones;
ordinary Home/network traffic cannot displace them. Outcomes distinguish results,
empty, failure, cancellation and still-running work per provider, correlated with
report-local search aliases. Request/page totals accompany bounded tails (eight
each); decoding, HTTP and transport failures retain four each. Silo also reports
numeric library filtering and cursor progression, not names, IDs, query text or
cursor values. Missing library metrics on other providers mean uninstrumented,
not zero. Enable Share Crash Reports before reproducing, then submit without
restarting: opt-out/relaunch clears the journal and late completions from a prior
consent session are discarded. Completed records also expire after 48 hours.
This evidence narrows client/server failures but cannot diagnose server indexing
internals or prove that a successful empty response is correct.

Opted-in reports also carry a bounded, in-memory performance snapshot. It records
coarse operation/provider categories, elapsed time, start-thread identity,
overlapping work, and available item/row/credit/account/request/byte counts.
Home fetching, merging and state publication are distinguished from HTTP
transport/JSON decoding, share scans, playlist imports, guide batches and
automatic-channel work and search counts/timing (never search text). Active operations remain visible if a hang prevents
their completion. Slow completed operations are retained separately from recent
work so a burst of fast requests cannot immediately erase them.
Terminal outcomes include failures in requested individual Home rows and earlier
guide batches, even when global feeds or later batches succeed. These outcomes
do not replace the existing per-row or per-window UI status.
The `performance_operations` context holds at most 32 active operations, 16
recent fast completions and 16 slow completions (at least 250 ms), plus bounded
drop/overlap counters. Home's optional credit count is omitted above 2,048 media
entries; item/row counts remain available without walking the larger metadata feed.
Four of the existing active slots are reserved for Home load, merge and publication
timings. These operations also have independent 16-fast/16-slow histories
(`homeRecent`, `homeSlow`, `homeDropped`), so HTTP/decode traffic cannot erase them.
This only changes diagnostic admission, not request concurrency. Drop counters
combine rejected diagnostic admission and overwritten history, not concurrent
requests or failed app work.

On Debug/TestFlight mobile builds, visible, active Home additionally samples
main-actor wake-up delay at a 100 ms cadence while reporting consent is enabled.
It retains up to 60 approximately one-second windows (`homeUI`, `homeUIDropped`),
including a final partial window, independently of operation history. Each window
contains sample counts, the worst scheduling overshoot, overshoots of at least
50 ms, sampled scrolling/loading counts, content-height change count and largest
absolute change (rounded up to points), and sampled peak active share scans/listings.
Initial document height is not a change. The observer never moves the scroll
offset, measures individual rows, requests data, or publishes observable UI state.
It stops when Home is covered, replaced or removed, the scene becomes inactive,
or reporting is disabled. A replaced owner or consent generation cannot append
late measurements. Off-screen time is not measured as a scheduling stall.
App Store builds do not run this extra sampler.

`PLZSTALL=1` is the separate one-off console probe: both app entry points arm a
100 ms main-actor wake-up check that emits `PLZBOOT STALL <ms>ms screen=<context>`
for overshoots of at least 150 ms. It is a scheduling-delay signal, not presented
FPS or a hitch count, and costs nothing unless the variable is set. Use it with
`devicectl device process launch --console` when a navigation report needs a
real stall measurement rather than a screenshot guess.

The operation recorder itself adds no polling task. The scoped mobile observer
uses cancellable sleeps; neither adds automatic tracing, file logging, or extra
Sentry events. Serialization happens only when an existing report is captured.
The event timestamp must fall within the current reporting-consent session.
Native crashes or watchdog reports recovered on a later launch do not receive
that launch's operation timeline; their in-memory pre-crash timeline is unavailable.
Fatal reports omit this context even when the SDK falls back to a current timestamp.
Missing or future timestamps also omit this context without dropping the report.
Wall-clock boundaries used for this check remain local and are not serialized.
Opting out clears the buffer and invalidates old spans, including across a later
opt-in, and clears the Home windows. The final scrub accepts only the typed schema and bounded numeric values;
URLs, request paths, server/profile names, credentials, media identities/titles,
and response bodies are never part of the snapshot.

Elapsed time is not CPU time: a request can be waiting on a server, and a task
that starts on the main thread can suspend without blocking it. Streaming
playlist import includes overlapping transport, parsing and staging; it is not
an isolated parser or socket benchmark. Correlate active operations and slow
records with the hang stack and screen history rather than assigning the whole
hang to the last operation. Missing records can reflect disabled reporting or
the bounded buffer; inspect its drop/retention counters before drawing conclusions.
The Home observer's scheduling overshoot is not presented-frame timing or an
exact blocked-main-thread duration; executor scheduling and system contention
can also delay it. Its 100 ms samples can miss short interactions or background
activity between samples. Height changes can reflect legitimate structural
changes, including confirmed-empty rows, newly discovered inventory and Auto
collection-cover shapes. Correlation is evidence to investigate, not attribution.

Playlist import limit warnings contain only a closed limit category and numeric
observed/maximum counts. Header size, received bytes, parser input, header-line
size and entry count are distinguishable without uploading an address, channel
name, credential, error description or playlist content. Reporting is gated by
crash-reporting consent and limited to one warning per category per reporter
lifecycle. These measurements diagnose an unavailable input; a screenshot of the
generic import error alone cannot establish which limit was reached.

Automatic IPTV setup reports are available on recognized **TestFlight installs**,
including hotfixes, and local Debug builds, never on an App Store install of the
same binary. See [install channel detection](release-versioning.md). There is no
build-number allowlist or automatic build-based expiry; retire the investigation
explicitly once the setup issues are resolved. This is not a remote configuration
switch. They reuse Share Crash Reports (including explicit opt-outs), not the
manual Send Diagnostics action. A handled add/reconnect failure produces a warning with
`report.kind:iptv-setup`; a crash or button press is not required.

Playback failures use the same Debug/TestFlight and Share Crash Reports gate,
with `report.kind:playback-failure`. The IPTV proxy records the upstream HTTP
status and MIME category before converting a failed request to a gateway
response; the live engine records typed error kinds and numeric domain/code
evidence. Reports distinguish response, body, manifest, load, playback and
audio-session failures. Unknown format information stays unknown. URL/header
values, media names, provider addresses and error descriptions are never included.
Each playback attempt emits at most one failure; the reporter accepts at most
10 distinct playback reports per enabled lifecycle, separately from setup
reports. Success, cancellation and downstream client disconnects do not report
proxy failures. Opting out invalidates retained attempts even if reporting is
later re-enabled. These reports diagnose playback separately from catalogue
imports; they do not establish that two users have the same underlying failure.

Local **Details** are separate from automatic reporting. Failed IPTV sign-in/import
forms and terminal Live TV playback errors retain a small in-memory support report
even without crash-reporting consent, including in App Store builds. Error **Details**
on Apple TV, iPhone and iPad show a user-facing explanation when available and
offer the Settings diagnostic submission form, including for Home sections and
library refresh failures. **Send Diagnostics** reveals the form. **Send**
requires a nonblank message and diagnostic-sharing consent. Opening Details or
enabling sharing does not submit anything. Explicit submission adds the selected
error's allowlisted support fields to the usual technical attachment; the message
is sent separately as linked feedback. The sheet does not display or offer to
share the raw fields. Ask for the report code in a separate bug report.
The report excludes addresses, headers, credentials, account/channel names and
arbitrary error descriptions. Unknown causes remain unknown rather than implying
a subscription, regional restriction or unsupported codec.

The live decoder wrapper forwards evidence only while it owns a source. The
player captures that evidence before stopping on failure or end-of-stream and
passes the typed report through the guide and multiview callbacks. An end without
underlying evidence does not invent an engine cause. Prepared-stream identity still rejects
late failures from replaced channels. Only terminal upstream refusals are retained
as delivery failures; a recoverable 404 or 503 must not poison native fallback.
Starting another setup attempt clears its preceding local report. Local capture
does not enable uploads, bypass telemetry budgets or replay into later consent
generations, and introduces no probes, rescans or background polling. Failed
server enrollment stays visible on the empty setup screen with an explicit retry.

For live HLS, the proxy retains the root playlist's successfully resolved delivery
URL for subsequent refreshes and HEAD probes. Reopening a provider's original
entrypoint can create a different session and change segment URLs at the same
media sequence, even when the proxy's local URL encoding is deterministic.
Redirected delivery URLs remain private, and account headers are scoped against
the actual request origin on every refresh. A 401, 403, 404, or 410 from a retained
redirect triggers one renewal through the original entrypoint; an actual refusal
there remains terminal. Other failures do not trigger a renewal loop. This state
is playback-session-local, does not alter raw transport streams or on-demand
requests, and is discarded when the proxy stops.

Only explicit URL, file, and Xtream account setup and legacy source check/save
attempts establish the task-local context. Ordinary catalogue refresh, guide
polling, playback, and browsing do not. Each attempt emits at most 16 stage
breadcrumbs and one terminal breadcrumb. Only failed outcomes create issues:
success and cancellation do not. A reporter lifecycle accepts at most 20 attempts
and 10 distinct failure summaries, deduplicated by source/authentication kind, entry point,
stage, reason, HTTP status, and network code. These are bounded samples, not
population-wide success/failure rates.

The closed payload contains source/authentication categories, add/edit entry
point, phase, outcome, elapsed/phase milliseconds, available entry/skip counts,
the most recently measured playlist input size, request count, final HTTP status,
coarse response MIME category, and an allowlisted reason/numeric network code.
Unavailable measurements stay absent. It never contains URLs, hostnames, account
or profile IDs, filenames, header names/values, credentials, channel names, bodies,
or arbitrary error descriptions. Counters are recorded at parser/library
completion, never per channel; no extra requests, timers, disk logs, or tracing
are added. Restarting reporting invalidates old attempts instead of replaying
them. The final Sentry scrub revalidates every field and preserves only coarse
app/OS/hardware/screen tags and the existing numeric memory evidence.

Live TV sync size guards also emit a `plozz.live_tv_sync_limit` breadcrumb with
only a closed limit name and the already-measured `observed`/`maximum` counts.
These distinguish schedule/item counts, encoded snapshot/record/export bytes,
and journal/input/storage limits without attaching identifiers or content.
They run only on the existing failure branches: no additional serialization,
catalogue scans, I/O, timers or per-record notifications occur on successful syncs.
The reporter adds at most one breadcrumb per limit per minute to its existing
100-breadcrumb buffer, and never creates a separate issue for the measurement.
Normal reporting consent still applies; unknown sizes and non-integer values
are omitted. Existing errors, safety limits and all-or-nothing publication are
unchanged. Look at the breadcrumb chronology alongside the sync stage; do not
attribute an older size measurement to an unrelated failure.

Missing breadcrumbs in a shared issue or formatted summary are not proof that
the original event contained none. Check the event and its debug images: an app
image with `debug_status: missing` specifically means Sentry lacks its matching
symbols. An unknown framework source location alone does not establish that.

Before distribution, configure `SENTRY_AUTH_TOKEN`, `SENTRY_ORG` and
`SENTRY_PROJECT` in the private Plozz env file (or CI environment), and install
`sentry-cli`. The `beta` and `release` lanes validate both IPAs, then upload each
archive's UUID-matched app/extension dSYMs and wait for Sentry processing before
uploading either platform to Apple. Source bundles are explicitly excluded.
The uploader verifies every archive debug UUID, including dependencies, through
the configured project's symbol API. This accepts already-processed symbols
without relying on `sentry-cli --require-all`, which can reject existing uploads.
Missing debug information, API failures and redirects still block distribution;
the token must allow reading the project's debug files as well as uploading them.
Local builds/archives do not need Sentry upload credentials.

For an existing retained archive, use
`python3 tools/upload-sentry-symbols.py /path/to/Plozz-tvOS.xcarchive`.
The UUID must match the event's exact binary; rebuilding the same Git commit does
not recreate its symbols. Missing historical breadcrumbs cannot be recovered by
uploading symbols. Symbolication improves attribution, not proof of a hang's cause.

Portable iCloud Keychain publication runs on a dedicated serial utility queue,
including local credential reads and encoding. Unchanged values are not rewritten.
Sign-out and purge use the same queue, invalidate older publications, and hide
pending removals from auto-connect. Turning sync off cancels queued publication;
an already executing Security call cannot be interrupted.

Library-channel playback keeps display eligibility separate from durable
authorization. Focus, title and status getters use only the current in-memory
profile/account/source state. The runtime supplies a separate asynchronous
validator for initial load, provider/decoder/seek completion, resume, periodic
reconciliation and history commits; its definition-store read runs off the main
thread. A slow periodic check is coalesced, not queued again on every UI tick.
Storage errors deny access rather than reuse a cached grant. Generation checks
discard superseded results, and an I/O-free, namespace-scoped store revision
fences cross-instance writes while a read is suspended. Candidate IDs and
rendered titles must never be treated as permission to execute playback.
After decoder loading, pause intent is restored before durable validation
suspends, so a paused start or foreground reload cannot autoplay during the read.

IPTV catalogue teardown can reach SQLite WAL checkpoint writes even without an
explicit save. If the final provider reference is released on the main thread,
the catalogue transfers its connection and cached statements to a serial utility
queue for finalization and close. Non-main-thread teardown remains synchronous.
Opening a connection installs the existing busy timeout before WAL/schema
pragmas, so an immediate reopen tolerates a previous connection's checkpoint.
Committed imports are unchanged, and closing still rolls back unfinished work;
do not disable journaling or skip closing to avoid a teardown hang.

For `RUNNINGBOARD / 0xdead10cc`, inspect file-lock lifetime rather than the idle
event-loop frame. An idle WAL connection can retain a main-file SHARED lock even
when `sqlite3_get_autocommit` is true, `sqlite3_txn_state` is `SQLITE_TXN_NONE`,
every statement is reset, and another connection can checkpoint the WAL.
`StorageSuspensionTests` probes exclusive access before and after the real
connections close; a checkpoint-only test does not establish suspension safety.

The iOS scene lifecycle includes `ApplicationStorageLifecycle` in its existing
finite suspension lease. IPTV clients, indexed Live TV caches and generated
channel snapshot stores register before opening SQLite, fence inactive access,
and close on their owning actors without waiting for network cancellation.
Running guide parsing and SQLite bulk work also observe the admission fence;
queued actor cleanup alone cannot interrupt an import that already holds a
transaction. Cancellation rolls back before close, even if the suspension task
has been cancelled. Interrupted IPTV staging is removed or closed before the next
import, including rapid background/foreground transitions.
Foreground access lazily reopens committed data; stale import identities cannot
publish or discard a newer staging table. Connection-local change counters are
invalidated on reopen. In-memory snapshot fixtures keep their data because they
have no file locks. This complements the existing share/artwork/download
lifecycle; it does not identify which store owned every historical Apple crash.
Confirm recurrence separately on the affected Mac runtime and distributed build.

Xtream catalogue entries require a usable source ID, but a missing or empty
display name does not invalidate an otherwise addressable entry. Such entries
keep their native ID for both playback routing and fallback display, matching
the existing episode-title fallback. Import logs report only the aggregate
unnamed-entry count, never the source IDs or payload. Invalid identities,
malformed JSON and truncated responses still roll back the entire replacement;
unnamed entries are retained, not skipped.

`IPTVPerformanceProbeTests.testOptInXtreamImportAndLibraryDiscovery` exercises
real catalogue bytes through a separately owned loopback relay and dummy
credentials. Its ignored `.build/iptv-xtream-performance-source.json` control
file is an array of `{ "source": 1, "url": "http://127.0.0.1:PORT/CAPABILITY",
"counts": { "live": 0, "movies": 0, "series": 0 } }` entries with expected
unique source-ID counts. The probe checks all three catalogues, seven setup
requests, sub-two-second cached discovery and decoding every persisted record
after reopening. Without that control file it skips; ordinary tests never
contact trial providers. Keep credentials and original response bodies out of
the control file and Git, and report upstream transfer time separately from
local replay/import time. Simulator measurements are not physical-device
performance evidence.

iOS detail-hero layout alternatives share one resolved action set per body
evaluation. Do not call the action coordinator again from each derived button,
overflow-menu, or `ViewThatFits` candidate: even an empty download registry used
to trigger repeated provider-identity normalization. Empty download lookups still
observe index membership, so the first download appears without a forced reload.
Nonempty lookups retain version/account matching and per-record progress updates.

The pinned SMB fork validates Direct TCP frame boundaries, decrypted SMB2 header
sizes, compound offsets, and the fields consumed by the error decoder before
unchecked reads. Invalid envelopes close the connection and return
`ConnectionError.invalidResponse`; incomplete transport frames return
`ConnectionError.disconnected`. Pending replies use the same buffered framing
path, and a compound response is returned only once. This guards the receive
envelope, not every command-specific payload decoder.

Live TV portable journal commits keep consent checks and authoritative local-store
changes on the main actor, then await atomic file writes on a worker. The journal
revision is fenced until completion, and observation receipts are written after
their records. Cloud capture and acknowledgements cannot report success before
that commit. Failures invalidate preparation and preserve the caller's fallback;
unchanged observations do not trigger another disk flush. Do not fix `fsync`
hangs by removing atomic writes or returning before persistence finishes.

## 0. Match the evidence to the claim

- Simulator workloads can expose repeated computation, I/O, invalidation and
  lifetime defects without using a physical device. Use them for the automated
  inner loop; count actual work and compare controlled measurements.
- CPU, GPU, memory pressure, scheduling and H.264/HEVC decoders differ on
  hardware. Confirm a hardware-specific claim on the affected physical
  platform. A simulator improvement is not proof of Apple TV frame pacing.
- The device is shared and is a hard lock: **one install at a time**. Compiling is
  free; installing replaces the app, so two deploys clobber each other. Only the
  agent who "holds" the device deploys.
- Device total RAM is ~4.16 GB but apps are jetsam-killed long before that. Treat
  **~1 GB resident as the danger zone**; sustained climbing memory = a leak/storm.

Device identifiers (this machine):
- `devicectl` ID (install/launch/copy files): `DE913871-CC2D-5F75-B4F2-0D6F44AA30DE`
- `xctrace`/Instruments UDID (different namespace!): `00008110-001C25343E61401E`

---

## 1. Build, deploy, launch

```bash
cd <worktree>
export GIT_CONFIG_PARAMETERS="'safe.bareRepository=all'"
tools/deploy-tv.sh --build-only
# Only when deployment is authorized:
tools/deploy-tv.sh
```

Notes:
- Device deployment wrappers use optimized Debug builds by default. Use
  `--unoptimized` explicitly for debugger work, not performance acceptance.
  Keep the configuration and optimization level in every comparison record:
  an unoptimized byte-by-byte metadata scan can starve the media producer even
  when the same source and features play smoothly with optimization enabled.
- Use `tools/generate-project.sh` when adding/removing files; never bare XcodeGen,
  which skips version baking. The deploy script generates a missing project.
- `swift build` does **not** work (AetherEngine's FFmpeg xcframeworks are
  tvOS-only). Build through Xcode for the tvOS destination.
- Always do a fresh device build immediately before install so you never ship a
  stale bundle.

---

## 2. On-device instrumentation (temporary, by design)

### Server-issued transcode stop or post-start playback freeze

An ffmpeg `[q] command received` proves a stop command reached the encoder, not
who requested it. Correlate the server request/session log with `PLZXHAND session`
events in the persistent playback journal. `REPORT_BEGIN/ACK/FAILED` bracket
playback reporting; `ENCODING_STOP_BEGIN/ACK/FAILED` bracket encoding deletion.
`STOP_INTENT`, `RELEASE_INTENT`, `RELEASE_JOIN`, and `RESTART` identify the local
owner/call path, including orphaned prefetch and rendition replacement. A
`resume-convergence-fallback` report is the older-Jellyfin session-less resume
write, not a user stop. Emby resume writes use the documented
[`POST /Users/{UserId}/Items/{ItemId}/UserData`](https://dev.emby.media/reference/RestAPI/PlaystateService/postUsersByUseridItemsByItemidUserdata.html);
the Jellyfin `/UserItems/{ItemId}/UserData` route is not interchangeable.
`RESUME_WRITE_BEGIN/ACK/FAILED` records that operation. Emby failures, including
404, propagate to the durable watch outbox for retry instead of issuing
`/Sessions/Playing/Stopped`.

The ordinary checkpoint interval is 60 seconds after the start report; app
backgrounding can also request a checkpoint. The reconciler defers the exact
live `(accountID, itemID)`, not all writes to that server. Older queued writes
and writes for another item therefore need a truly session-less provider API.
This is a contract hazard, not proof that a particular observed encoder quit
came from a checkpoint.

Server, device, item and play-session correlation fields are the first eight
bytes of SHA-256 in hexadecimal; match them to server-side IDs without copying
credentials or authenticated URLs into diagnostics. Native `LIFECYCLE` events
retain item-status, time-control, stall and error evidence after `readyToPlay`.
These observers only collect evidence; they never stop or retry playback.
Absence of the older `streaming RELEASE_ACK` message alone cannot rule out a
playback-stop report. Server logs are still needed to establish the origin of
an encoder stop and whether a session-scoped request affected another session.

### Temporary measurement scaffolding

While chasing a perf bug it is worth adding a **temporary** file-logger that
writes to the app container so you can pull it over USB/Wi-Fi with `devicectl`.
Any such scaffold **must be stripped before merging to `main`** — it is a
diagnostic aid, not a feature. Keep only the real fixes it helped you find.

What such a logger should provide:
- Timestamped event marks (e.g. `LOAD exit`, `ENRICH start`).
- A crash/signal handler so a jetsam/crash leaves a trail.
- A watchdog + vitals sampler (see below) — the heavy hitter.

### Keep physical UI automation out of the measurement

`xcodebuild -collect-test-diagnostics never` does **not** disable XCTest's
automatic screen recording. The physical Home rows scheme uses
`captureScreenshotsAutomatically: false` and
`preferredScreenCaptureFormat: screenshots`; its driver verifies generated
`SystemAttachmentLifetime=keepNever` and `PreferredScreenCaptureFormat=screenshots`
before running. Leave ordinary UI-test evidence settings unchanged.

Attach to the existing app rather than reinstalling or terminating it. Verify
the same process ID before and after runner setup, which may temporarily
foreground the system launcher. Restore that existing app after runner teardown.
Require actual focused media cards before directional input; repeated library
headings alone do not identify a unique row.

Bracket accessibility snapshots separately from input. Remote-call duration
includes XCTest overhead: a three-second hold can take roughly eight seconds
to return. The idle tail must not be presented as sustained paging performance.
Passing focus assertions proves navigation coverage, not smooth frame pacing.

The opt-in `PlozzPhysicalHomeRowsTests` scheme builds only an unbound remote
runner. It must not install or restart the app under measurement:

```sh
export PLOZZ_HOME_DEVICE_ID='<physical Apple TV UDID>'
bash tools/run-physical-home-rows-first.sh --build-runner
PLOZZ_HOME_ROWS_FIRST="$PLOZZ_HOME_DEVICE_ID" \
PLOZZ_HOME_RELEASE_APP_INSTALLED=1 \
PLOZZ_HOME_START_ROW='Continue Watching' \
PLOZZ_HOME_REPEATS=3 \
bash tools/run-physical-home-rows-first.sh --run-horizontal-only
```

Confirm the current Release app process and populated Home content, then post the
unique `warm-ready` notification printed by the runner within 30 seconds. Each repeat
prints its own notification; do not relaunch or reactivate between repeats.
`--run-vertical-only` checks two vertical moves in each direction across available
neighboring rows. `--run-hero-off` combines horizontal and vertical work. The
runner never changes the hero setting; use these hero-off workloads only when
the hero is already disabled.
Omit `PLOZZ_HOME_START_ROW` to measure the current populated row. Section titles
must match the app's effective language.

`--run-vertical-roundtrip` follows the observed Home layout with the hero either
enabled or disabled. It visits up to sixteen identified media rows, then returns
through those rows to the starting position. Set `PLOZZ_HOME_REQUIRE_HERO=1` and
`PLOZZ_HOME_CW_PAGING=1` for the primary Hero, Continue Watching paging, lower-row,
and return tour. Repeated headings are disambiguated using adjacent rows and card
identities, not the heading alone. `--observe-home` captures accessibility evidence
without sending directional input. These modes prove functional coverage only.

`--run-pinned-navigation` exercises the existing Movies library without selecting
another destination or changing settings. `PLOZZ_PINNED_LIBRARY_LABEL` overrides
the expected selected library's localized title. Confirm the current process on
Recommended with the pinned sidebar closed and a header control focused before
posting `warm-ready`. Up to three observed preparatory Left presses position focus
on Recommended. Six Left/Right pairs then verify the selected library row on every
open and Recommended on every close, with the content mode unchanged. Failure
stops input and preserves the final hierarchy, screenshot, and input timeline;
there is no relaunch or recovery navigation. Checking only a burst's final state
can mistake movement between Recommended and Browse for sidebar roundtrips.
This checked workload is not rapid-reversal, cold-first-open, or hitch-free evidence.

For a cold **Hero → Continue Watching** case, start the unbound runner before
the externally controlled app launch and retain the new PID and launch timestamp.
Use `PLOZZ_HOME_FIRST_DOWN_ONLY=1` with `--run-vertical-roundtrip` and one
repetition. This requires the hero to already hold focus, disables sidebar
recovery, and sends no preparatory navigation. `PLOZZ_HOME_HERO_WARM_PAIRS=1..6`
can follow that first Down with explicitly warm Hero/CW pairs; those repetitions
are not cold evidence. An asleep-device launch rejection is a blocked run, not
an app crash, and must not trigger an unapproved wake or a replacement launch.

Direct calls to `XCTMetric`'s lifecycle callbacks do not replace XCTest's
measurement setup. On Xcode 27, a built-in hitch metric asserted `_startDate`
when asked to report a manually collected interval. That experiment was removed;
the old `PLOZZ_HOME_HERO_ONE_SHOT` flag now fails before starting a runner.
Use external profiling for the first cold transition, not discarded warm-up
samples or empty direct-callback results.

Artifacts include the original app log, test result, actual focus/input timeline,
and, when diagnostics are available, `frame-window-summary.json`. Callback-only
hero-off workloads require contemporaneous diagnostic samples; native hitch
measurements remain valid without them and explicitly record their absence.
An unavailable row, changed app process, or disconnected test runner is incomplete
coverage, not a passing performance result. Installing a different build during
a run invalidates the comparison.

### Presented-frame hitch measurements

On tvOS 26 or newer, the physical runner can collect `XCTHitchMetric(application:)`:
`--measure-right` / `--measure-left` measure a three-second directional hold;
`--measure-down` / `--measure-up` measure one transition to an already observed,
unambiguous neighboring row. Each workload returns three samples after XCTest's
warm-up iteration. Manual measurement boundaries exclude accessibility snapshots
and the reverse input used to reset the starting position.

Use `PLOZZ_HOME_ALLOW_HERO=1` for row measurements while leaving the hero enabled.
`PLOZZ_HOME_START_ROW` preparation follows verified adjacent rows outside the
measurement. `--measure-hero-down` / `--measure-hero-up` measure the transition
between the actual hero and Continue Watching. Neither the retained samples nor
a warm functional tour prove immediate-startup performance: record the first
input's time relative to a separately verified new app process and distinguish
that first traversal from the warmed repetitions.

`--measure-vertical-burst` is a different, **warm media-row** workload. It
pre-verifies adjacent rows, then sends six Down/Up pairs per measurement without
accessibility checks between presses. Log the actual cadence and verify the
ending destination. A Continue Watching/Watchlist or Watchlist/Recently Added
burst is not a substitute for the cold Hero/Continue Watching case.

`--measure-multirow-up` first verifies four populated rows below Continue Watching
and their return path. Each sample then measures four consecutive Up presses from
the deepest verified row, followed by 0.6 seconds for the final arrival to settle.
Downward preparation and accessibility checks are outside the measurement.
This exercises accumulated upward motion into the shorter row, unlike alternating
between the top two rows. Actual remote-call timestamps remain authoritative;
XCTest's press cadence is not the same as a fast physical remote gesture.

For Showcase on the installed app, use `--measure-showcase` with
`PLOZZ_SHOWCASE_INSTALLED` equal to the hardware UDID, in addition to the
existing-app confirmations above. With no route it measures five Up presses
after preflighting six shelves. `PLOZZ_SHOWCASE_ROUTE=260:DDDDDRRLLUUUUU:6:groups`
measures six mixed bursts with a gap after every three inputs. Compare the
same shelf fingerprint, launch age, actual cadence, CPU load and thermal state.
For a matched replay of a mixed route, pass `PLOZZ_SHOWCASE_OFFSETS_MS` as
a JSON array of the baseline's `SHOWCASE sample` time arrays, including
the warmup first. Each array starts at zero and has one increasing millisecond
offset per press, up to 30 seconds. Keep the route and sample count unchanged.
These are deadlines, not delivery guarantees: compare the actual logged offsets
on both builds. A slower `XCUIRemote.press` can overrun a deadline.

For first traversal, start an optimized Debug app with `--measure-showcase-input`
on the featured hero. `PLOZZ_SHOWCASE_ROUTE=first-burst` sends Down into the
shelves, then five Down and five Up without intervening accessibility queries.
For `first-ready`, start the unbound runner with Plozz offscreen. After
`SHOWCASE waiting for foreground`, launch the verified build externally with
`--measure-showcase-input`. The runner waits for the focused hero, then sends
the same burst. Compare the first command with the actual hero focus time:
the initial accessibility query can still lag focus on a busy device.
`first-hold` uses the same launch, then holds Down and Up for 2.5 seconds
each. Check the ordered focus trail and visible progress in both directions.
Each `SHOWCASE shelves` pair records the usable and attached row bitmasks
at press receipt (bit zero is the first row, up to 16 rows). A mounted
loading slot is not necessarily a destination. Report incomplete routes
separately, never as zero-latency samples.
`first-resume` adds a one-second pause before Up to exercise the point when
background refreshes can resume. `first-pass` instead inspects the initial
handoff before traversing. `read` retrieves an existing manual recording.
Compare command time, the press timestamp, app receipt, focus, commit and
first observed presentation movement separately. The first Down moves the
stage, later presses move the shelf viewport. These diagnostics are not
`XCTHitchMetric` samples or a measurement of physical display latency.

`poster-menu` is a separate functional check for an English Home with a
second-row portrait poster offering watch-state and Watchlist actions.
It opens and dismisses the menu without selecting an action, checks that
focus returns to the same card, then moves back to the first shelf.

The driver exports `native-metrics.json` from the result bundle and requires
finite native hitch measurements, not just successful focus assertions. Keep the
reported duration, count, and time-ratio units. A passing XCTest run means the
measurements were collected; it does not establish acceptable performance.
Display-link callback gaps are a separate diagnostic, not presented-frame hitches.

`PLOZZ_HOME_METRIC_IDLE_CONTROL=1` with a horizontal metric mode measures three
seconds of idle time, then performs the directional input after measurement stops.
This checks that input/reset overhead is not leaking into the measured interval.
One physical control returned hitch counts `[0, 0, 1]`, versus more than twenty
per sample during the actual paging workload. Do not compare that idle control
with a scrolling result as if it were an optimization.

The isolated `PlozzFocusHost` supports `--production-home-fixture`,
`--hero-disabled-home`, and `--home-performance-fixture` (long rows).
Optional `--pinned-home`, `--distinct-home-artwork`, `--complex-home-artwork`,
and `--home-menu-control` add one workload dimension at a time without touching
the real app's accounts or settings. Select it explicitly with
`PLOZZ_HOME_APP_BUNDLE_ID=com.thatcube.Plozz.FocusHost`; the default remains Plozz.
Synthetic assets and a small number of rows are not a substitute for real Home.

For gradient-background comparisons, `ShowcaseNavigationTests` accepts
`TEST_RUNNER_PLOZZ_GRADIENT_COMPARISON=1` and
`TEST_RUNNER_PLOZZ_GRADIENT_DISABLED=1` (baseline) or `0` (enabled).
Run horizontal and vertical Showcase workloads plus
`testCarouselHeroGradientNavigationHitches`: the latter verifies actual classic
hero slide changes, not just movement among its action buttons. The fixture uses
distinct, coloured cached artwork per title. Both arms keep the same Black theme,
data and input sequence. Retain native metric arrays and authoritative results;
a testmanagerd disconnect is incomplete even when it prints partial metrics.
These compare rendering, palette work and native navigation, not real-server
latency or the user's artwork variety. Verify both layouts with real libraries
before treating fixture results as end-to-end performance acceptance.

**Calibrate a new metric target before trusting zero hitches.** The fixture's
`--home-hitch-positive-control` injects bounded 120 ms main-thread stalls. Run
that case with `PLOZZ_HOME_EXPECT_HITCHES=1` so the driver rejects all-zero results.
On the tested Xcode 27/tvOS 27 setup, hitch collection returned zero despite
confirmed stalls when the executable was named `PlozzFocusHost` but the bundle
suffix was `FocusHost`. The target now uses executable `FocusHost`, with the
hosted-test loader path updated to match. The positive control then detected
the stalls. Results from the earlier mismatched target are invalid.

`--sweep-down` / `--sweep-up` visit up to four populated rows per repetition,
paging both ways and checking each vertical transition. Up to three repetitions
continue from the reached position without relaunching. Use
`PLOZZ_HOME_SWEEP_STOP_ROW` for an explicit endpoint; identical library headings
are distinguished by their actual cards. Record partial coverage when a later
row is unavailable, even if all preceding rows passed.

A native horizontal collection experiment reduced a same-build Continue Watching
comparison's mean hitch-time ratio from 36.062 to 23.778 ms/s, but still showed
hitches. A later physical startup exposed reentrant collection-cell recycling
during a focus update. The experiment and its focus bridge were removed; a
performance improvement does not excuse a failed lifecycle gate. An additional
observable-hosting-state experiment also failed to improve the measurements and
was removed.

#### Actual library poster comparisons

`NativeLibraryPosterRemoteTests` targets the already-running, optimized Plozz
application through the unbound `PlozzPhysicalHomeRowsTests` runner. The external
driver must verify the installed build and unchanged PID before and after XCTest;
the runner must not install or launch the app. Its physical target, matching
target confirmation, optimized-app confirmation and renderer arm are explicit
`TEST_RUNNER_PLOZZ_LIBRARY_*` environment values, not inferred defaults.

Use an actual populated TV Shows Browse grid with **All** watch states and
**Name** sorting, including visible episode counts and progress. Unwatched-only
Movies and a synthetic poster grid do not exercise the same overlay workload.
Record the nineteen focused titles during calibration, then require that same
eighteen-row path for every arm (`PLOZZ_LIBRARY_EXPECTED_PATH`). Keep the existing
profile and all its servers enabled. Calibration warms that route; these are
matched return-traversal measurements, not cold-first-open evidence.

Launch the **app** with `PLOZZ_LIBRARY_TRAVERSAL_RECORDING=1`. This enables a
controller-local, 512-event native-focus journal and a nonfocusable diagnostic
accessibility element. The focus callback only records indices, metadata readiness
and uptime. The runner reads/encodes snapshots outside measurement, then validates
events inside each measured interval. Missing history, overflow, changed grid,
unloaded destinations, excursions and incomplete traversals invalidate a window.

Run `testControlledAIdle`, `testControlledBTraversal`, `testControlledCRapidTraversal` and
`testControlledDHeldTraversal` together, in that order, in one runner and app process. Each phase has one XCTest warm-up and three
recorded observations around a 24-second input loop. Scrolling sends six Down followed by six Up, one
press every two seconds. Rapid traversal sends eighteen Down followed by eighteen Up, one press every
0.3 seconds; native-focus evidence must match all 36 transitions on the calibrated path.
Held traversal holds Down for two seconds, then Up for four seconds. Declare
`TEST_RUNNER_PLOZZ_LIBRARY_HELD_MINIMUM_ROWS` before comparing arms (default 18);
the journal must prove at least that depth and return to the starting item.
Repeat throughput may legitimately differ between arms and is retained as evidence,
not assumed to be twenty rows. Accessibility assertions, screenshots and JSON timing
attachments stay outside the metric windows. Retained timing attachments include
epoch, elapsed duration, each input's lateness and remote-call duration, and both
focus snapshots; do not
depend on live stdout surviving a long asynchronous wait.

Collect `XCTClockMetric` alongside the application metrics, and retain runner-only
timestamps bracketing both `startMeasuring()` and `stopMeasuring()`. The 24-second
input timer excludes those calls. Native hitch-duration/ratio pairs have implied
longer effective denominators; Apple's current `XCTHitchMetric` documentation
does not specify whether its boundaries match the clock metric exactly. Compare
the exported per-iteration clock, boundary calls and input duration rather than
assuming every collector covers exactly 24 seconds or renormalizing its counts.
For nonzero ratios, `1000 * hitchDurationSeconds / hitchRatio` is an effective
denominator, not independently verified wall or animation time. Keep attachments
and assertions outside measurement, including the boundary-timing export.

Start no earlier than eight minutes after an externally recorded fresh launch,
and sixty seconds after calibration. Automated navigation also waits until
launch + sixty seconds before using Home's library shortcuts, allowing initial
rows to populate. During the startup wait the runner steps focus Right and back
Left every 45 seconds, ending at least 30 seconds before the idle measurement:
minutes of unchanging picture let the TV suspend the app. Startup age alone does not establish quiescence:
correlate the actual windows with background diagnostics. Scan/lister counters
do not represent every Plex, Jellyfin, CloudKit or metadata request. Keep idle
and scrolling CPU separate; do not subtract a busy idle scan from a quiet scroll.

An A-B-B-A comparison on Apple TV 4K (2nd generation), tvOS 27.2, recorded
original-renderer hitch counts `[43, 35, 30]` and `[33, 35, 36]`, versus
`[54, 45, 44]` and `[53, 51, 52]` for the single-image candidate. These are counts
around each 24-second input traversal, not per input. The candidate was kept off
during this investigation: preserving geometry did not establish better frame pacing. All four drivers reported a
transport error at teardown despite both metric tests completing; preserve that
limitation rather than reporting whole-suite success. The measured scrolling
windows had no active scan/listers, while some idle windows remained busy.

Check the control before trusting zero. In October 2026 the same device returned
zero `XCTHitchMetric` hitches in every phase, including the original renderer
above, and Instruments' Animation Hitches template recorded no display data. When
that happens, read frame pacing from the app instead: launch with
`PLZPERF_STDOUT=1` through `devicectl device process launch --console` and keep
the `PLZPERF ... hitch/s=... worst=...ms` lines `HomePerfSampler` prints each
second. These are display-link callback gaps, not proof of presented-frame hitches.
The sampler keeps running while a screen such as a library grid is pushed
over Home, and releases its display link and observers when its owner is destroyed.
Faster input than XCTest can send (about four presses a second) comes
from pyatv over one Companion connection; ten Down or Up presses a second on TV
Shows Browse reproduce the stutter seen with fast clicking.

After removing the scroll-index hierarchy polling, a same-build comparison
still recorded `[46, 44, 57]` hitches with the original renderer and
`[50, 50, 58]` with the candidate. Neither established acceptable frame pacing.
A header-translation wrapper also showed no clear benefit and was removed.

Separating artwork from the managed cell content view removed proven layout
oscillation, but subsequent original-renderer runs still recorded `[42, 52, 42]`
and `[42, 58, 40]` hitches; the same-build composite recorded `[59, 50, 59]`.
All measured scrolling windows had zero scan/lister counters. Neither lower
scrolling CPU nor better pacing was consistently established. Long-run transport
teardown failures remained, so these are completed metric observations, not
whole-suite passes.

The single-image renderer is now enabled for the requested removal of internal
poster zoom while retaining native focus enlargement and motion. This is a
visual-behavior correction, not a measured scrolling-speed improvement. Normal
launches include it; Debug comparisons of the old Browse renderer must explicitly
use `--original-library-posters`. The shared Home/Showcase, Recommended,
Continue Watching and episode poster renderer also uses a normalized
ancestor-adjusted `UIImageView`. Watch/count/library-status marks share the
artwork bitmap; async logos and focus-reactive progress remain live in
`overlayContentView`. The native overlay projects slightly above the image:
matching layout bounds did not prevent corner flags from visibly lifting past
the image edges. The regression now checks painted flag pixels against actual
artwork edges, not just the overlay's constraint rectangle.
That shared correction has no old-renderer launch switch and is not covered by
the historical Browse performance comparisons above.
A later offscreen-header clamp experiment was
withdrawn without adoption; do not confuse it with the retained index-search
and artwork-ownership fixes.

`testProfileRealLibraryTraversal` drives the same 24-second path for a separately
attached CPU trace. Retain its timestamps and the exact process image map.
Profiling and uninstrumented hitch acceptance are separate runs; a scan can
restart between them. A successful CPU-only capture does not mean the Animation
Hitches template works on the same device: a disconnected or unready recording
must not authorize input or count as frame-pipeline evidence.

### Opt-in Home cache and native artwork timings

For the Home stall investigation, launch the actual **Release** app with both
`PLZIO=1` and `PLZXMEM=1` (with `devicectl`, pass
`DEVICECTL_CHILD_PLZIO=1 DEVICECTL_CHILD_PLZXMEM=1`). No debugger, overlay, or
view-tree change is required. These flags are read once; enabling them requires
an authorized relaunch. Records join the existing per-launch
`Library/Caches/plzxmem.log` as `PLZXMEM PLZIO ...`. `PLZPERF_STDOUT=1` can be
enabled alongside them for the existing Home frame/main-hop measurements.

Labels:

- `identity.model.load`, `identity.model.save`: the store executor's synchronous
  work at restore and after the warm wave. Save excludes the awaited index export.
  `items` counts persisted membership entries, not unique titles.
- `identity.store.load`, `identity.store.save`: entire file-store calls,
  including lock acquisition. `identity.store.read`, `identity.store.decode`,
  `identity.store.encode`, `identity.store.write`: individual file/JSON phases.
- `home.model.load`: constructor's content-store load.
  `home.store.load`: full load, including memo lookup; a memoized result has no
  nested `home.store.read` / `home.store.decode` record.
- `native.poster.prepare`, `native.poster.update`, `native.poster.layout`:
  synchronous native poster preparation, SwiftUI-to-UIKit updates, and UIKit
  layout. These hot-path spans emit only at or above 1 ms.
- `cloud.ledger.load`, `cloud.ledger.encode`, `cloud.ledger.write`: local
  CloudKit-channel persistence. `cloud.ledger.unchanged` records an avoided
  write; no record values or identities are logged.
- `home.model.saveHero`: the persistence executor's synchronous curated-hero save.
  `home.hero.save`: full store call. Both report input item counts.
  `home.hero.sanitize`: bounded credential sanitization and stored-value
  construction, reporting retained items.
  `home.hero.encode`, `home.hero.mkdir`, `home.hero.write`: JSON encoding,
  directory creation, and atomic write. Read/encode/write phases report bytes;
  the hero write also reports retained items.

Each record carries start epoch seconds (`startUnix`), monotonic start
milliseconds (`startUptimeMs`), elapsed `ms`, and `main=1` if the synchronous
operation ran on the main thread. `success=0` means the measured closure threw;
`success=1` means it returned, **not** that a wrapper which swallows errors
persisted successfully. Consult the nested read/decode/write records.
Unknown/unreported counts use `-1`. No titles, identifiers, paths, URLs, tokens,
or error descriptions are emitted.

The timing helper itself never changes execution or return/error behavior.
Disabled instrumentation skips clocks,
counts, formatting, and queue creation. Enabled output formats and writes only
on a utility queue, bounded to 64 pending records; a full queue drops new
records rather than blocking for the sink. `dropped` reports cumulative drops
before that record was admitted. Output can lag the measured work, so correlate
using recorded start/duration, not line order. Parent/child intervals overlap;
do not add them together. Timings identify work to investigate, not proof that
I/O caused a particular frame gap or that an accessibility query was harmless.

#### Native bitmap and caption work

Continue Watching retains the original SwiftUI reflection/crop rendering.
`ExtendedArtworkBitmap` reuses its renderer and caches completed bitmaps by
source-image identity, target size, and scale. The evictable cache has targets
of 32 entries and 24 MB; weak source references avoid pinning decoded artwork,
and an identity check rejects recycled object identifiers. Recreated lazy cards
can reuse completed pixels instead of rendering the reflection again.
On tvOS these are concrete pixels. Adaptive logo dimming and the
resume/progress scrim are composited with the picture before the outer corners
are shaped, not hosted on UIKit's nearer overlay plane. That avoids the
focused dark outline without rerendering the reflection when legibility changes.
The logo and resume controls stay live, and Continue Watching has no top watch
mark. Hosted coverage compares pixels just outside all four artwork edges with
and without the live overlay, and checks the unchanged logo and resume positions.

Focus-only caption movement changes transforms and colors, not intrinsic row
geometry. Native focus presentation and artwork clipping are separate:
`TVCardView` still needs clips around artwork nested above captions, while
shared native posters shape the normalized artwork for the device's focus renderer.
The hosted framed/landscape return
regression checks the actual painted artwork bounds.

For corner artifacts, check fractional raster dimensions at 2x first.
An inverse eraser ending at fractional logical bounds
left alpha values up to 243 in the extra physical row/column. Extend its outer
rectangle beyond the raster, keeping the inner rounded path unchanged. Prepare
shared artwork at committed UIKit bounds and pixel-align composited Browse
artwork: a 280x190.5 image in a 280x191 view violates UIKit's identical-aspect
requirement for `masksFocusEffectToContents`. Raw corner-alpha and native-focus
regressions cover this contract, but fixing these does not fix every
tilt-dependent native highlight defect.

The reported bottom-left pre-navigation thumb position showed a second rounded
edge. Fixed motion-effect offsets produced a similar edge on a correctly
normalized, alpha-masked image, but did not reproduce actual touch-driven tilt.
Diagnostic layer isolation of that synthetic state
identified the native specular highlight rather than the artwork. Disabling
content masking removed that crescent but restored internal zoom (222 painted
pixels versus 219.29 expected); a 3-point landmark tolerance missed it.
Changing the image content mode, cap insets, antialiasing or public view corner
configuration did not preserve both the no-crop composition and clean highlight.
The `TVCardView` trial removed the desired moving sheen and was rejected.
Do not modify private UIKit layers or compensate with per-frame transforms.

Portrait, landscape, square, Continue Watching and native Browse cards normally retain the native image effect with its rectangular
focus mask and the explicitly accepted small internal crop. Hosted measurements
at 200-320pt widths show about 1-2% extra enlargement inside the visible frame.
Their source bitmaps and placeholders are fully opaque rectangles, as required
by UIKit's non-content-masked mode. UIKit owns the only outer corner shape.
Retaining baked rounded-alpha corners underneath that surface left competing
artwork/highlight silhouettes; transparent sources now receive a dark
backing before composition. The native focused corners are nearly square on
a first-generation Apple TV 4K running tvOS 26.6.1. On legacy hardware running
tvOS 26 only, round the final artwork bitmap and enable the native content-alpha
focus effect. Using only the artwork alpha let the reflection extend roughly
6 pixels past a lower corner in a 1080p capture. On this renderer UIKit takes
the focus alpha from the first image supplied in a synchronous update. For
backed artwork, supply a tighter silhouette and restore the actual artwork
before returning, both when arming focus and when focused artwork changes.
Do not depend on a previous focus cycle's mask surviving defocus. This sampling
order is observed, not a UIKit guarantee; if UIKit resamples the final image,
the rounded artwork and native reflection remain but the overhang can return.
Cache only the shape (up to eight sizes, at most 160 pixels per side), not
per-poster copies. For landscape artwork, fit the width to that budget and
round the height to the nearest pixel. Rounding a quarter-size 280×158 mask
up to 70×40 displaced the count digits during tilt. Portrait and square
artwork retain the quarter-size reflection mask. Do not mask the image view
at `focusedFrameGuide`: on that hardware the artwork tilts past the stationary
mask, which cuts a second, hard edge into its shadow. Compare diagonal tilt
over a gray background, not just centered focus on black.
Rows and Browse share `NativePosterImageView`; the existing
UIButton or collection cell remains the sole focus owner. There is no card
ancestor or custom animation.
Home library covers use the same device-specific focus surface. Server artwork with
transparent reflections is flattened onto the shared opaque backing for native TV
presentation only; cached source pixels and mobile/custom focus styles are unchanged.
Count-tile backgrounds stay flush. The original 2pt trailing/aspect-scaled top
padding adjustment was baked into the whole image. Applying it permanently made
resting digits uneven. Switching images at focus changes fixed the padding but
snapped UIKit's native unfocus animation. Waiting for its completion preserved
motion but caused the reported late number jump; that delay was deliberately
introduced by the completion callback, not evidence of slow rendering.

The displayed artwork bitmap stays the same throughout focus. Count backgrounds
and corner flags stay baked, while count digits and floating badges at every aspect use
a separate cached foreground on the public `UIImageView.overlayContentView`.
Only that foreground's geometry is normalized against the public artwork viewport
and overlay projection. Model/destination transforms are used, not presentation
samples, so the target is correct at the focus event. A flush count's digits
center inside the visible tile after the 2pt/aspect-scaled crop; floating badges
align to the uncropped viewport. UIKit's existing focus coordinator animates the
geometry change with the card. There is no completion callback, timer, per-frame
work, custom poster scale/spring/duration, or private-layer mutation.

Background and foreground pixels reuse the same 24 MiB/64-entry indicator cache.
The layer role, rather than focus, participates in the key. Environment overrides
stay inside the full environment injection. Stable layouts and focus changes
reuse both images; data/size/environment changes invalidate the appropriate pixels.
Mobile stays on the combined rendering path.

The library header retains its scrolling offset while another page covers the
library. Disappearance is not a scroll-to-top event; resetting then overlays
mode/sort controls on the retained lower rows when returning. Native layout also
synchronizes the header with the actual collection viewport. A full-screen
cover/return regression exercises both system and custom-focus grids.

`testPortraitArtworkKeepsRoundedCornersAtRestFocusAndDefocus` checks the prepared corner
alpha and rendered rounding at rest, focus and defocus on indigo artwork. The
motion-effect-offset tests cover interpolation only: they do not inject remote
touch or validate `UIFocusMovementHint` deformation. Keep their evidence separate
from the user's continuous-touch acceptance check.

`testPortraitCountKeepsEvenPaddingAtRestFocusAndReturn` measures opposite-edge
digit clearance within 2 rendered pixels for 8, 88 and 12345 at 220/280pt widths
in both left-to-right and right-to-left layouts,
starting on another control, then focusing, defocusing and refocusing. It checks
settled states and stable-layout image reuse. `drawHierarchy(afterScreenUpdates: true)`
does not prove intermediate rendered geometry; the old nominal transition
snapshots missed the snap and could combine final geometry with outgoing pixels.
The separate `testPortraitFocusAndDefocusRetainNativeIntermediateFrames` samples
presentation-layer artwork geometry with and without counts for focus, unfocus
and refocus. During content-masked defocus on legacy tvOS 26 the image layer
reports its resting width immediately, even as recorded frames show the artwork
shrinking. For that transition, sample a one-pixel strip of red artwork with
`afterScreenUpdates: false` instead. Hidden source layers and the square sheen are
excluded, so moving lighting alone cannot satisfy the test. It captures the
visible artwork's image reference at the first 20ms sample, then compares pixels
outside the timed sampling loop. Badge model geometry must already match its
settled destination at that sample, with no later repositioning. Rapid reversals
force layout and verify both image identities remain stable and resting padding
stays balanced.

`testNativePortraitMotionEffectOffsetsHaveCleanCorners` drives the fixture's
original public `UIMotionEffect` interpolation at center, horizontal offsets,
all four diagonals and the bottom limits, restores the original effects and
retains rendered images. It rejects a second bright edge beyond the same
two-pixel neighborhood on both OS versions. Repeat after refocus and focused
artwork replacement, and on square, landscape and Continue Watching artwork.
`testNativePortraitCountStaysInsideTileWithMotionEffectOffsets` uses that same
native motion with split count rendering, checking the complete digit bounds and
a surrounding band of tile background at every offset.
`testNativePortraitMotionEffectOffsetsMoveTheHighlight` separately requires the
highlight's spatial brightness to move left/right on gray artwork: differing
screenshots alone would also pass when only the card moves, as the trial did.
Shared aspect-ratio checks retain a 1-point landmark tolerance and explicitly
allow only the small native crop across all shapes.
`testNativeLandscapeAndSquareCardsKeepMovingHighlightAndContainedCounts` covers
moving native sheen and badge containment for Continue Watching, 16:9 and square
artwork with the same public motion-effect fixture. Actual Siri Remote feel still needs physical
acceptance; a simulator render is not that acceptance.

For horizontal cards disappearing early, inspect actual rendered pixels as
well as mounting and clipping. Showcase kept the poster mounted but SwiftUI
hid its platform host when the artwork entered the 80-point leading gutter,
with 30 or 60 points still on screen. Expand the row and mask motion surfaces'
leading viewport and reserve matching safe area. Enlarging only their child
hosts, or using ordinary counter-padding inside them, did not fix visibility
culling. Do not expand trailing safe area: portrait rows intentionally ignore
it, which changes their measured width and breaks 6.25-card density and parking.
Loaded native-card coverage checks both screen edges, both movement directions,
and native/pinned navigation; an opaque SwiftUI rectangle misses this failure.

Native poster controls receive the latest cached `UIImage` directly from
the existing ordered artwork resolver. The former zero-sized background loader
published through a second observable state after construction, so even warmed
cards first created placeholder artwork and then updated the native view.
The direct bitmap path keeps one native view identity across loading and loaded
states, using the same source ordering, provider policy, and progressive loading.
Creation now shares opaque loading surfaces; artwork and attached status are
prepared in mounted UIKit layout at the committed size, inside a per-poster
autorelease pool. `sizeThatFits` only answers measurements. Rendering during
SwiftUI lazy-row estimation previously generated fallback-width and proposed-width
surfaces before their cards were mounted, with temporary images surviving across
the larger layout transaction. A populated physical Home exposed startup hangs
that isolated poster fixtures missed. Regressions must verify that size probes
leave committed pixels unchanged, detached controls do not prepare artwork, and
loading/status updates retain native focus and painted-edge geometry.
Mounted layout alone is not sufficient: the populated page also exposed long
Core Graphics/RenderBox reads while compositing per-card status images. Ordinary
artwork now goes directly into its final normalized/composited surface, without
retaining a second unmarked bitmap. Identical status presentations reuse
concrete Core Graphics pixels from a bounded shared cache (24 MiB, 64 entries),
instead of constructing and reading a new deferred SwiftUI image per card.
The cache stores value keys and pixels, not the inherited environment or its
view graph. Protected/extended artwork keeps its existing treatment.

Do not blank completed artwork for a chrome-only update. Late logo dimming or
changed episode counts previously replaced the picture with a gray placeholder
until composition finished. The native poster coordinator now retains the last
completed composition for unchanged artwork, treatment and geometry, and publishes
the new picture with its matching badge foreground. Progressive preview-to-full
upgrades retain pixels only within the resolver's displayed source/policy key,
including the account-qualified artwork identity. New subjects, protected-treatment
changes, missing sources and geometry changes still clear immediately.
Composition regressions exercise retention, superseded requests, atomic badge
publication and source/protection boundaries. This addresses those reproduced
placeholder flashes, not every possible physical-device loading artifact.

For startup recovery, verify the same process remains alive and responds to
remote input on the populated page before collecting its app-data-container
journal. A successful launch command alone is insufficient. Container transfer
can terminate the tvOS app, so disappearance after that transfer does not prove
a crash.

Continue Watching logo prefetch also deduplicates overlapping lookahead windows
within a traversal. Five neighboring cards appearing together previously
scheduled 45 logo-prefetch tasks for only 13 unique items. Changed logo references
still qualify, and reversing direction or leaving the row resets the history.
Textless-backdrop warmup remains independently responsible for its own identity
and retry rules.

These changes preserve layout and rendering behavior. Their combined real-Home
performance still requires repeated device measurements; successful builds or
functional focus checks are not a claim that all navigation hitches are gone.

#### Shared artwork load recovery

Home, library, and detail artwork share `ArtworkImageCache`. Its in-flight entries
must not live indefinitely: one stalled request can otherwise collect new callers
long after the original view disappeared. A shared load has one 30-second lifetime,
matching the artwork resource timeout; joining it does not extend that deadline.
Expiry retires the exact load, releases all waiting consumers, and cancels its
transfer and decode job so the existing fallback chain can continue. Cancelled
network-file loads leave the concurrency-limiter queue without waiting for an
occupied permit. Running operations retain their permits until they return;
expiration must not overbook uncooperative I/O.

A late completion or deadline cannot overwrite or retire a replacement request.
Cancelling one consumer preserves work needed by another; cancelling the last
consumer also retires the deadline. Credential invalidation still takes precedence.
Already-decoded, admitted pixels remain usable if optional disk persistence runs
past the deadline. Logical expiry does not prove that uncooperative underlying I/O
has drained, so transport limits and explicit resource shutdown remain necessary.
`ArtworkLoadRecoveryTests` exercises stalled remote and network-file loads with
controlled deadlines, including old-work completion after a successful replacement.
The hosted `NativeFocusRequestHostedTests` recovery case uses the production
deadline and fallback retry, asserting that the visible native poster receives
artwork without replacing its view or losing focus.

Network-file opens also report connection failures to
`MediaTransportResolverRegistry`. The failed connection generation stops accepting
new leases; the next normal request can reconnect while existing readers retain
their original session until their last lease drains. Releases and failure reports
are generation-bound, so old work cannot affect the replacement. The session owns
error classification: SMB distinguishes connection-loss NTSTATUS values from
missing-file and authentication failures. Credential/trust boundaries remain
unchanged, and the failed open still propagates its original error rather than
retrying inside the resolver. `ResolverFailureRetirementTests` and
`SMBMediaTransportTests` cover those ownership and failure-classification rules.

These regressions establish recovery behavior, not the cause of an unrecorded
on-device incident.

#### Hero freshness without navigation churn

The visible carousel and its cached candidate pool have separate limits. The
carousel still defaults to eight slides (configurable from one to twenty).
Featured and Random request up to 48 raw candidates; each discovery source keeps
`min(40, max(12, displayedCount * 2))` validated alternatives. Seerr trending
retrieval retains its five-request/100-candidate ceiling for legacy callers.
Production Featured instead blends the profile's enabled metadata discovery
feeds; Seerr is optional for requests and status. Watched, artwork, library visibility, and deduplication
rules still apply before a title can become a slide.

`HeroFreshnessSnapshot` ranks discovery candidates by never shown, then least
recently shown, with stable per-session tie-breaking. Continue Watching and
Recently Added keep their existing order. Watchlist keeps the viewer's list
order (new additions normally lead) unless Discovery rotation is enabled.
Cached alternatives retain their source provenance, allowing even a one-slide
hero to choose a different discovery title on the next cold launch. Legacy flat
snapshots retain their order until replaced by a fresh, source-aware pool.

A title counts as seen only after the current slide remains visible for two
seconds in the active app. Hidden tabs, covered pages, receded/offscreen heroes,
and in-progress slide transitions do not count. Exposure updates do not publish
observable Home state; bounded per-profile hashed identity history is written
off the main actor. Reading, fetching, validating, or caching a title never
records exposure.

The retained refresh clock requests a full curation after ten minutes while
Home is visible, or on a stale foreground/Home return. It is independent of the
content task key, so unchanged rows cannot suppress freshness indefinitely.
Fresh data is merged without displacing the current slide or restarting its
trailer; failed refreshes retain the usable cache. Explicit library/source
eligibility changes override that protection and invalidate stale selections,
including memoized startup choices. Explicit Watchlist membership removal must
also retire a pin when no other enabled source still supplies that title;
ordinary discovery rotation must not. Featured status polling
refreshes the displayed titles directly, including titles outside trending's
first page. These policies are shared by tvOS and iOS.

#### Broader Featured discovery

`HeroDiscoveryRuntime` binds public feed candidates to the active profile's
library copies only after bounded live identity and eligibility checks.
Cached index hints must not upgrade rejected discovery records back to Play
through metadata enrichment, CTA classification, or playback selection.
Discovery-tagged records use only their verified source set; explicit library
disablement also prunes cached ownership. A failed provider lookup preserves an
external title, not an invented playable copy.
Lightweight watch-state refreshes must preserve this boundary too: they read
only carried, verified copies and accept live watch fields only from matching
identities. They must not widen routing through index hints.

iOS curation keys include the scoped identity-index publication revision when
Featured discovery is enabled. An index warming after cold discovery therefore
triggers live ownership verification without waiting for the ten-minute timer.
Source-label and other presentation-only settings do not trigger that work.
The selected slide's root/episode resolution and caches also key on ownership,
routing and scope rather than display id alone. A pinned catalog series can gain
Play without paging away, and revoked routes cannot reuse its cached episode.
Provider hydration must still match the verified physical parent before querying
children. Resolved episodes retain discovery provenance and only the actual
resolved provider route, never alternate episode routes inferred from series refs.

Optional Seerr availability runs independently of initial hero publication.
Status task keys change when published request identities or profile/connection
scope changes, not when status/progress values change. A batch returns completed
statuses within five seconds; the shared four-operation limit includes cancelled
or retired HTTP work until it actually returns. Deadline, cancellation, and
connection rotation stop admitting more candidates.

`HeroDiscoveryService` caches only public, unowned provider results, separately
from profile watch state and hero exposure. It coalesces identical requests,
returns completed sources within a 15-second response budget, and retires a
shared producer after 20 seconds without renewing its lifetime for new callers.
The admission count includes retired producers until they actually return.
Transient errors and rate limits retain cached data with bounded backoff; a
failure must not be presented as an authoritative empty catalog.

Provider selection is part of `HeroConfigurationKey`. In particular, switching
from one feed to another must not allow a failed refresh to relabel and persist
the previous feed's candidates under the new selection. Attribution source
names and per-item URLs remain separate from playable server identity.
Featured's two-year release policy is also versioned in that key, retiring
older all-time catalog seeds and candidate pools without deleting exposure
history or unrelated Home caches. Current-airing evidence can admit older
series without changing their original premiere dates. Feed caches distinguish
release-window policies. Hero source labels are optional and default off;
Simkl is opt-in and always carries its required visible credit when used.
See `Sources/MetadataKit/README.md` for the individual feed and attribution rules.

#### Library-channel identifier validation during Home paging

A physical Time Profiler capture of six seconds of requested Continue Watching
holds attributed 2,393 ms of background CPU to `CharacterSet.contains` within
library-channel snapshot validation. A byte-wise ASCII fast path now retains the
same 512-byte limit, account-only pipe allowance, and original Unicode
`CharacterSet` fallback. Validation is not skipped, and persisted formats and
accepted identifiers do not change.

The follow-up capture attributed 10 ms to `CharacterSet.contains`, with total
item-validation CPU falling from 3,434 to 558 ms. These are sampled CPU totals,
not wall-clock startup timings. Main-thread rendering remained expensive and
paging still hitched; reducing background work alone did not resolve the UI
bottleneck.

The portable Live TV record validator has a separate identifier policy: reject
URL schemes, query markers, and newlines, without imposing the library recipe's
character allowlist. Its ASCII path scans bytes for those exact patterns; every
non-ASCII value still uses the original substring checks. Keep those policies
distinct. Parity coverage includes every ASCII byte, overlapping scheme prefixes,
Unicode combining marks, and the 512-byte boundary.

#### Measured persistence follow-up and completion barriers

The Release capture identified main-thread identity load (180.2 ms, including
164.5 ms JSON decode), Home content load (59.3 ms), and hero save (113.8 ms,
including 110.1 ms atomic write). These exceed a frame budget; they do not
explain the entire multi-second navigation gap.

Identity load/save now run on `IdentityIndexPersistence`, with lazy file-store
construction there too. Replacement warm waves share a pending restore; reset
cancels/discards that task. Applying a restore, publishing, verification flags,
and saving recheck cancellation, generation, and the captured profile namespace.
An ordered per-namespace writer rejects stale save generations. No file-store
lock is acquired on the main actor.

Hero saves and clears now use `HomeSnapshotPersistence`, sharing its serial
executor but tracking independent row/hero generations by persistence scope.
Whole-Home clears advance both streams; `HomeContentStoring.clearRows()` lets
an older row clear retain a newer hero. A queued clear invalidates the current
model's cached hero immediately. Accepted durable requests survive model
teardown without retaining it. Hero memo publication is revision-fenced against
concurrent writes; expired hero reads become misses without deleting a file
that a newer atomic write may have replaced. The tvOS root now prepares the Home store on `HomeContentPrewarmer` before
bootstrap exposes Home. Store construction, schema maintenance, and the first
JSON decode run on that actor; the existing synchronous model initializer then
reads the prepared memo and preserves its cached first paint. The root rechecks
cancellation and the active profile namespace before bootstrap. iOS retains its
existing startup path.

Row memo publication also checks a per-file revision. A decode superseded by a
save or clear cannot return or memoize its old content. Expired reads are cache
misses and do not unlink a file that a writer may have just replaced.

For an in-process test, await `HomeViewModel.waitForHeroPersistence()` after
curation/save/clear, or `IdentityIndexModel.waitForIdentityWarm()` after starting
a warm wave. The latter includes provider scans and can take much longer than
the I/O itself. Both follow replacement requests made while waiting. They wait
for attempts, not guaranteed durable success: the stores retain their existing
best-effort error semantics. Verify the loaded file/content or successful
`home.hero.write` / `identity.store.write` record before claiming persistence.
With `PLZIO=1 PLZXMEM=1`, moved work should report `main=0`. The synchronous
`home.model.load` memo lookup still reports `main=1`, but tvOS startup should no
longer decode the snapshot there. Output is asynchronous, so
completion barriers do not also flush the diagnostic output queue.

#### Background sync and catalog work during paging

A physical Time Profiler capture showed substantial JSON encoding in
`CloudConfigSyncService.persist` while Home was idle. Each channel now checkpoints
only successful writes; unchanged durable ledger fields skip encoding and disk
I/O. Real changes, clock changes, acknowledgements, tombstones, and primary-channel
engine-state changes still persist synchronously on the service actor. Failed
writes do not advance the checkpoint and remain eligible for retry. File formats,
merge rules, and authorization gates are unchanged.

The actor initializer previously decoded the persisted channels on its caller,
including a measured roughly one-second main-thread decode. Restoration now runs
once on the actor before engine creation or operations that need the ledger.
Physical follow-up confirmed all channel loads off-main. This removes startup
blocking; it does not establish flawless navigation.

An actual six-second paging capture also attributed substantial background CPU
to artwork association queries. The previous `substr(rel_path, ...)` predicate
materialized few rows but still **scanned** unrelated assets. A binary path range
and an index on `metadata_root` let both branches use indexes. The regression
fixture verifies identical literal/case/Unicode matching, zero full-scan steps
with 10,000 unrelated assets, and over 100-fold fewer SQLite VM steps. This is
query-work reduction, not a claimed 100-fold improvement in frame rate.

Native poster captions must not invalidate intrinsic size when focus changes
only their transform and color. Their geometry remains constant; font, subtitle
visibility, and configured focus clearance still invalidate layout when needed.
Hosted coverage checks zero intrinsic invalidations across repeated focus flips,
while retaining the existing focus-reversal and sizing checks.

### The watchdog + vitals are the single most useful tool

A classic main-thread "is it hung?" timer is useless here because the thing you
are measuring (a saturated cooperative pool or a pegged CPU) also starves the
timer. So the watchdog runs on a **dedicated high-priority OS `Thread`** that
cannot be starved:

- A `userInteractive` `Thread` ticks every 500 ms; a main-runloop `Timer` bumps a
  liveness counter every 200 ms. If the main counter stalls, the dedicated thread
  logs `🛑 MAIN BLOCKED <ms>` / `✅ MAIN RESUMED`.
- Every ~2 s it logs mach-based vitals: `📊 mem=<MB> threads=<n> cpu=<%>` using
  `TASK_VM_INFO.phys_footprint` (true footprint), `task_threads` (live thread
  count), and per-thread `thread_basic_info` summed (CPU %, where 100% = one core).

This is what turns "the app feels slow" into a number. A healthy idle page reads
~130 MB / ~110% CPU / ~12 threads. The freeze read **1710 MB / ~300% CPU**.

### Pull the log

```bash
xcrun devicectl device copy from --device DE913871-CC2D-5F75-B4F2-0D6F44AA30DE \
  --domain-type appDataContainer --domain-identifier com.thatcube.Plozz --user mobile \
  --source Library/Caches/plzdetail.log --destination /tmp/plz.log
```

Then quantify:
```bash
grep -c "MAIN BLOCKED" /tmp/plz.log                       # how many stalls
grep -oE "mem=[0-9]+MB" /tmp/plz.log | grep -oE "[0-9]+" | sort -n | tail   # peak memory
grep -oE "cpu=[0-9]+%"  /tmp/plz.log | grep -oE "[0-9]+" | sort -n | tail   # peak CPU
```

### The Instances row (live object counts — catches churn / leaks without a trace)

The Playback Diagnostics overlay (toggled by the **Playback Diagnostics** setting;
`PlaybackDiagnosticsOverlay` + `PlaybackDiagnosticsSampler`, model in
`CoreModels/PlaybackDiagnostics.swift`) has an **Instances** row reading
`Players <x> · AVPlayer <y>` — "Instances" because these are **live
object counts** (how many exist right now, not a cumulative total). The counters
are incremented in `init` / decremented in `deinit` of `PlayerViewModel`
(shown as `Players`) and `NativeVideoEngine` (shown as `AVPlayer`) — see
`CoreModels/PlaybackInstrumentation.swift`; the Memory row is backed by
`TASK_VM_INFO.phys_footprint`. They only reset on a full app relaunch.

Read it like this — it names a whole class of bug in seconds, no trace needed:
- **Outside the player it should read `Players 0 · AVPlayer 0`.** During
  playback, one player session + the native AVPlayer the engine drives — e.g.
  `Players 1 · AVPlayer 1` for an AVPlayer direct-play or a Plozzigen session
  (Plozzigen feeds a local AVPlayer, so it also shows on the AVPlayer count).
- **Counts climb and never fall** as you leave/re-enter the player → a true
  **leak** (a retain cycle). **Go straight to Xcode's Memory Graph Debugger —
  it names the retainer in one click. Do not start by reading code, and do not
  start with `xctrace`:** the Allocations/Leaks *detail* tables are not
  exportable from the command line, so a CLI trace cannot tell you WHO retains
  the object (it only confirms the leak you already know about). See
  §10 for the procedure and the SwiftUI bug class it catches.
- **Counts climb, then "correct down," then climb again** → **reachable
  throwaways**, not a leak: something is *constructing* these objects faster than
  ARC reaps them. This is almost always objects built **in a SwiftUI view body**
  (see the §5 trap and the §9 case study).
- **`AVPlayer` climbing far ahead of `Players`** is a specific tell: every
  `PlayerViewModel.init` builds a `NativeVideoEngine`, so a view-model-construction
  storm shows the AVPlayer count racing ahead of Players. (This single
  observation cracked the §9 bug.)

Like the file-logger, the overlay is a diagnostic aid — keep it gated behind the
setting; don't let it churn SwiftUI layout in the hot path.

---

## 3. Instruments without the GUI (`xctrace`)

A Time Profiler trace tells you *which threads burn CPU and in which binary* — and
on this app that immediately fingers the subsystem. The physical Apple TV is
visible to Instruments under the **xctrace UDID** (not the devicectl id).

For CPU attribution, disable **Record Waiting Threads** and verify the exported
recording metadata (`record-waiting-threads="0"`). Waiting-thread stacks can locate
blocked work, but their weights are not CPU usage or measured wait durations.
Resolve raw addresses only against image mappings for that exact process and a
UUID-matched executable/dSYM. Keep the app's hangs separate from test-runner hangs,
and correlate accessibility snapshots before attributing a hang to remote input.
An existing-app capture with no verified input is not a cold-open benchmark.

Use the coordinated recorder for a live reproduction:
```bash
tools/trace-device.sh --device "$DEVICE_ID" --time-limit 90s
# tvOS only: verify the named button already has focus, then press Select ONCE.
tools/trace-device.sh --device "$DEVICE_ID" --time-limit 120s --press-focused Movies
```
For manual reproduction, the recorder now waits at **Ready to record**. The
requested duration starts only after explicit start confirmation and the visible
red Recording acknowledgement, not when Instruments begins preparing. Once the
user is on the intended screen and ready, run the exact `notifyutil -p ...`
command printed by that invocation (also retained in its temporary `ready.json`).
Agent-driven captures must ask the user to confirm before posting it. The
single-use notification is unique per attempt; do not reuse an earlier command.
Readiness expires after five minutes by default (`--start-timeout` changes that
bounded wait). `--auto-start` explicitly opts into the old immediate-start
interaction after readiness; the verified `--press-focused` driver starts
automatically because its exact action has already been arranged.

Instruments may collect preparation/waiting samples before the requested window.
The report retains the window's start/end epochs, duration, and its start offset
after the recorder-ready notification. Export verification aligns the confirmed
window with the trace start and excludes setup samples from the app CPU summary;
an empty requested window is not a verified capture. Do not treat the whole
trace as user interaction. An outer Instruments time limit bounds preparation plus the window,
while the helper requests stop only after the complete post-acknowledgement
window. An early exit or disconnect cannot pass merely because setup produced
a long trace. **Saving recording** is not success: only validated exported data
produces **Recording finished**.
The device is explicit (CoreDevice ID, hardware ID, or name); the helper resolves
its hardware ID and takes a per-device lock shared across worktrees. It verifies
the installed app and live PID, never launches/replaces Plozz, and never resets
developer services. `--press-focused` builds/installs only the unbound XCTest
runner, rejects app-bound runner metadata, and rechecks the exact focused label
before input. It does not navigate to the control for you.

**Do not tell someone to reproduce while the recorder is merely starting.**
Current local Debug builds show a non-focusable, input-transparent scene-level
status badge above app content on tvOS and iOS, including full-screen playback
and secondary app windows: preparing (wait), ready (confirm start),
**Recording** with a red dot (perform the action), saving, and finished/failed. The helper requires
the app's visible-status acknowledgement, the recorder's Darwin start
notification, and five seconds without an early disconnect before authorizing
input. Heartbeats maintain the badge; a missing heartbeat expires it after
15 seconds, including a render-server fade if the main thread is blocked.
Debug builds also export `Library/Caches/Plozz/diagnostic-images-{preparing,finished,failed}.json`
on those status transitions, not recording heartbeats. Each snapshot includes the
PID, build, image UUIDs and executable-segment load/file addresses; names contain
only binary basenames. dyld callbacks safely copy loaded-image metadata, and file
writes run on a utility queue. Copy these files alongside a raw trace when
Instruments loses image mappings. Match the PID/build and exact dSYM UUID before
resolving addresses; never reuse another process's ASLR mappings. Unmapped images
and export failures are reported explicitly.
Release builds have no receiver. `--no-indicator` is an explicit opt-out for
an older/release build, not an automatic fallback when an acknowledgement fails.

The bounded `playback-trace.log` journal also records `LIVE_TV` cold-load stages:
library discovery, snapshot hydration, schedule construction, and guide-loading
visibility. `libraryRestoreReady` precedes the automatic lineup refresh; a long
`libraryRefreshEnd` does not by itself mean the guide was still loading.
`NAVIGATION` records native top-tab selection requests and actual screen changes,
using only built-in destination names, so a later tab snap-back can be checked
without another launch or an Instruments recording.

The default uses `Blank` + the `Time Profiler` instrument, device-wide, then
counts samples only for the verified app PID. Both bundled and CPU-only
recordings can fail intermittently on current device/toolchain combinations:
the helper makes at most three **pre-input** attempts. It never repeats an
input after a disconnect. An explicit `--template` keeps that template and
attaches to the app instead. Non-CPU templates retain their trace but return
an explicit unverified result; their relevant tables require separate inspection.

Evidence stays under `.build/device-traces/<unique-run>/`: command logs,
original trace, remote screenshots/result bundle when requested, raw CPU XML,
and `report.json`. CPU captures require a readable timeline covering the requested
duration and actual samples for the verified PID; a zero exit code with
“Device disconnected” is not success. Raw samples are explicitly reported as
unsymbolicated. App inactivity near the end is not by itself a dropped recording.

Finalization gets up to ten minutes, separately from the requested recording
duration. Never kill a saving recorder after an arbitrary short wait. If its
document is incomplete but `Trace*.run/Attachments/trace-data.atrc` survives,
the helper uses native `xctrace import` into a **new** recovered trace and
preserves the original. A failed symbolicated export can be bypassed with the
`time-sample` raw CPU table; do not silently label raw addresses as resolved
symbols. Missing device support symbols also limit attribution in Debug builds.

Before accepting that a finalized, verified trace is mostly unresolved, try
symbolicating a new copy using the exact executable's matching dSYM:

```bash
xcrun xctrace symbolicate --input Recording-1.trace \
  --output Symbolicated.trace --dsym Exact-Plozz.dSYM
xcrun xctrace export --input Symbolicated.trace \
  --xpath '/trace-toc/run[@number="1"]/data/table[@schema="time-profile"]' \
  --output resolved-cpu.xml
```

This recovered app and most UIKit/SwiftUI/QuartzCore names in the verified
library-scroll capture. Resolve XML `id`/`ref` indirection before aggregating,
and keep unresolved leaf counts explicit. A failed export from another recovered
trace does not establish that symbolication is unavailable for this recording.

Other useful templates: `Allocations` (attributes a memory total to a call stack —
the natural follow-up when memory is the problem), `Leaks`, `Swift Concurrency`.

Export and analyse the samples as XML (no GUI needed):
```bash
# 1) list tables
xcrun xctrace export --input /tmp/plz.trace --toc
# 2) dump the CPU samples (schema "time-profile"); "potential-hangs" lists main-thread hangs
xcrun xctrace export --input /tmp/plz.trace \
  --xpath '/trace-toc/run[@number="1"]/data/table[@schema="time-profile"]' > /tmp/samples.xml
```

Then aggregate. The decisive move is **CPU by thread name** and **CPU by leaf
binary** (see `scripts`/the case study below for a ~30-line Python aggregator).
Key reading tips:
- Each `<row>` is one ~1 ms sample with a `<weight>` and a `<tagged-backtrace>`; the
  **first** `<frame>` is the innermost (leaf) — where the CPU actually was.
- Frames can remain **unsymbolicated** (`name` == address), including in Debug
  when matching device-support/shared-cache symbols are missing. Thread names
  still help; leaf-binary attribution is usable only when image mappings exist.
  With matching app and platform symbols, an attached Debug trace can provide
  Swift symbol names like `NowPlayingView.body.getter`,
  `MusicCard.body.getter`, `SDFLayer.updateSDFEffects`, and the
  `Attribute.init<A>` closures. For a SwiftUI re-render storm those symbol names
  *are* the decisive signal — aggregate by symbol, not just by binary (see §7).
- Leaf binary `UNKNOWN` with no named binary often means **JIT code in anonymous
  memory** (i.e. JavaScriptCore executing). Treat a large UNKNOWN bucket as a clue,
  not noise — correlate it with JSC threads.
- **Preserve the live app.** Name and PID attachment can both fail even while
  CoreDevice reports the process running. The helper correlates the executable
  with the exact installed bundle URL, then defaults to device-wide CPU sampling
  filtered by that PID. Never relaunch an app merely to get past an attachment
  failure when that would destroy the reproduction state.

---

## 4. Decision tree

1. **Reproduce on device.** Note the exact gesture (here: open detail → back →
   scroll → open, repeated rapidly = "navigation churn").
2. **Watchdog vitals first.** Is it memory (climbing/peak), CPU (pegged), or a main
   stall (`MAIN BLOCKED`)?
   - Climbing memory → leak/storm → record **Allocations**.
   - Pegged CPU, modest memory → record **Time Profiler**, aggregate by thread.
   - `MAIN BLOCKED` but CPU idle → main actor is `await`-blocked → look for a
     synchronous wait / a `Task {}` that inherited `@MainActor`.
   - **Main thread busy but memory flat, no single heavy binary, and the hot
     symbols are `AG::Graph::*` / `Attribute.init` / `*.body.getter` /
     `SDFLayer` / `GlassContainer`** → **SwiftUI re-render storm**, not a resource
     storm. Jump to §7.
   - **In the player? Read the Instances row (§2) too.** Engine/player-session
     counts climbing (especially `AVPlayer` ≫ `Players`), whether monotonically
     (leak) or "climb → correct down → climb" (reachable throwaways built in a view
     body), names an object-churn bug directly. Jump to §9.
3. **Aggregate the trace by thread, then by leaf binary.** Name the subsystem.
4. **Find the trigger in code**, not just the symbol. Ask: *what user action
   speculatively starts this work, and is it cancelled when the user leaves?*
5. **Fix at the source** (bound concurrency, gate speculative work behind a dwell,
   cancel on disappear) rather than bounding after the fact.
6. **Re-measure on device.** Confirm the vitals number moved (peak memory down,
   `MAIN BLOCKED` count down). A fix you can't see in the vitals isn't confirmed.
7. **Strip all instrumentation**, clean build, deploy, final commit.

---

## 5. Traps specific to this codebase

### Large share-folder lists: lazy rendering is not bounded native focus

The 1,551-folder WebDAV picker opened quickly after switching to `LazyVStack`,
but repeated Down presses still froze. On the Apple TV 4K (2nd generation),
eight measured presses in the live app produced seven hitches totaling 3.971 s
(502.8 ms/s). A deterministic fixture using the production view reproduced
seven hitches totaling 4.555 s (531.5 ms/s).

A correlated CPU trace attributed 11,305 of 13,336 main-thread samples during
navigation to native focus movement. Hot stacks included
`_UIFocusRegionEvaluator` occlusion evaluation and `_UIFocusMapSnapshot`, not
network folder enumeration. Removing the root per-folder `FocusState`, replacing
the fade mask, or reducing scroll-geometry state updates individually did not
resolve it; those experiments were reverted. SwiftUI `List` improved timing but
still hitched and initially clipped horizontal focus cards.

`ShareLocationList` instead recycles `UITableView` cells. Only realized native
cells participate in focus; `SettingsFocusRow` shares the exact appearance and
contrast behavior with `SettingsFocusButtonStyle`. Keep the hosting
configuration's inherited SwiftUI environment and zero minimum content size.
The cells reserve horizontal space for the card/shadow, and the existing
vertical fade mask extends horizontally rather than cutting off either side.
Recreating the list on path changes retires stale cells and preserves the
screen's explicit "Use This Folder" entry focus.

The same physical fixture with the completed change recorded zero hitches for
its eight measured presses, with exact item advancement, folder entry/return,
and rendered left/right overhang assertions passing. An earlier native-cell
run recorded 0.050 s total (7.3 ms/s). These are controlled fixture results, not
a guarantee for every server or input cadence. The full app's live-server
navigation remains a separate check after installation.

Use `ShareFolderNavigationTests` in `PlozzHomeFixtureTests` for the deterministic
comparison. XCTest performs an eight-press warmup before the measured eight
presses. Preserve actual input timestamps and metrics; command round-trip time
and a passing functional test are not substitutes for presented-frame timing.

### tvOS focus handoffs (Search/sidebar)

- **Measure the focus result, not the request.** Enable `PLZHFOCUS_STDOUT=1`;
  compare `UIFocusSystem.focusedItem`, its frame and `canBecomeFocused`, then the
  visible highlight. A successful build or `FocusState` assignment proves neither.
- **Request through the shared native owner.** Native Search and nested library
  hosts can retain focus after leaf-only requests. `NavigationRailFocusHost`
  temporarily prefers the exact target and requests the update from the owner
  containing both current and requested focus. Confirm the actual focused item.
  Opening navigation does not need to disable and re-enable the entire page;
  retain the disabled-content gate only while a different destination is pending.
  Keep rail interaction state inside that hosting boundary, not above it:
  opening must not replace the whole hosted root or forward a newly captured
  environment through the stationary page. Actual content and environment
  changes still update the host. The native owner's focus flag is updated
  independently from the rail's observed focus state.
- **Return to real Search content.** `SearchPageFocusObserver` checks ownership by
  the native Search controller, not screen coordinates alone: outgoing Home
  content can occupy the same rectangle. Keep the capsule gated until entry.
  Distinguish results-edge navigation from keyboard/cursor movement.
- **Selecting a destination is not presentation completion.** Pinned navigation
  retains its real focused row while `NavigationDestinationFocusHandoff` waits
  for the requested page's appearance and a rendered frame. Supply the identity
  the content actually depicts, not a requested identity that still shows old
  content. Older/cancelled callbacks must not release a newer request. Do not
  replace this with an immediate focus clear or a fixed loading delay.
- **Closing pinned navigation restores its source.** Capture the real focused item
  before opening navigation; retain it weakly and reject detached, hidden, disabled,
  or no-longer-visible targets. Veto spatial Right while navigation owns focus so
  the existing boundary observer requests restoration instead of choosing Browse
  or a nearby card. The shared
  `NavigationRailFocusHost` supplies the preferred target and requests the update:
  UIKit ignores requests from a leaf or nested library host that does not contain
  current focus. A removed source falls back to the page's entry preference;
  switching destinations clears the source and uses the presentation fence above.
  Query each native container once, including visible nested controller roots:
  window queries alone omitted the share library's real header. Exclude every
  candidate owned by the rail and centered in a rail label, not just one
  minimum-area match. A nested page's controls can overlap the expanded labels
  without belonging to the rail; compare native ownership before excluding them. Scrolled
  rows overlap Profile and can have identical areas; virtual items can also be
  recreated between queries. The physical failure explicitly requested a rail
  item as page content, then moved again when the rail became disabled. Cross the
  newly enabled page's render commit before resolving its content target.
- **Keep pinned page content in its own native focus section.** Without that
  boundary, SwiftUI can omit both native buttons and nested scroll content from
  its focus-container query while the rail's section owns focus. A visible
  empty-state action is still useful page content; missing media must not trap
  focus in navigation. Finish a mounted entry region's native-layout handoff for
  explicit destination selection as well as startup. This continuation is only
  for rendered layout; data-loading regions still wait for readiness notifications.
  `EmptyPinnedNavigationTests` exercises the real Live TV welcome cards and
  Settings categories, cold starts, Right/Select returns, and inactive retained
  Live TV while switching back to Home.
- **New-page entry prefers useful content.** `navigationEntryFocus` declares
  content and fallback regions without changing ordinary directional navigation.
  Libraries prefer their cards; Music prefers Recently Played, then Playlists.
  Apply the preference to cards rather than scan banners or Now Playing header
  accessories. Idle/loading pages declare a pending region; region changes wake
  the active request after rendering, without polling or focusing a header first.
  Empty/error states clear pending and use the remaining visible controls.
  Cancellation removes the observer, and a valid captured source still wins
  when closing navigation on the same page.
  Native library cells also supply a weak exact focus item. If every visible
  content region has one, resolve the first eligible card without enumerating
  the window's unrelated focus containers. Revalidate attachment, visibility,
  clipping, enabled state, ownership and viewport each time; mixed native/virtual
  regions retain full discovery. This adds no preloading or idle observer.
  A hosted share-library comparison reduced this lookup from roughly 3.4 ms
  to 0.2 ms; that isolates lookup work, not physical-device page-load latency.
- **Nested hosts must observe enabled-state changes.** Forwarding
  `context.environment` alone did not subscribe `NativeLibraryFocusHost` to
  `isEnabled`. A library could keep disabled controls after a shell gate
  cleared. Explicitly observe and forward `isEnabled`; retain the regression
  that holds the gate disabled with unchanged content before re-enabling it.
- **Pinned expansion changes horizontal geometry only.** Both states use the
  expanded panel's physical vertical inset. Interpolating vertical padding moved
  every row by 36pt in the hosted reproduction. Reveal offscreen destinations with
  minimal scrolling, not an unconditional centered jump; already-visible rows
  must retain their vertical positions when an opening request repeats.
  Each pending native-focus generation owns its reveal; do not also scroll for
  the shell's opening token. Initial selection and destination-list changes
  still reveal the selected destination independently.
- **Do not copy a hosting tree's private accessibility environment.** A whole
  `environment(\.self, ...)` bridge can leave a visibly rendered page absent from
  the accessibility tree. Adding a containment accessibility modifier alone does
  not repair it. Use `copyHostedPresentation(from:isEnabled:)` and explicitly
  forward the host's required observable models and ambient media context. Pass
  `isEnabled` from the representable's own `@Environment(\.isEnabled)`: reading
  it from the forwarded environment inside a hosted transform subscribes only once
  that content first renders, so rows mounted while a destination's focus gate is
  closed can miss its release and stay disabled. Cover profile context changes as
  well as enabled-state changes across nested hosts.
- **Test destination selection separately from roundtrips.** For the physical
  pinned-navigation workload, `PLOZZ_PINNED_ENTER_LIBRARY=1` explicitly starts on
  Home, opens navigation, and selects the requested matching library. Use
  `PLOZZ_PINNED_LIBRARY_LABEL` and zero-based `PLOZZ_PINNED_LIBRARY_INDEX` when
  providers have duplicate names. `PLOZZ_PINNED_ENTRY_SOURCE_LABEL` selects an
  already-open source instead of Home. Require automatic page presentation,
  navigation closure, and the expected header focus before six open/close pairs.
  Share pages use `PLOZZ_PINNED_CONTENT_CONTROL='Browse Files'`, not Recommended;
  exclude the disabled same-named rail button from that query.
- **Measure menu animation separately.** `PLOZZ_PINNED_MEASURE_OPEN=1` runs three
  native hitch/CPU measurements plus XCTest's warm-up. Only Left and a 600ms
  settling interval are measured; accessibility assertions and Right resets are
  outside each interval. Validate exported native metrics, not just successful
  focus. The controlled Movies investigation recorded one 16.7ms hitch per
  opening initially, then zero on the unchanged build and on two subsequent
  shared-owner runs. A final installed-build repeat returned `[0, 1, 1]`
  hitches, about 16.7ms each when present; intermittent hitches remain.
  Sampled main-thread work across four openings was 1.114s before and 1.224s
  after, with cloud publication also present in the latter.
  This does not establish an aggregate CPU improvement or eliminate first-use
  stutter; warm zero-hitch runs are not proof that app performance is flawless.
- **Native Sidebar needs its own content gate.** `NativeSidebarFocusDestination`
  excludes inactive and not-yet-presented tab content without replacing native
  chrome. Final focus alone is not sufficient evidence: check the whole handoff
  and keep incoming/outgoing diagnostic regions distinct when tabs share a host.
- **Avoid false diagnostics.** Unhosted package tests have no window scene/focus
  system; use them for policy/geometry, not end-to-end focus proof.
  **`UIFocusDebugger` is LLDB-only:** calling it from app code throws
  `NSInternalInconsistencyException` and crashes.
- **Short trials, not repeated user chores.** After one failed hypothesis, compare
  isolated, launch-selected candidates in one authorized build; automate the same
  handoff, record pass/fail, repeat the winner, then remove the trial driver.
  Confirm both opening and returning on hardware. Keep authorized `--console`
  captures alive: ending the launching process can terminate the app.

### Performance traps

- **Do not resize a collection cell's managed `contentView` to the artwork.**
  UIKit restores that view to the full cell bounds during layout. The native
  library then shrank it to exclude captions, producing two size changes per
  otherwise unchanged pass and notifying hosted SwiftUI geometry observers.
  A bounds observer with a positive control captured five successive
  `273 x 506.9 -> 253 x 379.5` cycles in the actual hosted collection.
  Keep the managed content view full-sized and lay out a separate artwork
  child. For `TVMediaItemContentView`, preserve the focused cell as its direct
  parent; captions and detail-transition geometry must still use the artwork
  rectangle. A stable-layout regression proves the size churn is removed,
  not that physical scrolling is hitch-free. The first physical original-renderer
  run after this fix still recorded `[42, 52, 42]` hitches around 24-second input traversals, with
  no active scan/listers. A separate idle window recorded a 984 ms hitch and
  a 921 ms main-actor hop; zero scan counters do not prove the whole app is idle.
- **Moving an offscreen SwiftUI host can still render synchronously.** A fresh
  post-layout-fix trace attributed 208 of 4,309 running main-thread samples to
  the library header's `setCenter` path; 82 executed nested display-list
  rendering through geometry invalidation and `run_moved_callback`. These were
  not passive graph-lock waits. Avoid assigning unidentified hosting-root work
  to the same owner: the directly attributed header share was about 4.8%, not
  all SwiftUI rendering. A clamp experiment must preserve visible movement,
  return, accessibility and native focus, and improve physical pacing before
  being adopted. The same trace included periodic cloud publication despite
  zero scan/lister counters.
- **Do not poll the whole window for a private scroll-index class.** The library's
  alphabet-rail hider previously retried a recursive hierarchy/class-name search
  every fifteen display-link ticks when no index bar matched. An exact-process
  CPU trace attributed 1,872 of 4,886 running main-thread scrolling samples to
  that path, with an even larger idle share. A native collection directly owns
  `showsVerticalScrollIndicator` and tvOS's public `indexDisplayMode`; it needs no
  polling controller. The SwiftUI fallback enforces those public properties only
  on cached ancestor scroll views. Preserve alphabet navigation and indicator
  restoration. Removing the search reduced idle work, but the first subsequent
  physical run still recorded `[51, 50, 51]` hitches: a CPU improvement is not
  proof that scrolling improved.
- **Receipt lookup must also be cheap.** Partition portable Live TV record IDs
  once on the preparation actor and reuse their parsed profile ownership while
  those IDs remain in the input. Do not repeatedly decode and re-encode every ID
  for each profile on the main actor before taking the unchanged-capture path.
  Payload edits must still invalidate content fingerprints; only ID ownership is
  cached, and removed IDs must leave that cache.
- **Avoid per-movie representative queries during scan finalization.** Resolve
  all movie-group representatives in one grouped query, including members without
  explicit filename IDs. Retain ambiguity rejection and orphan cleanup. This
  reduces the cost of a required reconciliation; it does not make a resumed or
  changed scan an unchanged scan.
- **`Task {}` inside a `@MainActor` type inherits `@MainActor`.** Its body runs on
  the main actor. Use `Task.detached` (or hop to a background actor) for heavy work,
  or you'll measure main-actor saturation and blame the wrong thing.
- **`Task.sleep` deadlines are unreliable under pool saturation** — the continuation
  needs a cooperative-pool thread, which is exactly what's starved. For a deadline
  that always fires, use a libdispatch timer (`DispatchQueue.global().asyncAfter`)
  or a `URLSession` resource timeout. (This bit the trailer cross-server search.)
- **Cancellation ≠ stopping in-flight synchronous work.** A `[weak self]` capture
  stops *retention*, not *execution*. A detached cache `Task` keeps running even
  after the caller is cancelled. Synchronous `JSContext.evaluateScript` can't be
  interrupted at all — so the only defense is to not *start* it (dwell gate) and to
  cap how many run at once.
- **Speculative work during browsing is the enemy.** Cross-server search fan-out,
  alternate-source discovery, and trailer extraction are all things done for a page
  the user may never settle on. Gate them behind a short cancellable **dwell** so a
  fast tap-through does nothing, and **bound** their concurrency so a slow server or
  a heavy extraction can't stack up.
- **Downsample artwork.** `ArtworkImageVariant` caps decode pixel size per use
  (poster 960, landscape 1200, hero 2000); only `.original` is full-res. A bulk
  decode of `.original` is a fast way to blow up memory — don't.
- **Never construct a view model (or anything heavy) inside a view-body / sheet /
  cover content closure.** SwiftUI re-invokes those closures on *every* render
  pass, and `@State`/`@StateObject` keep only the **first** value — so a
  `MyModel(...)` written inline in `.fullScreenCover { … } `/`.sheet { … }`/a
  `body` builds and **throws away** a fresh model on every render. For
  `PlayerViewModel` each throwaway also spins up a `NativeVideoEngine` at init,
  and under the player's own `@Observable` churn it compounds into a runaway
  allocation + re-render storm (see §9). Build the model **once**, off the render
  path: in the event handler that triggers presentation, or in a tiny wrapper
  view that creates it in `.task` gated by view identity. The Instances row (§2)
  is how you catch a regression of this — `AVPlayer` ≫ `Players` and climbing.

---

## 6. Case study: the navigation-churn freeze (June 2026)

**Symptom.** After scrolling a library and rapidly opening/closing a few
movies/shows, the app froze for many seconds, artwork stopped loading, and it
sometimes crashed. "It's an artwork/scroll bug."

**What the tools said.**
- Watchdog vitals during the freeze: memory climbed **96 MB → 1710 MB** while CPU
  sat at **~300%** (3 cores maxed) for ~40 s, then collapsed. Thread count stayed
  modest. So: a CPU + allocation **storm**, not a network stall, not a main hang.
- Time Profiler, aggregated **by thread**: the #2 CPU consumer was
  **`Heap Helper Thread` (~43 s of CPU)** — that is **JavaScriptCore's garbage
  collector** — alongside `JavaScriptCore libpas scavenger` and `JSC Heap Collector
  Thread`. Aggregated **by leaf binary**: a huge `UNKNOWN` (JIT) bucket plus
  `JavaScriptCore`. JavaScriptCore is pulled in by exactly one dependency:
  **YouTubeKit** (trailer extraction in that historical build). That dependency
  and extraction path have since been removed; current YouTube trailers open externally.

**Root cause.** Opening a detail page speculatively verified its trailer button by
running `YouTubeTrailerProvider.firstPlayableVideoID`, which extracted **every**
candidate video id **concurrently**; each `YouTube(videoID:).streams` spins a
JSContext that runs YouTube's large obfuscated player JS. The `StreamCache` task was
**detached from caller cancellation**, so navigating away never stopped in-flight
JS. Tap-through of several titles × several ids stacked dozens of JSContexts → the
JS heap ballooned to ~1.7 GB → the GC pinned three cores → freeze, then
memory-pressure jetsam. The "no artwork" was collateral: every core was doing GC.

**Historical fix (commit `7c06ee0`).**
- `ConcurrencyLimiter` gained a throwing `run` overload.
- `YouTubeTrailerProvider.extractionGate = ConcurrencyLimiter(limit: 1)` — *all*
  YouTubeKit extraction funnels through it, so at most one JSContext heap is ever
  live. Memory went **flat** and the GC stopped thrashing.
- `ItemDetailViewModel` delayed speculative enrichment by **0.8 s** and trailer
  JS by a further **1.7 s**. Leaving cancelled both waits, avoiding extraction
  on quick visits.

**Confirmed by the tools.** Peak memory **1710 MB → 464 MB** (steady ~137 MB),
`MAIN BLOCKED` events **many → ~1**, CPU **~300% pinned → ~110% steady**.

**Current behavior.** The **0.8 s** delay still protects speculative cross-server
discovery. The trailer action no longer runs JavaScript or waits **1.7 s**.
It checks for files and metadata links during the [detail open](feature-home/hero-and-trailers.md#trailer-source-policy).
Quick visits can start a request, but cancelling the open cancels the lookup.

**Lesson.** The label on the bug ("artwork", "scroll") pointed at the wrong
subsystem. Thread-level CPU aggregation named the real culprit (JSC GC) in one step,
and the fix was about *when/how much* speculative work runs, not about artwork at
all.

---

## 7. SwiftUI re-render storms (the second big class)

The storm in §6 was about *resources* (memory/CPU across cores). The other
recurring class is **the main thread doing too much SwiftUI work** — the app feels
laggy/janky during navigation or playback even though memory is flat and no single
binary dominates. The cause is almost always **a view body that re-evaluates far
more often, or far more widely, than it needs to.**

### How to recognise it in a Time Profiler trace

Attach to the live app (`--attach Plozz`) while reproducing, export the
`time-profile` table, then aggregate **by symbol** (Debug builds are
symbolicated, so this works):

```bash
# rank every frame's symbol across all samples
grep -oE '<frame [^>]*name="[^"]*"' /tmp/samples.xml \
  | sed -E 's/.*name="([^"]*)".*/\1/' | sort | uniq -c | sort -rn | head -40
```

It's a re-render storm (not a resource storm) when the top of that list is
SwiftUI machinery rather than your logic or a decoder:

- `specialized ... closure ... in Attribute.init<A>(_:)` — the attribute graph
  rebuilding nodes (a very common #1).
- `AG::Graph::UpdateStack::update()`, `AG::Subgraph::update`,
  `AG::Graph::propagate_dirty`, `AGGraphGetValue/SetOutputValue` — graph churn.
- `SDFLayer.updateSDFEffects`, `GlassContainer.*.shapeBounds`,
  `GlassEffectAnimatedPathSet.updateValue` — **Liquid Glass** recomputing its
  signed-distance-field per element (it does this whenever a glass view is laid
  out / focus-scaled).
- One of your own views as the top *app* symbol: `SomeView.body.getter`.

Three aggregations turn the raw samples into a diagnosis (≈20-line Python each;
all parse the same exported XML — resolve `<thread id=.. fmt=..>`/`<thread ref=..>`
to a name, the first `<frame>` is the innermost):

1. **Main vs background split.** A re-render storm is overwhelmingly on
   `Main Thread`. If 85–95 % of samples are main-thread, that's the smoking gun.
2. **Per-time-bin distribution** (bucket sample-times into 5 s bins). A steady
   non-zero floor when you *aren't* interacting means something animates/ticks
   continuously (a `TimelineView`, a 4×/sec clock); spikes only during focus
   moves mean it's focus-driven recompute.
3. **Render-path bucketing** — count samples whose stack matches `AG::Graph|
   Attribute.init` (swiftui-graph), `SDFLayer|GlassContainer|GlassEffect`
   (liquid-glass), `ShadowEffect|_shadow` (shadow), `resample|_decodeImage|
   rawPalette` (artwork decode), `commit_transaction|_copyRenderLayer`
   (CA-commit). This tells you *which* cost to attack and, just as importantly,
   **rules out** suspects (e.g. animated card shadows measured at 0.0 % here, so
   don't waste time "optimising" them).

Always also export `potential-hangs` (threshold 250 ms). Zero hangs + high main
utilisation = "death by a thousand re-renders", not one big stall.

### The fix patterns (in priority order)

1. **Scope an `@Observable` dependency to the smallest view that needs it.**
   With the Observation framework, SwiftUI tracks property reads **per view
   body**. If `BigView.body` reads a property that changes often
   (`controller.currentTime` ticks 4×/sec), the **entire** `BigView` re-evaluates
   on every change — rebuilding everything downstream (artwork, buttons, their
   `.glassEffect()` SDFs, backgrounds), none of which care about that property.
   **Fix:** move the hot read into a tiny dedicated child view so only it
   re-renders. A zero-size "sink" view that reads the value and forwards it into
   an `@Observable`/`@State` model is a clean way to confine a high-frequency
   clock (see `PlaybackClock` in `NowPlayingView.swift`).
   Continue Watching follows the same boundary: `ContinueWatchingSeriesLogo`
   owns its asynchronous logo and backdrop tones inside the overlay. Resolving
   contrast must not reconfigure the enclosing native poster; the hosted
   regression checks that boundary while preserving the overlay's geometry.
   Navigation selection bindings also keep their destination plan outside the
   getter: every rail item can read that getter several times during focus
   updates. Build the plan while constructing the binding, so SwiftUI observes
   library/layout changes there, but continue reading the live stored selection
   and entry override inside the getter.
2. **Make off-screen content lazy so Liquid Glass doesn't stay live.** A
   `.glassEffect()`/`plozzGlassCard` keeps recomputing its SDF as long as the
   view exists. Eager `HStack`/`VStack` rails inside a `ScrollView` keep *every*
   card (even off-screen) mounted and live. Use `LazyHStack`/`LazyVStack`/
   `LazyVGrid` so only visible cards pay. (This was the home nav-lag fix; the
   rest of the app already used lazy stacks.) Do **not** reach for
   `GlassEffectContainer` to "fix" it — Home/Search prove it's unnecessary and it
   can alter glass blending.
   The custom rail also defers Live TV's content factory until its first visit.
   Merely hiding it with opacity left its library-runtime refresh tasks and guide
   construction active during cold Home startup. `RetainedLiveTVDestination`
   mounts immediately when selected, keeps the same state after leaving, and
   resets with the profile identity. Hosted checks cover zero construction before
   visiting, initial standalone entry, retained state, and profile replacement.
3. **Throttle continuous animators.** A `TimelineView(.animation(minimumInterval:
   …))` re-renders its subtree at that rate forever while visible. Keep the
   interval as coarse as the effect allows and the animated subtree tiny (the
   now-playing equaliser is 4 capsules at 12.5 Hz → measured ~0.5 %, fine; a
   larger subtree at that rate would not be).
4. **Mind the `GeometryReader` + `.transition` gotcha.** Children of a
   `GeometryReader` do **not** inherit a `.move` transition — they snap to their
   final position while siblings slide. To animate such a subtree as one unit,
   keep it mounted and animate `.offset`/`.opacity` instead of insert/remove.
5. **Keep scheduling-only activity out of render state.** Home's remote-move
   handler previously wrote a `@State` timestamp used only by the share-refresh
   idle gate. A physical-TV SwiftUI causes trace linked five Home invalidations
   directly to `HomeView.lastInteractionAt.setter`; each propagated through
   `ContentStateView`, the hero, and row construction during navigation.
   `HomeNavigationActivity` now keeps that timestamp in a non-observable,
   Home-owned reference. The ancestor still records every move and delays
   watchlist refreshes; the share observer reads the latest timestamp when
   checking its unchanged 30-second idle grace. Do not make this clock
   observable or copy its timestamp back into a view's `@State`.
6. **Debouncing does not move CPU work off MainActor.** A later Home hang report
   identified `scheduleReenrich` calling the synchronous `reenrich` merge on the
   main thread. Its identity traversal repeatedly reached title normalization,
   blocking navigation for seconds even after the activity-clock fix.
   Reenrichment now merges an immutable content copy on a utility worker and
   publishes on MainActor only if its content revision is still current.
   Concurrent reloads or watch mutations force a fresh fold; a superseding pass
   or cancellation cannot publish stale results or call the old completion.
   Keep that protection when changing the worker boundary, and retain the
   order-stable merge rather than re-sorting Continue Watching.
7. **Ask only for the action a visible control needs.** The Home hero previously
   built the complete context-menu catalog just to draw its bookmark button,
   repeating provider-ownership identity lookups on focus changes. Its
   `watchlistAction` query now shares the catalog's eligibility rules but skips
   unrelated identity, provider-capability and download work when Plozz owns the
   watchlist. Membership still uses the live revision-aware cache; legacy
   provider watchlists and custom handlers retain their full-menu fallback.
   The UIKit foreground also retains its ratings hosting view and updates its
   isolated ratings state only when scores change. Focus, selection and paging
   gauge updates must not replace that SwiftUI root with unchanged badges.

### Profiling that ends in "no change" is a valid, valuable result

Sometimes the measurement exonerates the code: the decode pipeline is already
off-main, shadows are free, the hot path is intrinsic Liquid Glass that the lazy
fix already minimised, and there's no rogue loop left. **Reporting "measured, it's
clean, here's the breakdown" is a real outcome** — it stops you from cargo-culting
"optimisations" that cost readability and fix nothing. Record the numbers so the
next agent doesn't re-chase a ghost.

### Home backdrop composition and comparison controls

Home's ambient tint and hero-logo contrast consume the bitmap adopted by the
visible renderer, not another pass through the candidate artwork URLs. This
includes first-paint online choices, library fallbacks, preview/full upgrades,
and cached returns. Detail pages own separate display state; incoming carousel
slides, reflections, and inactive/outgoing owners cannot replace the current
sample. Deferred reports coalesce per owner and item, so a late report from the
previous item cannot discard the current item's pending image. Reports may
precede source activation; releasing an owner cancels all of its pending items.
Derived colors remain bounded/cached, and palette extraction stays
off-main with the existing navigation coalescing. Disabling gradients does not
disable the shared logo-contrast sample.

Plex photo requests fit inside both variant dimensions (`minSize=0`,
`upscale=0`). Clamping width alone with a portrait-shaped minimum-size request
can otherwise transfer a 5333x3000 landscape response for a 2000px hero.

For a Home/Showcase background-color mismatch, enable the existing
`PLZHEROART=1` trace for a bounded reproduction and filter `plzheroart.log` for
`palette`. `hero` events identify the image actually fronted (including preview
upgrades), `sample` events identify the image used for color extraction, `ambient`
events distinguish cached/applied palettes from stock fallback, and `mesh`
events record the actual input and theme-adjusted output RGB components.
Correlate item/reference fingerprints, the ambient cache key, and timestamps;
compare full-resolution pixel fingerprints rather than preview/full pairs.
Image fingerprints use a tiny off-main sample, and references are hashed without
exposing authenticated URLs. No diagnostic changes the artwork or colors.
Record the settled screen and input sequence before copying
`Library/Caches/plzheroart.log` from the app container. End the reproduction with
`PLZHEROART=0` on the next launch to clear its persistent tracing latch.

tvOS uses cached shading by default where it preserves the original treatment.
iOS retains analytic shading by default. These launch overrides do not change saved settings:

| Launch flag | Rendering change |
| --- | --- |
| `PLZHOME_CACHED_SCRIM=0` | Forces the original analytic shading for a control recording. |
| `PLZHOME_CACHED_SCRIM=1` | Uses the pre-rendered alpha texture where eligible (also opt-in on iOS). |

Compare cached shading against the analytic reference with the same artwork,
theme, row population, and input cadence. The shading selection never
changes the page scroll, recede distances, or 0.9/0.96-second animation choices.
Local layer-count and screenshot improvements are not proof of Apple TV frame
rate; confirm on the physical device before promoting an experiment.

`HeroLegibilityTexture` uses native-size 1920x1080 and 3840x2160 alpha assets,
not a runtime `drawingGroup`. The texture is tinted for opaque black/white in
left-to-right layouts; other tones and right-to-left layouts retain the analytic
`HeroLegibilityScrim` path. The RTL fallback preserves the platform's own leading
edge behavior, which differed between the tvOS 26 and 27 comparisons. Its fixed parameters
match Home's current leading/bottom treatment. Regenerate with
`python3 tools/generate_home_scrim.py` whenever those parameters change, and
verify with `python3 tools/generate_home_scrim.py --check` plus
`python3 tools/test_generate_home_scrim.py`.

Pinned Home navigation selects a second baked texture with the same wash, leading
strength/width, and bottom curve, extending the leading fade to the full height.
It replaces the standard texture rather than adding an overlay, blur, shadow,
or runtime rasterization. Home reads `plozzPinnedSidebarActive`, not the changing
content inset. Detail pages have no sidebar and use the original softer upper-left
corner for every navigation style. The analytic comparison and RTL/custom-tone
fallback use the same respective treatment. Native Home navigation and mobile keep the
original texture/parameters. The lower field (from 62% height) and the artwork
beyond the leading fade (42% width) are unchanged. Compact rail glyphs no longer
carry individual shadows; the expanded menu keeps its existing glass backing.

During a cinematic detail entrance, scrim opacity begins its existing 0.45-second
reveal when the artwork cover hands off, before the logo's 0.10-second pause ends.
It stays anchored inside the existing bottom dissolve; it does not use the
foreground's translation or add another mask. Late artwork/video readiness still
gates the sequence. Disabled transitions, Reduce Motion, and missing artwork
show the completed shading without a separate entrance delay.

An opaque color-fade experiment did not replace the original alpha mask: it
introduced a visible seam and differed during intermediate animation frames.
Adding rectangular clipping fixed a synthetic overdraw fixture but not the
reported device seam. The experiment and its runtime switches were removed
before landing; the accepted renderer retains the original mask.

#### Measure presentation separately from callbacks and startup

`PlozzHomeRemoteTests` can drive a bounded, repeatable Down/Up sequence against
the installed app without changing its saved settings. It requires the explicit
runner opt-in `PLOZZ_HOME_REMOTE_CAPTURE=1` and checks the actual Home hero focus
target, not merely whether the app is foreground. Reject profile-picker runs.

For native animation metrics, launch the app with `PLZPERF_ANIMATIONS=1` and set
`PLOZZ_HOME_ANIMATION_METRICS=1` on the runner. `HomeRecede` and `HomeReturn`
animation signposts cover separate 1.2-second windows around the unchanged
0.9/0.96-second movements. Read XCTest's **hitch time ratio**, not just the
display-link FPS counter. On an Apple TV 4K (2nd generation), a same-build,
12-sample comparison starting the driver 120 seconds after each launch request measured
mean Down/Up hitch ratios of 159.9/285.9 ms/s with analytic shading versus
0.0/10.2 ms/s with cached shading, both using the original alpha dissolve.
Callback counters alone had obscured this difference. The frame-count metric
returned zero on this toolchain; do not report it as a valid frame count.

Those results do **not** establish startup performance. Keep early-launch and
later-navigation measurements separate, record actual first-move timestamps and
background curation activity, and reverse comparison order. Do not wait for
background loading to finish in a test intended to cover startup. XCTest's
quiescence waits can delay input even with no explicit settling delay; verify
the actual navigation markers. An experimental prestarted-driver handshake did
not prove early input and was removed. This toolchain also returned no native metrics when the app process
changed after the test session started. Empty metrics are an invalid capture,
not zero hitches or a successful performance result.

A subsequent manually driven startup pair did overlap background curation:
first Down was at 10.9/10.4 seconds, before curation completed at 17.9/16.8
seconds (original/cached, relative to Home's first diagnostic event, not process
start). The first 20-second callback windows were similar: median smoothed FPS
59 in both, reported hitches 2.66/2.55 per second. This establishes loading
overlap, **not** a proven startup improvement or presented-frame equivalence.
Keep that limitation separate from the native animation results above.

#### Investigating a visible position jump

A temporary, passive geometry recorder sampled the hero's UIKit coordinates,
page scroll offset, content height and inset without steering focus. Its file
logger and runtime switch were removed before landing. Retain recordings as
investigation artifacts, not as production instrumentation.

A tvOS 27 capture found 40–60-point hero steps following delayed updates while
hero heights and the top inset stayed constant. A separate Time Profiler capture
showed main-thread SwiftUI/AttributeGraph work and substantial background share
scanning. Do not call every large coordinate step a layout-size change, or blame
all of it on GPU composition.

One measured source of redundant focus-time work was eager context-menu action
preparation. A deferred-content experiment eliminated unopened-menu queries in
a hosted test and opened the real menu, but its same-binary comparison did not
establish a fix for the remaining jumps. Native dismissal/focus verification
also remained inconclusive. That experiment was removed rather than mixing it
into subsequent motion comparisons.

An isolated-transaction experiment explicitly interpolated the offset before
clearing child animations; clearing the transaction around an ordinary offset
made UIKit content snap in the hosted comparison. It keeps the original native
gradient mask, because rebuilding that gradient from an interpolated start
position differed during the fade. The shared movement modifier retained for
production instead uses the original inherited animation transaction; hosted
tests compare its rendered positions, UIKit geometry and reversal.

Do not attribute improvements in an isolation-OFF control to that experimental
path. One tvOS 27 control reported zero hitches in all twelve measured Down
windows and all twelve Up windows, and was the run the viewer reported as
smoother. This does not establish the cause of the improvement, nor prove that
busy-startup cases are fixed.

A repeat with a focus assertion after every Down and Up still recorded occasional
hitches: mean Down/Up ratios of 5.8/1.1 ms/s in the control. Isolation ON measured
9.3/0.0 ms/s and more large sampled coordinate steps in that comparison, so it
was not accepted as an overall improvement. The isolated path was removed before
landing. Keep the successful cached-shading change separate from that experiment.

#### TV show detail backdrops

`HeroBackdropLayer` uses the same `HeroLegibilityTexture` and generated alpha
asset as Home on tvOS. Its fixed wash, leading/bottom edges, peak and side ramp
are identical. Only those static layers are cached: detail's own linear bottom
dissolve, series hero masks, recede/return animation, episode rail and trailer
handoff remain unchanged. RTL and custom tones retain native shading; iOS keeps
its existing default.

Use `PLZDETAIL_CACHED_SCRIM=0` for an analytic control. The layer also accepts
`prefersCachedScrim` for embedding and visual comparisons. Hosted coverage
compares the complete backdrop across themes, directions, full/short heights
and vertical offsets, including clipping of a video-like UIKit layer.

Long-show checks should use a real large episode collection, such as the
animated One Piece series. `SeriesHeroCaptureTests` verifies hero/browser focus
round trips when explicitly enabled with `PLOZZ_DETAIL_REMOTE_CAPTURE=1`.
That is functional coverage, not a performance claim: empty native timing
results and disconnected Instruments captures must not be counted as zero
hitches. Episode-count-dependent work may require separate CPU investigation.

---

## 8. Case study: the "whole app is laggy" player re-render (June 2026)

**Symptom.** Two reports: (a) the full-screen music player felt heavy, and (b)
home-screen focus felt laggy when sweeping left↔right across Recently Played /
Albums / Artists. "Everything is laggy" — sounds global.

**What the tools said.**
- Attached Time Profiler to the *live* app (`--attach Plozz`) during each repro.
  No hangs ≥250 ms in either; memory flat. So: re-render storm, not a resource
  storm.
- **Player trace:** ~11 k samples in 30 s, ~3× the player's earlier baseline. Top
  app symbol `NowPlayingView.body.getter`, with the whole player subtree
  (artwork, meta, transport buttons, equaliser, lyrics) and a lot of
  `Attribute.init`/`AnimatorState`/`FluidSpringAnimation` underneath. The body
  read `controller.currentTime` (which ticks **4×/sec**, `CMTime(timescale: 4)`)
  in three places, so the *entire* player re-evaluated four times a second.
- **Home trace:** ~17 k samples in 60 s, **90 % on the main thread**. Render-path
  bucketing: swiftui-graph 3.5 %, **liquid-glass SDF 3.4 %**, CA-commit 0.5 %,
  blit/mask 0.4 %, **animated shadows 0.0 % (ruled out)**. Artwork
  decode/resample/palette was **100 % off-main** (healthy). The now-playing pill
  did **not** read `currentTime` (no 4×/sec pill re-render). The equaliser's
  12.5 Hz `TimelineView` was only ~0.5 %.

**Root cause & fix.**
- *Player:* `NowPlayingView.body` depended on the 4×/sec clock. Moved the
  `currentTime` reads into two tiny child views — `LyricsPanel` (the lyrics column
  legitimately needs the position to highlight/scroll, so only it re-renders) and
  `PlaybackClock` (a zero-size sink that forwards `currentTime`/`duration` into
  the scrub model). The rest of the player stopped re-rendering during playback.
  (commit `be020b3`.)
- *Home:* the dominant cost was Liquid Glass SDF recompute on focus. The big
  multiplier — **eager** music-landing rails keeping every off-screen card's glass
  live — was converted to `LazyHStack` (matching the rest of the app), which
  removed the off-screen glass cost with zero visual change. (commit `6d008de`.)
  After that, the remaining glass cost is intrinsic per-focused-card recompute;
  a 60 s re-profile found no rogue hot spot left — a legitimate "it's clean now"
  result.

**Lesson.** "Everything is laggy" was two *different*, local re-render problems,
not one global one. Symbol-level aggregation (not just thread/binary) named both
in one step each: a single high-frequency property read fanning out across a big
body, and eager containers keeping Liquid Glass alive off-screen. The fixes were
about **scoping dependencies and laziness**, and the render-path bucketing was as
useful for *ruling out* the wrong suspect (shadows) as for finding the right one.

---

## 9. Case study: the "playback degrades the longer the app is open" engine storm (June 2026)

> **Historical note:** this incident predates the mpv-engine retirement, so the
> overlay readings quoted below include an `mpv <z>` column and `MPVVideoEngine`
> symbols that no longer exist. The mechanism and lesson are unchanged; today the
> Instances row reads `Players <x> · AVPlayer <y>` and the on-device engine is
> Plozzigen.

**Symptom.** Playback silky-smooth right after a fresh launch, then "slower and
slower the longer the app is open" and the more you play/browse; a full
quit+reopen resets it to smooth. Felt global. The leading hypothesis was a repeat
of the §6 JavaScriptCore storm (same "accumulates over time, restart fixes it"
signature).

**It was not the leading hypothesis.** The §6 fix (commit `7c06ee0`) was verified
fully intact on the branch — `extractionGate` caps JSContexts at 1, dwell gates
present and cancellable, no other uncapped JSContext caller. So: measure, don't
assume. The hunt then pivoted twice on live overlay readings before any code
changed.

**What the tools said.**
- **Instances row (§2)** during repro: `Players` and `AVPlayer` climbed as
  playback was retried, and crucially **`AVPlayer` raced far ahead of `Players`**
  (e.g. `Players 22 · AVPlayer 165 · mpv 25`) with **Thermal → Serious** and memory
  ~855 MB. It also **"climbed, corrected down to 2–5, then climbed again"** — so
  the instances were *reachable throwaways*, not a permanent leak (which would be
  monotonic). That ruled the bug *in* as object-churn from over-construction and
  ruled *out* both a retain cycle and the JSC storm.
- **Time Profiler, attached to the live lag:** ~36.7 k samples in 50 s (vs ~163
  when the same app was idle/frozen earlier — i.e. a real compute storm, not a
  stall). Aggregating Debug symbols: the main thread was pinned in an
  **AttributeGraph render loop** (`ViewGraphRootValueUpdater.render`,
  `AG::Graph::UpdateStack::update`, `GraphHost.flushTransactions`,
  `CA::Transaction::commit` every DisplayLink tick). The hot **app** symbols were
  `PlayerViewModel.startPlayback` → `NativeVideoEngine.load`/`MPVVideoEngine.load`
  → `handleEngineFailure` → `playResolved`, plus many `mpv_create`,
  `AVPlayer.init`, and **`makePlayerViewModel`** — construction on the hot path.

**Root cause.** `makePlayerViewModel(...)` was called **inside** the
`.fullScreenCover(item:)` content closure for both the Home and Search tabs.
SwiftUI re-invokes a cover's content closure on every parent render; `PlayerView`
keeps its model in `@State` (first value wins), so every extra render **built a
full `PlayerViewModel` — and a `NativeVideoEngine` at its `init` — and discarded
it**. Once playback was underway the player's own `@Observable` mutations *drove*
those renders, so the throwaways compounded: a self-reinforcing storm of engine
allocation feeding AttributeGraph churn feeding more renders. `AVPlayer` led
`Players` because every model builds a native engine *before* routing decides to
use mpv. Nothing was leaked — the instances were reachable and drained in bursts
— which is exactly why a restart "fixed" it and why the counts oscillated instead
of pinning.

**Fix (commit `6d6503a`).** Hoisted construction off the render path into a small
`PlayerPresentation` wrapper that builds the model **exactly once in `.task`**,
gated by the view's identity; both `.fullScreenCover` sites now pass a `make:`
factory closure that is only invoked inside `.task`, never during a render.

**Confirmed by the tools.** After the fix the Instances row sits at
~`Players 1 · AVPlayer 1` during playback instead of racing into the
dozens/hundreds; thermal and lag stay flat the longer the player is up.
Device-confirmed by Brandon.

**Lesson.** "Degrades over time + restart fixes it" does **not** imply the §6 JSC
storm — confirm the suspected cause is even live before chasing it. The decisive
signal here was the **Instances row**, not a trace: climbing counts that
*correct down* mean over-**construction** (reachable throwaways), and
`AVPlayer ≫ Players`
pointed straight at view-model construction. The fix was a one-view structural
change (build the model once, off the render path), echoing §8's theme — most
"playback/whole-app is slow" bugs are SwiftUI doing work it shouldn't, in the
wrong place or too often.

---

## 10. Case study: the player view-model retain cycle (July 2026, iOS)

**Symptom.** `Players` climbed by one per player presentation and never fell —
9 after a few opens. `AVPlayer` stayed at 0 (Plozzigen was driving playback), so
the engines *were* being released; only the view-models survived. tvOS was
unaffected.

**How it was found (and how long it wasted).** Roughly two hours went into
reading code first: every collaborator's `weak var host`, all seven engine
callbacks, notification observers, display links, the diagnostics sampler, every
`Task` capture — all correct. Then four rounds of on-device bisecting that
stripped the player's views one at a time (no `PlayerView`, no controls overlay,
no observed property reads, no `onChange`) — it still leaked, which proved no
view was responsible but did not say what was.

**The Memory Graph Debugger named it in one screenshot:**

```
PlayerViewModel → _onSubtitleStyleChanged.context
                → SwiftUI.StoredLocation<PlayerViewModel>
                → PlayerViewModel
```

**Root cause — a bug class worth memorising.** A closure stored ON a model that
reads a property of the **view struct** captures `self`. If that view holds the
model in `@State`, the model owns a closure that owns the view that owns the
model. Nothing is declared wrong, so no amount of auditing `weak` finds it.

```swift
// LEAKS: `appModel` is a view property, so this captures the whole view struct,
// including its @State box holding `viewModel`.
viewModel.onSubtitleStyleChanged = { appModel.settings.subtitleStyle.style = $0 }

// CORRECT: hoist what the closure needs, so it captures only that.
let settings = appModel.settings
viewModel.onSubtitleStyleChanged = { settings.subtitleStyle.style = $0 }
```

tvOS was immune because `PlayerPresentation` receives that callback as a
parameter from `MainTabViewSupport` rather than building it from its own state.
**"Does the other platform leak?" is a high-value early question** — a clean
platform means the shared code is fine and the shell is at fault.

### The procedure (2 minutes)

1. Xcode → select the **`PlozziOS`** scheme for iPhone/iPad (NOT `Plozz`, which
   is tvOS — the device shows "mismatched platform" if you forget) → Run.
2. Reproduce: open and close the player 2–3 times.
3. Debug bar → **Memory Graph** icon (three connected nodes).
4. Filter the left panel for the leaked type (e.g. `PlayerViewModel`).
5. Select a leaked instance: the graph draws every object still pointing at it,
   **with the owning property named on each edge**. That label is the bug.

### Supporting instrumentation (in the tree)

`PlayerViewModel` emits `vm LIFECYCLE init/deinit id=… live=N` through
`HandoffDiagnostics`. Matching ids prove whether `deinit` ever runs — the counter
alone doesn't say which instance survived. Pull the journal off-device without
Xcode (it survives relaunch):

```bash
xcrun devicectl device copy from --device <UDID> \
  --domain-type appDataContainer --domain-identifier com.thatcube.Plozz \
  --source Library/Caches/Plozz/playback-trace.log --destination /tmp/trace.log
grep "vm LIFECYCLE" /tmp/trace.log     # healthy: every init has a deinit, ends live=0
```

In diagnostic builds with handoff tracing enabled, text is appended on a utility
queue rather than rereading and replacing the journal for each event. The current
`playback-trace.log` and `.1.log`, `.2.log`, `.3.log` rotations each retain up to
1 MiB (oldest is `.3.log`). Records end at UTF-8/line boundaries and are capped at
16 KiB. Pending writes are bounded to 256 KiB / 512 records; overflow and disk
errors are reported in the `handoff` OSLog category rather than recursively logged.
Unchanged paused pipeline samples are emitted every 30 seconds instead of every
2 seconds; phase, attempt, route, audio and subtitle changes still emit promptly.

Typed playback failures (including preparation), startup timeouts and unavailable
engines also freeze the preceding trace with a session/attempt marker in
`playback-failure.log`, retaining two older snapshots as `playback-failure.1.log`
and `playback-failure.2.log`. Each is at most 512 KiB. A successful retry does not
replace these snapshots. Copy these files using the same command with the source
and destination filenames changed; missing rotations simply mean they have not
been created yet. Read trace rotations oldest to newest. Correlate failure markers
with `Library/Application Support/Plozz/Diagnostics/playback.json` for typed
failure details. These are cache files, not a crash-proof archive: queued writes
can be lost at termination and the OS can evict caches.

Offline-download diagnostics use the same gated journal. Filter `download ` for
attempts, managed-source resolution, transfer mode, Plex rendition validation,
and failures. Keys are hashed; URLs and credential assignments in error details
are redacted. Failure records include native error domain/code and one underlying
error code. The mobile catalog also records existing failed entries once when
loaded, so inspecting an earlier failure does not require restarting its transfer.
These markers do not change download retries, persistence, or network policy.

The existing in-process text snapshot remains limited to 64 KiB. This larger
local retention does not change diagnostic consent, enable persistent text in
non-diagnostic builds, or attach raw traces to Sentry/manual structured reports.

**Send to Developer** includes a separate, Release-capable
`playback.failureSnapshots` array in `plozz-diagnostics.json` (playback schema 3).
It preserves the last three failed attempts independently of the ordinary
256-event journal, with up to 64 events / 64 KiB per snapshot and a 384 KiB
combined on-disk bound. Startup failures and engine unavailability also create
snapshots; a timeout and typed failure for the same attempt share one snapshot.
Late native evidence and teardown events remain attached to that original attempt,
not the successful retry. Snapshots survive relaunch but expire after 48 hours.

Snapshots export only the existing typed playback vocabulary plus numeric
buffer, frame, bitrate and cache telemetry captured at failure events.
There is no new periodic sampling or release text logging. Session/attempt IDs
are remapped consistently within each submission; times become relative ages.
Titles, URLs, paths, credentials, engine descriptions and raw trace files are
never added. Existing crash-sharing consent and explicit submission are still
required, automatic reports are unchanged, and success still means SDK handoff
rather than confirmed Sentry receipt.

`CFGetRetainCount(self)` at teardown tells you HOW MANY owners remain (one
stubborn owner vs a race) but never WHO. Only the memory graph answers who.

---

## 11. Case study: share-scan progress + media-state feedback loop (August 2026, iOS)

**Symptom.** During a media-share update, the Settings progress bar and counts
repeatedly faded/flashed. After the directory walk appeared finished, an iPhone
16 Pro Max remained warm and the whole app felt expensive.

**Measurement.** A 30-second attached Debug Time Profiler trace recorded about
27 CPU-seconds (roughly 90% of one core), including 5.9 seconds on Main Thread.
Inclusive stack buckets were 27.7% SwiftUI graph work, 27.6% share scan/catalog
work, and 14.7% watchlist/alias work. There were no hangs over 250 ms.

**Two independent causes were active.**

1. `ShareScanStatusModel` accepted every per-item enrichment update through an
   unbounded stream and replaced its observable state dictionary for every event.
   Scheduler pauses also emitted a false enrichment finish; resume emitted another
   start, repeatedly removing and reinserting the progress presentation.
2. The shell observed alias/watchlist snapshots and responded to every mutation by
   preparing the watchlist again. Preparation fetched native provider watchlists,
   enriched aliases, and republished the observed snapshot, forming a feedback
   cycle. Idempotent alias activation also assigned an unchanged snapshot.

**Fix pattern.**

- Coalesce high-frequency progress before it reaches `@Observable` state. Keep only
  the latest scan and enrichment value per share, publish at most every 250 ms,
  flush before lifecycle completion, and fence late progress.
- A scheduler pause is not logical completion. Keep one start/finish pair for the
  whole durable backlog.
- Keep progress view identity stable; update width/opacity rather than conditionally
  replacing determinate/indeterminate bars and percentage nodes.
- Separate profile-selection observation (which may hydrate/import) from snapshot
  observation (which may only schedule debounced cloud capture).
- Deduplicate unchanged snapshots and batch an identity-index evidence wave into
  one durable write/publication.

**Regression proof.** The focused tests drive 10,000 progress events and require
one observable progress publication, require no publication after finish, require
one enrichment lifecycle across pause/resume, and require a 1,000-alias evidence
wave to persist once while an identical repeat persists zero times.

**Follow-up device evidence.** A 60-second trace of the corrected build recorded
9.3 CPU-seconds total versus 27 CPU-seconds in the original 30-second trace. The
first ten seconds contained bounded scan/catalog completion; after that, idle
bins held near 0.1 CPU-seconds per five seconds (about 2% of one core), with
nominal thermal state and no UI hangs. A separate 180-second fresh-launch trace
showed one bounded scan burst, then returned to 1.6-3.7% of one core with nominal
thermals. Its three 254-299 ms microhang intervals aligned with attach/scene
transitions rather than steady foreground UI.

That longer trace exposed one remaining lifecycle gap: share catalog work kept
running after the app resigned active. Both shells now send revisioned scene
state into the shared runtime. Inactive apps cancel and checkpoint scans, pause
the durable metadata scheduler without polling, and retain explicit forced-rescan
intent. Returning active resumes the latest phase only; stale out-of-order scene
deliveries cannot leave work paused or restart it off-screen. Tests require no
scan restart while inactive, forced closure of cancellation-insensitive active
and draining scan transports, cancellation of a running metadata slice, durable
resume, force preservation, and latest-revision wins.
