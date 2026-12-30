# Playback Engine Architecture

Plozz uses two playback engines, automatically selected per-item based on
container, codecs, and subtitle requirements. The goal is maximum format coverage
with the best possible quality (Dolby Vision, spatial audio, full-timeline seek).

On SMB, a file cursor can outlive its connection during an app switch. If an
established channel reports a disconnect, Plozz opens a new channel for that
cursor, revalidates the file, and reads the same byte range once. Cancellation,
changed files, and denied access do not trigger recovery.

## Media-share Blu-ray folders

Recognized `BDMV` folders appear as one movie in indexed libraries and normal
folder browsing, rather than one movie per `.m2ts` clip. Recognition requires an
`index.bdmv` file and `PLAYLIST`/`STREAM` directories, matched case-insensitively.
The containing movie folder supplies the title and local metadata. A source
root inside `BDMV` is supported. Standalone transport-stream files and explicit
**Browse Files** navigation retain their ordinary behavior.

All share transports use the same discovery and playback path: SMB, SFTP, FTP,
FTPS, HTTP and HTTPS/WebDAV. Play builds a bounded, credential-free manifest
(at most 4,096 files), preserving each file's representation identity. Plozzigen
selects the main playlist and plays its ordered clips; it does not select the
largest stream or concatenate every file. Files open lazily through the existing
transport resolver. One admission lease spans playback, independent readers
share teardown ownership, and cancellation interrupts pending file opens.

Folder downloads, external-player handoff and index-file warming are unsupported;
the index is never treated as an original video. This adds no decryption or
multi-angle playback. Missing, changed or unsupported disc
contents follow the playback error path.

### Original disc navigation

The profile's **Disc playback** setting chooses **Play video** (the migration
default) or **Open disc menu**. The detail Play button follows that preference;
its hold menu offers the opposite action for this play only. Direct playback
does not create a navigation session and keeps its normal resume/watch behavior.

Distribution and default local builds support native HDMV menus in media-share
BDMV folders, not Java (BD-J) menus. Java-only menus are marked unsupported, with
direct video/title playback still available. A stale or unknown menu declaration
is also checked at the native entry point before any menu video starts. Mixed
discs retain a supported HDMV top menu even when other titles require Java; an
unsupported Java first-play can be bypassed only to enter that native top menu
for an explicit menu request.
Native-only share inventories skip `JAR`, `BDJO`, backup `BDJO`, and
`CERTIFICATE` traversal. Inaccessible Java resources therefore cannot block
direct video or HDMV playback; the experimental build retains its bounded scans.
`DiscNavigation` statically links pinned libbluray 1.5.0 without optional
decryption loaders. It drives original navigation and graphics while the existing
Plozzigen adapter plays the selected playlist or its bounded play items. Separate transport cursors
retain the same account, credential revision, file identity and root allowlist.
The normal app uses the production transport resolver, not the lab's HTTP relay.
The experimental local-only BD-J implementation uses the pinned OpenJDK Zero
interpreter and libbluray's offscreen AWT.
Java graphics can open before any video is selected; authored playback then uses
the same playlist and renderer path as HDMV. Java callbacks copy and composite
their graphics before publishing on the main thread. Only one Java disc session
can own the process-wide JVM, including while an old session is closing.

Detail inspection recognizes 0100, 0200, 0240 and 0300 index layouts, including
declared BD-J top menus. An explicitly absent or unsupported menu is replaced by
its existing explanation in the Play context menu.
Unfamiliar, damaged or temporarily unreadable metadata stays unknown,
not permanently unsupported. A conservative MovieObject inspection recognizes
the tested region-register/warning-loop pattern and selects A, B or C before
first play; other programs use the device-region fallback. Manual region retries
affect only the current session, not the profile preference.

Missing opening clips permit one top-menu attempt, respecting disc restrictions.
Opening disc navigation follows the disc's authored first-play program, including
language/region setup, timed menu transitions and automatic feature playback.
Plozz does not freeze authored timers or redirect supported startup programs into the top menu.
The player's explicit menu action requests the top menu when the disc permits it;
reaching that title completes the request.
Transition diagnostics correlate directional/activation keys, playlist generations,
native navigation events and reader owners. Transport-open failures record the
error type and case without associated credential or path details, distinguishing
superseded-load cancellation from failure in the current selection.
Identical playlist, position and play-item requests share an in-flight load rather
than cancelling and reopening it. The newest native generation owns the result;
different selections and replays after completion still start a fresh load.
Startup and playlist transitions have bounded deadlines. Menu failures remain
visible with Retry, Play video, region retry and Close actions; they never trigger
automatic main-title playback, cross-source failover or server transcoding.
Directional input is ignored when there is no active authored menu.
Finite and infinite stills at the end of a playlist retain the rendered frame.
User pause suspends a finite still's timer; play resumes that timer rather than
bypassing the authored hold. Infinite stills wait for navigation input.
Playlists with stills between play items use individually opened clips and their
authored source-time intervals. Native playback establishes the actual consumer
timeline before seeking and starting, and AVPlayer's renderer-owned endpoint
holds the frame without a sampled-clock pause. If timeline correction maps an
endpoint at or beyond the finite native item duration, playback uses natural EOF
instead of scheduling an invalid out-of-item endpoint. Earlier boundaries remain
renderer-owned, with endpoints and seeks rounded to the nearest 90 kHz tick.
Repeated clips retain separate
play-item identities. Software-rendered formats cannot yet use these intervals;
that limitation is reported instead of skipping the pause or playing outside it.
Stopping a session cancels its transport and waits up to five seconds for its
native navigation queue. If shutdown is still pending, the queue keeps its
native owner alive while the player can leave or start direct playback. In the
Java experiment, this deadline does not terminate Java threads or free objects
beneath an active call.

For this initial integration, menu sessions deliberately do not update watched
or resume state: a menu's playlist clock does not identify a library movie,
especially on multi-feature discs. Direct playback retains normal tracking.
Authored primary audio/subtitle selections map playlist stream identities to
the engine's actual MPEG-TS PIDs, never its track-list order. Player selections
also update the disc VM and respect its operation restrictions. Missing,
ambiguous or separate-subpath tracks remain explicitly unavailable. When two
decoder representations share a PID (such as TrueHD and its AC-3 companion),
the already-active matching representation satisfies the disc selection.
Recovered track warnings clear independently of other track or navigation notices.
Disc choices drive the subtitle overlay without changing remembered series preferences.
The engine exposes menu state only for an active menu request; ordinary playback
must still apply its normal subtitle defaults and remembered track selections.
Arbitrary-disc compatibility and distribution readiness are not established.
Menu graphics cannot end an in-flight video-load state; authored video transitions
retain a loading indicator until their load completes. Returning from a disc menu
creates a fresh transport focus owner and re-arms the controls' idle timeout;
retired hosts cannot keep their previous focus/panel state or idle timer.
Disc menu / Disc videos lives in the existing transport button row on TV and
mobile, not in a separate floating action. It follows the row's focus and
visibility lifecycle, so it cannot take the video surface's initial focus.
The TV disc navigation surface uses a native Select button; directional input
only sends the corresponding disc arrow key, not an activation.
Mobile menu navigation centers its glass arrow/Select group separately from the
disc action and keeps the shell's single Close action. Select uses a circle.
During loading, the disc action and navigation are hidden. One loading indicator
stays mounted across mobile request resolution and native playlist transitions,
without loading messages. A background video's first frame does not finish initial
menu loading; visible menu graphics do, including an interactive language prompt.
Outside loading, navigation controls retain their layout across temporary graphics clears and
disable input until the menu is visible again. Pending menu requests keep normal
transport chrome hidden, and disc transport does not reveal itself merely because
its view was recreated during a scene change.
Taps inside the aspect-fitted menu image are mapped
to disc pixels and sent as native pointer selection/activation; taps in the
letterbox area never activate a previously selected button. Arrow and Select
controls remain available for discs that do not implement pointer input.

#### Experimental Java resource ownership

Java graphics callbacks drain temporary Cocoa objects after each event, including
on long-lived Java drawing threads. Unchanged draw/flush sequences retain the
existing composed frame instead of copying and composing all planes again.
Changed pixels, plane replacement, transparent clears and Close still update
composition; queued publications are discarded after Stop. Composition failures record the failing stage,
canvas dimensions, plane count and measured process footprint in the playback
trace; these diagnostics do not by themselves establish the allocation's cause.
BD-J networking and durable disc storage are disabled. libbluray still creates
temporary binding-unit and persistent-storage directories for disc applications.
The experimental runtime applies a shared 256 MiB **cumulative operation budget**
per disc, plus 4,096 distinct canonical write destinations. Stream, random-access,
NIO/vector/async writes, writable positions, resizing, mapping ranges, buffered
copies and extended-attribute values reserve their cost before the native operation.
Native cloning/direct-copy fast paths use the accounted buffered fallback.
Positions/ranges are conservatively charged in full, with no refunds for overwrites,
partial failures or deletion; this avoids concurrent seek/write growth bypasses.
This is not a measurement of live files or a 256 MiB physical-filesystem quota:
filesystem metadata, allocation granularity and diagnostics are outside that metric.
Write-heavy discs can exhaust the budget even with little live data. Failure
throws an exception with a one-time path-free diagnostic; authorized deletion
remains possible. Canonical permissions match path components, not sibling prefixes.
Accounting resets only before a new disc policy is installed, after successful
prior shutdown; disc code cannot reset it. The JVM has bounded
heap, metaspace and direct-memory allocations; source resource inventories and
expanded JAR entries/bytes are bounded, and archive paths cannot escape their
mount. These limits are not process isolation: Java CPU use, thread creation and
uncooperative Xlet shutdown are not hard-bounded. Incomplete Java shutdown
quarantines the runtime until app restart rather than allowing surviving disc
threads to access a later session. A quarantined native disc and its callback,
graphics and transport owners are retained for in-flight JNI calls; its Java
admission slot is not released. The disc policy stays installed while those
threads remain. This deliberately retains resources until restart rather than
risk a use-after-free; it is not bounded termination. Bundled LGPL notices are
attribution, not a conclusion that App Store distribution requirements are met.
At the next runtime initialization, cache cleanup removes only marked,
UUID-named disc caches whose process-held lease can be acquired exclusively.
Active/quarantined process caches and unmarked legacy directories are retained.
The cleanup does not inspect or remove developer build caches.

#### Native-only distribution and experimental local builds

`Package.swift` selects native-only sources by default, with no JNI implementation
or JVM loader. `PLOZZ_EXPERIMENTAL_BDJ=1` opts into the retained Java implementation
for local Debug builds only. Pass it in the environment of **both** package
resolution/build and the runtime embed phase, not just as an Xcode build-setting
argument. For command-line work, prefix the generation and `xcodebuild` commands
with that environment value; use a separate entrypoint-private package workspace
and DerivedData for experimental builds. Normal Xcode launches without that
environment remain native-only.

Normal CI builds and hosted tests use this native-only graph as well. Their
preparation does not build the experimental Java runtime or require its receipt.

Release compilation rejects an experimental package graph, even if it was cached
from Debug. The embed phase also rejects experimental Release, archive/install
actions and release-channel builds. Native-only embedding does not require a
runtime receipt and removes only its own stale `DiscRuntime` and `PlozzBDJ*.framework`
outputs from the current app bundle. No runtime setting or remote flag enables
Java. Do not distribute an experimental Debug build through TestFlight.

The distribution validator rejects Java runtime resources/frameworks and JNI/JVM
entry points, including in extensions, while retaining platform, dependency and
signature checks. These are engineering guards, not legal or App Review approval.
Native libraries still require their applicable licensing obligations to be met.

#### Experimental runtime packaging

For an explicitly opted-in local experiment, build the matching runtime first:
`tools/with-apple-build-lease.sh plozz/disc-runtime -- python3 tools/build-disc-runtime.py --sdk appletvsimulator`.
Use `appletvos`, `iphoneos` or `iphonesimulator` for the other destinations.
The builder verifies pinned downloads, checks each native library's platform,
retains licenses and records its build-input fingerprint. The app embed phase
rejects missing or stale receipts. Each native library is relinked into its own
signed `PlozzBDJ*.framework` under the app's `Frameworks` directory; native
dependencies and JVM library discovery use that layout. Even unsigned simulator
builds ad-hoc sign rewritten frameworks so arm64 loading does not use invalidated
linker signatures. Java modules, JARs, fonts and notices remain nonexecutable
resources in `DiscRuntime`. Assets remain under `.build`; do not commit generated
runtimes. `DiscRuntime/source-dependencies.json` records upstream archive URLs and
checksums, and `DiscRuntime/legal` retains the runtime, libbluray, ASM, libffi and
font notices. These files identify inputs, not a complete corresponding-source or
relinking offer.
The primary OpenJDK GPLv2 license, additional-license information and assembly
exception are also retained in `DiscRuntime/legal/openjdk`; component notice
directories alone do not substitute for those required texts.
The experimental JVM flags disable implicit null checks and reduce signal use;
they do not eliminate all runtime signal handlers. Offscreen disc graphics require
`java.awt.headless=false`.

#### Distribution validation

The archive lane runs `tools/validate-disc-runtime.py --app <archived-app>` before
upload and requires a native-only app. It checks device architectures/platforms, framework dependencies,
extension version parity, executable placement, exact process-symbol imports,
Java exclusion and the signed bundle. Its process-symbol denylist
is a project guard, not a complete list of Apple's validation rules. It does not
establish physical-device compatibility, licensing compliance or App Review
approval. Those remain separate release gates.

The following additional gates apply before any proposal to re-enable Java in
distribution; a native-only release does not inherit approval of the experiment:

- Exercise original menu selection, playback, return, repeated reopen, cancellation
  and noncooperative shutdown on both supported device platforms. Simulator
  regressions do not establish device performance or termination of arbitrary Java.
- Review the actual combined OpenJDK/libbluray/native dependency licenses, modified
  corresponding source, build scripts and applicable replacement/relinking
  obligations. Bundling license texts and upstream URLs is not legal clearance.
- Supply written App Review notes that explicitly describe disc-provided Java
  execution by a bundled interpreter, disabled disc networking, temporary storage,
  resource limits and the restart-required quarantine. Do not call Java metadata.
  Apple's downloaded-code rules remain a review question, not an engineering pass.
- Provide an isolated read-only share containing the original red/blue test disc
  generated by `tools/generate-bdj-test-fixture.py`, with exact connection and menu
  steps for the production app. Use review-only access, not an internal test account
  or a commercial movie. Verify that access and the same archived app before
  submission; this document does not authorize submission or publish credentials.

The native **Play video** fallback opens the automatically selected feature.
**Disc videos** opens a native playlist list from the menu actions, menu failure
screen, or direct-play overlay. An independent native reader enumerates playlist
information without starting either disc VM, with limits of 1,024 playlists,
2 MiB per playlist and 16 MiB combined playlist metadata. Entries show playlist
identity, duration and chapter count; they do not guess feature or extra names.
Selection is bound to the exact source and playback attempt, stops the previous
navigation session, and restarts direct playback at the selected playlist.
Manually chosen playlists suppress library watch/resume reports, automatic next
episodes, library skip markers and subtitle downloads, and remembered series
track changes. Old library chapters, runtime and trickplay do not carry across.
Returning to **Play video** restores the ordinary feature path. These UI strings
remain subject to design approval and the normal reviewed localization gate.
The authored Java hosted test covers menu-only startup, both selected videos,
pause/resume, top-menu return, end-of-media callbacks and repeated sessions.
Run it alone with `TEST_RUNNER_PLOZZ_BDJ_SHUTDOWN_CHECK=1` to also exercise a
bounded interruption-resistant fixture thread and refusal of subsequent Java
sessions. That opt-in case intentionally quarantines its test process.
Private-disc acceptance on tvOS Simulator also covered an original Java language
selector, UHD feature playback and pause/resume, the original top menu, and its
Play action returning to the same feature with continued video progression.
That is evidence for the exercised disc and paths, not universal compatibility
or physical-device performance. Private disc contents are not included in CI.

On supported non-disc server items, the Play button's hold menu also offers
installed external players through **Play in**. This is a one-play override, not
a change to the saved external-player preference; it retains the selected source
and version and uses the existing authorization, launch and fallback path.

On Apple TV, Native Player receives the embedded title of the selected direct-play
MKV when Plozz can read it from the first 64 KiB within 750 ms. Untagged files,
unreadable headers, and servers that ignore byte ranges keep the original filename
(or the library title if the provider has no filename). Manifests, converted
streams, and other external players keep their existing titles without a probe.

The hosted `testNativeHDMVFirstPlayAndTopMenuUseProductionTransport` uses original
synthetic navigation metadata generated by `fixture.create_hdmv_metadata` in
`tools/disc-menu-lab/fixture.py`, sharing the existing red/blue test clips. It
checks native playlist selection, rendered video and a top-menu transition;
it is not evidence of authored interactive graphics or commercial-disc support.
Companion hosted regressions cover a missing opening stream with backup CLPI
metadata, finite-still pause/resume, infinite-still menu transitions, and
two-way audio selection with deliberately reversed playlist track ordering.
Repeated-clip regressions cover an intermediate finite still, a final infinite
still, and a 42-millisecond second item beginning at the fractional 2.002-second boundary.
The navigation clock starts only after video presentation and rounds to 90 kHz
ticks; independently rendered items keep that clock inside their own interval
rather than seeking the disc VM into an adjacent item.
External playback delivers authored play marks from that presentation clock,
including menu-reveal cues whose timestamps share an earlier indexed keyframe.
Byte reads and presentation updates share one mark cursor to avoid duplicates.
Explicit seeks skip passed cues and rearm later cues for replay; natural clip
transitions deliver the outgoing boundary before synchronizing the next clip.
Native regressions cover exact cue times, duplicate ticks, invalid clocks,
end-boundary cues, forward seeks, and backward replay without rereading video.
An explicitly configured private-disc
inspection also exercises original menu graphics and a held video frame through
the production transport and playback adapter; its opening-Menus mode verifies
the initial menu reveal before movie playback and menu return. It is opt-in,
not part of CI.
The multi-audio source is an original generated color/sine clip from
`tools/generate-bdmv-test-fixture.py`; `fixture.create_hdmv_metadata` produces
its alternate playlist and clip information when that clip is present.

Jellyfin/Emby, Plex and Silo remain server-managed libraries: Plozz consumes their
item identities and negotiated playback sources, not their underlying directory
trees. This change does not merge unrelated server-provided M2TS items or claim
to repair a server's own disc indexing.

`Fixtures/bluray-test-pattern` contains original generated color/sine clips and
synthetic MPLS playlists, with no copyrighted movie content. The main playlist
joins two eight-second clips; a longer unrelated clip catches largest-file
selection mistakes. Hosted WebDAV tests cover rendering, the 16-second timeline,
cross-clip seeking, second-clip resume and teardown, and assert that the unrelated
clip is not fetched. Regenerate into a **new** directory with:

```bash
python3 tools/generate-bdmv-test-fixture.py --output /tmp/plozz-new-bluray-fixture
```

## Media-share disc images

Media-share folder browsing and indexed libraries recognize `.iso` files
case-insensitively. Classifier version 16 forces one complete directory rewalk
for existing catalogs, including unchanged leaf folders, without resetting
external metadata enrichment. ISO items retain the same path-based identity
and credential-scoped network-file locator as other share videos.

Plozzigen detects decrypted DVD-Video and Blu-ray images through the existing
random-access `TransportIOReader`, with no forced ordinary-container hint.
The engine selects the main title by default. WebDAV still requires validated
byte ranges and stable representation identity; external HTTPS delivery never
receives the share's credentials.

WebDAV advertises efficient 32 MiB reads to the shared transport reader.
Scattered reads start with a 64 KiB window (or the caller's larger request);
contiguous window exhaustion grows read-ahead fourfold, capped at 32 MiB and
the file's remaining bytes. Cached seeks stay local; random misses and cloned
readers start small again. This avoids fetching megabytes for tiny disc probes
and amortizes HTTP latency during sequential playback.
Transports using the default preference retain 4 MiB windows assembled from
requests no larger than 1 MiB. Range and representation checks are unchanged.
Demand-only adaptive buffers are released before replacement.

Adaptive readers also retain up to eight previously validated windows no larger
than 256 KiB each (2 MiB total) for alternating disc-directory probes. This also
retains naturally grown 256 KiB metadata windows instead of rereading smaller
regions within them; it does not fetch additional bytes. Cache hits
refresh recency; misses evict the least recently used window when full. Large
sequential windows are never added to that cache. It is local to the reader and
its pinned source lease, starts empty in clones, and is released on close.

Once half of a large adaptive window (at least 16 MiB) has been consumed, the
reader may fetch **one** next window, capped at 32 MiB and EOF. It overlaps
network work with consumption rather than splitting a window into concurrent
HTTP requests. Each WebDAV window uses one validated range; its full
representation, range and body-length checks still precede delivery to the
demuxer. The demand read adopts the pending window instead of requesting it
again. Sparse probes and default-size transports do not speculate.

The current and pending windows retain at most 64 MiB of logical payload per
adaptive reader, plus up to 2 MiB of probe cache. This is not a process/peak-memory
cap: clones, HTTP, decoder and HLS buffers have their own memory costs. Stopping
consumption can leave up to one unused 32 MiB window; no further work is started
until the consumer advances. Seeks within the current or pending window preserve
that same read: cached back-and-forth probes must not cancel and refetch it.
Seeks outside both windows, explicit cancellation and close cancel it, and lease
shutdown drains it. A failed pending window
returns an error, not EOF or an implicit retry; cancel or a seek outside that
cached/pending region resets it.

HTTP 429 responses establish a cooldown in the affected ephemeral HTTP session.
`Retry-After` accepts delta-seconds or an HTTP date; absent/malformed hints use
five seconds. New calls during that interval fail with the same terminal 429
classification without making a request, queuing sleepers or retrying
automatically. Existing in-flight requests are not retried. The cooldown does
not cross account/session boundaries or block DAV metadata just because a
separate anonymous delivery origin was throttled.

The full media-probe budget and default sealed HLS segment delivery remain
unchanged; shortening analysis without track-completeness checks can lose sparse
audio/subtitle tracks.

Known ordinary network-file containers (MP4/MOV, Matroska/WebM, MPEG-TS and AVI)
skip ISO/UDF signature reads through Aether's `discImageProbeEnabled` contract,
including independent readers and detail probes. ISO and unknown containers
retain disc recognition. This changes neither container/track analysis nor
transport identity, range, redirect or credential validation.

For known ordinary containers, a demand of at least 256 KiB within the final
4 MiB coalesces the remaining tail, still capped by the transport's preferred
request size. This avoids growing through several requests for a trailing MP4
index. Up to eight 256 KiB probe windows retain the header across that seek,
avoiding a second header download. Resuming at a cached ordinary-container
window's end continues the existing fourfold read growth, rather than inserting
another small request after the index seek. Random misses and independent readers
still start small. This can fetch bytes earlier than needed, but retains the
existing window limits and cancellation behavior. Small/disc probes keep their existing sizing policy.
The tradeoff is up to 4 MiB fetched for a partially consumed tail and up to
1.5 MiB more retained probe payload per reader than the original 64 KiB cache; cancellation,
clone independence and validated complete-window delivery remain unchanged.

WebDAV playback sources at least 256 KiB combine the mandatory range probe with
the initial 256 KiB media window. The full prefix is validated and retained by
the source lease, avoiding another header request; it adds at most 256 KiB per
source and can fetch unnecessary bytes when opening elsewhere. Small files and
GET-only identity discovery retain the two-byte probe. Accepted password
challenges are reused only inside the exact ephemeral account/revision/origin/
trust/role session; anonymous delivery remains separate. Origin revalidation,
complete-response validation and server authentication refusals remain enforced.

Detail-page WebDAV preparation retains one exact file, not a row, season or
collection of versions. Its provider locator path omits playback sidecar
discovery/materialization and watch-state work. It opens the ordinary
representation-bound source without taking playback admission. MP4/MOV and
Matroska/WebM retain up to 8 MiB from the beginning and 4 MiB from the end,
without overlapping those windows. ISO and other formats retain up to 4 MiB
from the beginning and do not blindly fetch a container tail.

ISO and nonzero resume positions additionally use Aether's bounded
`prepareSource` operation through a borrowed reader. It discovers disc extents
and timestamp origins through the engine, seeks to the actual presentation
position, and traverses two seconds of compressed video/audio coverage for
ordinary containers or four seconds for a disc's native HLS startup segment.
It neither creates a player nor decodes video. Packet-level coverage is not a
decoded-frame, complete-track-inventory or cache-residency guarantee. The
normal playback open remains authoritative; its stream analysis is unchanged.
Preparation alone limits analysis to 2 MiB and two media seconds without opening
decoders. Recognized discs with a declared title duration also warm the native
duration-estimation reads through the disc adapter, within the same budgets;
arbitrary container tails are not substituted for those reads.
If a DVD seek exposes only a late keyframe, preparation may seek at most two
seconds earlier once, reset its coverage evidence and retry the unchanged target
window. Packet/input/time budgets remain cumulative; Blu-ray seeking is unchanged.
Default audio selection during decoder-free preparation can differ from playback
selection. Preparation does not change the user's audio preferences or promise
coverage for the ultimately selected track.
Closing the borrowed reader drains its work without consuming the single-use
playback reservation.

The source cache retains at most 64 ranges and 40 MiB of payload (64 MiB for
ISO), including the opening and optional tail windows. Ordinary initial starts retain only their
opening/tail bytes. This is in addition to
the existing 256 KiB opening probe; these are source-level buffers, not decoder
or process-memory limits. Full caches do not evict or grow; publication freezes
the cache so subsequent playback reads cannot add to it. Native preparation
allows at most 28 MiB of reader input (48 MiB for ISO), 4,096 packets, 4 MiB per packet and
20 seconds (30 for ISO) inside the overall 30-second deadline. Reader input is not a
wire-byte cap: validated read-ahead can fetch unused bytes, while repeated
cached reads still count as input. Preparation read-ahead is capped at 4 MiB,
including clones. Incomplete native coverage fails preparation rather than
being labeled complete. No incomplete HTTP response becomes readable.

During playback, prepared-source demand reads preserve positive short cache
boundaries. They do not wait for an uncached remainder merely to fill a larger
adaptive window before delivering already-validated bytes to the demuxer.
HTTP(S) playback uses two independently validated response slots of at most
8 MiB each, shared across the reader and its clones, plus at most 2 MiB of small
probes. A complete response can be consumed while its successor is still loading;
partial HTTP bodies are never exposed. Other transports retain the normal
32 MiB steady-state read-ahead limit. Cancellation must drain a response before
its slot can be reused. These bounds exclude the source's prepared cache and
the engine's decoded-frame and packet buffers.
The engine's software consumer also services parked video on a bounded 20 ms
wait while its producer is blocked on source I/O. It does not lower the existing
125 ms video lead or 250 ms clock scheduling requirements, enlarge buffers or
treat a servicing deadline as end of stream.

Play must still obtain its ordinary provider request and playback admission.
Only an exact locator and current account/credential/trust/session match can
consume the preparation, after fresh DAV identity and size validation. The
delivery URL and conditional-read validator remain fixed; authorization or
representation failures are not hidden by reopening or serving stale success.
Unprepared and prepared startup are separate measurement populations. Preparation
time, whether the reservation was actually consumed, renderer readiness and
subsequent playback-clock advancement must be reported separately; a ready
callback alone is not a displayed-frame measurement, and clock advancement is
not proof that additional frames reached a physical display.
The hosted live benchmark checks a full minute of advancing playback immediately
after startup and again after seeking, so a quick first frame followed by a stall
does not pass.
Preparation does not guarantee a startup deadline: fresh provider metadata and
DAV revalidation remain on the Play path, and continued playback still needs
sufficient source throughput. Increasing preparation coverage cannot compensate
for an unavailable server or an arbitrarily delayed range response.

Share sidecar discovery lists the video's parent once and visits only advertised
`Subs`/`Subtitles` folders, using their actual casing. An unlistable parent retains
the legacy folder-name probes; ordinary optional-listing failures are logged,
while cancellation stops discovery. Own-folder exact-stem matching, dedicated
folder boundary matching and extras' exact-stem rule are unchanged.
For WebDAV, the same fresh, request-local parent listing also supplies the playback locator
when it contains exactly one matching physical path with a file size and strong
ETag or modification time. Missing, incomplete or ambiguous entries retain the
ordinary opening-stat fallback. This avoids a redundant metadata round trip,
not the final source-open/prepared-claim revalidation. Listings are never reused
across Play requests, and detail preparation still does no sidecar discovery.

External WebDAV playback opts into `MediaTransportExternalPlaybackFileSystem`;
it never converts a network-file locator into a guessed URL in the app shell.
The WebDAV adapter reuses ordinary opening metadata, representation/size checks,
root-safe URL construction and a two-byte range probe without prefetching media.
Under system TLS trust, anonymous URLs and configured password authentication
can be handed off to supported players. The transport, not the app shell,
adds percent-encoded credentials to an exact-origin URL for Native Player,
Infuse or VLC. This follows the existing configured-HTTP LAN policy; it does not
permit HTTPS downgrades. Custom templates cannot opt into password handoff.
Infuse and Native Player accepted unreserved ASCII and raw `+&=!$'()*,;` password
characters in physical playback-link probes, but rejected colon and escaped
characters (including `@`, `/`, `?`, `#`, `%` and non-ASCII text). Keep legal
punctuation raw inside the media URL and encode that entire URL once into the
app-link query; overencoding the password also fails. Incompatible passwords
cannot use this direct handoff; VLC retains
standard escaped userinfo. Additional Basic-authentication probes confirmed
that both tested players sent percent-escaped passwords literally instead of
decoding them. Native Player's documented short link did not change that result;
anonymous bootstrap redirects did not provide a working alternative in either
player. A separate, explicitly admitted iOS file-streaming fallback is described
below; there is no user-hosted relay requirement.
If the delivered media still needs Digest-only policy, bearer/custom headers
or a certificate pin, it cannot use direct handoff; those requirements are
never dropped.
Server-issued HTTPS delivery redirects retain isolated anonymous sessions;
share credentials are never added to independently readable delivery URLs.
Same-origin HTTPS delivery grants are also checked in an isolated anonymous
session with a conditional two-byte read against the already-probed validator
and size. This avoids unnecessarily exporting a reusable password, and lets
header-authenticated or receiver-incompatible logins resolve independent media.
Only a 401 permits falling back to an already-supported password contract;
changed representations, redirects, authorization failures and other errors
are not hidden behind that fallback.

A pinned DAV origin can resolve a foreign HTTPS delivery grant: the original
metadata and GET still enforce its pin, while the independent delivery uses
system trust. Direct playback or anonymous redirects returning to the pinned
origin cannot use direct handoff; no pin is removed to make a connection work.
Media and matching SRT URLs are ephemeral and excluded from callback receipts
and logs. Callback
resource digests omit userinfo so a sanitized return URL still matches, while
nonce, profile, account and credential-revision checks retain ownership.
VLC also accepts plain FTP files and SRT sidecars through its stream action.
The transport revalidates the selected file and bounded byte access, retains the
configured port, and uses `//absolute/path` to avoid VLC resolving a different
file under the login directory. Anonymous and URL-unreserved ASCII password
credentials are enabled; FTPS endpoints, TLS requirements and pins never become
plain FTP. See [the FTP contract](../Sources/MediaTransportFTP/README.md#external-playback).

Other share transports need the app-owned handoff below; without it they keep
their built-in path. Disc folders and conversion policies remain internal.
An external player cannot renew an expired server-issued URL.

### App-owned network-share file handoff

On iOS/iPadOS 26, unsupported direct delivery can opt into a loopback-only
file server backed by `MediaTransportNetworkFileResolver`. WebDAV, SMB, NFS,
SFTP and FTP/FTPS all reuse their registered transport; no parallel authentication
implementation is introduced. Source leases retain existing
credential/trust revisions, representation validation and playback admission.
SMB signing, SSH host keys/private keys and FTPS certificate policies stay with
Plozz's transport rather than being dropped to satisfy a receiver's URL interface.
The provider keeps the exact selected locator when direct delivery is
unsupported; permission, authentication and changed-source errors are never
converted into successful local delivery. SRT sidecars remain typed locators
and stream without copying files into another app.

The runtime waits for a started `BGContinuedProcessingTask`, not merely a
successful submission. Submission uses the immediate-or-fail strategy, and
admission has a five-second deadline. There is no background-audio workaround.
Missing admission keeps playback internal; tvOS, older iOS and custom URL
templates never opt into this capability.

The endpoint binds only `127.0.0.1`, exposes opaque per-session resource paths,
and accepts only GET/HEAD for the authorized file set. Exact Host and path
matching, bounded request headers, eight concurrent connections, 30-second
connection inactivity limits and single byte ranges prevent arbitrary upstream
requests. Transport-aware reads are capped at 4 MiB per connection (32 MiB of
application payload across eight connections, excluding transport/system
buffers), then written in backpressured 256-KiB pieces. This avoids paying an
upstream HTTP round trip for every socket write without buffering whole videos. Neither
credentials nor the endpoint URL enter callback receipts or logs. Ordinary
provider-supplied loopback URLs remain rejected: link construction accepts only
the exact URLs belonging to the runtime's live session.

Terminal source/authentication/trust failures revoke the whole capability rather
than leaving an unusable source and execution grant alive. Client disconnects
and transient timeouts do not terminate the playback session.
Background expiration, new playback, account/profile changes, matched callbacks
and foreground return revoke the endpoint and drain source cursors. Every
chunk also checks current ownership and the execution grant. A session is
bounded to 24 hours. System activity progress counts unique byte ranges served;
seeking does not double-count, and bytes delivered never update watch state.
Only the existing validated external-player callback can report playback
progress.

The OS can still expire admitted work, and the user can cancel it. This is not
a full-film execution guarantee. Regression coverage exercises real loopback
range/HEAD requests, short reads, cancellation, ownership and grant rejection;
physical iOS external-player playback and long-duration system background
admission remain unverified. The earlier Apple TV probes below validate direct
password handoff only, not this new path.

Physical Apple TV probes with disposable LAN HTTP fixtures verified Basic and
Digest media retrieval and rendered video in Infuse 8.5.9 and Native Player
2.0.1. Both fetched authenticated SRT sidecars; rendered SRT was observed in
Infuse only. These probes are not HTTPS, certificate-pinning or iOS evidence.
Other share transports retain opening-stat metadata; their directory-listing and
file-stat representations need not carry the same precision or completeness.

The opt-in hosted `testExplicitLocalISOPlaybackWithLatency` uses a synthetic ISO
staged in the owned test host's caches directory, selected by
`PLOZZ_WEBDAV_LOCAL_ISO_FIXTURE` (a filename only). The optional
`PLOZZ_WEBDAV_LOCAL_START_POSITION` selects a nonnegative resume position.
Its loopback-only server reads bounded chunks from the file rather than retaining
the whole image. GET responses wait 250 ms before headers and 10 ms before each
64 KiB body chunk (6.25 MiB/s nominal per connection, before scheduling overhead).
The test requires the actual `localHLS` route and enough duration for both
minute-long continuity windows; software fallback does not satisfy this workload.
Request counts and sent body bytes expose extra I/O. This is a controlled
per-connection delivery model, not shared-link bandwidth or physical-device proof.
The companion `testExplicitLocalContainerPlaybackWithLatency` accepts an MP4 or
MKV filename through `PLOZZ_WEBDAV_LOCAL_CONTAINER_FIXTURE`, under the same
delivery schedule and continuity checks, without forcing a particular engine
route. The reported route remains part of the evidence. I/O snapshots at Play,
first render and teardown separate startup requests/bytes from later playback.
`playToFirstRenderedFrameSeconds` includes provider work before engine load;
`startupSeconds` additionally requires at least 0.5 seconds of clock advancement.
Set `PLOZZ_WEBDAV_AGGREGATE_BANDWIDTH=1` for concurrent-read comparisons.
One shared pacer then grants a body-chunk slot every 10 ms across all responses,
instead of granting that rate to each connection. A slot carries at most 64 KiB;
short metadata/final chunks conservatively consume a full slot. Header latency
remains per response. Keep this mode identical for baseline and candidate:
additional connections must not manufacture additional source bandwidth.

For an early-Play scenario, set `PLOZZ_WEBDAV_DETAIL_PREPARATION=1` and
`PLOZZ_WEBDAV_DETAIL_PLAY_DELAY_SECONDS` to `2` or `3`. The hosted benchmark
uses the production detail coordinator, including its 750 ms dwell, and invokes
the normal handoff without waiting for preparation to complete. Its timer starts
at that Play action, including cancellation/drain and ordinary provider work.
It reports readiness at Play and actual reservation consumption; an incomplete
preparation cannot be relabeled as a prepared start. Set
`PLOZZ_WEBDAV_REQUIRE_SUBTHREE_START=1` for an additional sub-three-second
assertion, including when Play falls back to a cold open. Matched baseline
comparisons need not enable that stretch target. This models the
already-resolved detail's lifecycle, not full UI navigation, artwork loading or
physical remote/touch input. Runs without the delay still wait for complete
preparation and must not be used as evidence for this early-Play scenario.
Both app shells retain a pending preparation ticket and request interruption of
optional warming at Play, preserving complete validated ranges without waiting
for the entire warmup. The hosted `PLOZZ_WEBDAV_EARLY_HANDOFF=1` mode exercises
that path; omitting it retains the older completed-reservation comparison.
Ticket registration is not readiness: the benchmark snapshots the
warmup outcome before handoff and reports the sealed outcome and actual
consumption after resolution. Interrupted warming must never be reported as
complete native coverage.
An explicit native preparation budget limit, end-of-source or unavailable seek
discards and drains the reservation before ordinary playback opens afresh.
Waiting for that reservation still reports incomplete preparation, never ready
coverage or a consumed source. Transport timeouts and actual read, authorization,
trust and representation failures remain failures; they are not hidden by this
optional-preparation fallback.
The range pipeline requires an
HTTP(S) transport identifier from the resolved source's pinned session at reader
creation, not a second account lookup. DEBUG benchmarks may set
`PLOZZ_WEBDAV_RANGE_PIPELINE=0` to compare the old reader; Release builds always
use the bounded pipeline for eligible sources. Compare this separately and together with early handoff,
using the same aggregate bandwidth cap rather than per-connection throughput.

Related upstream designs separate request sizing from buffered consumption:
[FFmpeg HTTP](https://github.com/FFmpeg/FFmpeg/blob/b7e835e06913e4374a4567003fe8c75cebfffb98/libavformat/http.c)
supports separate initial/steady request sizes and short-seek read-ahead;
[VLC prefetch](https://github.com/videolan/vlc/blob/11bcb6f56d59b43cf589556f426c7a5cbd460fdd/modules/stream_filter/prefetch.c)
uses a bounded producer/consumer buffer; and
[mpv demux](https://github.com/mpv-player/mpv/blob/dde0671072723c311df874a32dc4e48b5197ca62/demux/demux.c)
keeps bounded forward/backward packet caches.
[Kodi's HTTP reader](https://github.com/xbmc/xbmc/blob/af9ff93d022fedceaff6b5a256b3a8345f4263d5/xbmc/filesystem/CurlFile.cpp#L1482-L1508)
retains old read state across seeks. These are architectural references,
not measurements of those players on Plozz's test service or copied implementations.

This does not add CSS/AACS decryption, disc menus, BD-J, multi-angle playback,
or a disc-title picker. An ISO extension alone does not guarantee a supported
video disc; unsupported or encrypted images follow the normal playback error
path. No full image download is required.

`WebDAVDiscPlaybackHostedTests` exercises the production folder browser,
playback request, WebDAV adapter, source resolver, and displayed video frames,
including forward/backward seeks. Its ordinary test serves an original ten-second
MPEG-2 test pattern in a DVD ISO over loopback WebDAV. The fixture contains no
third-party media and was generated with the commands below. A separate MP4
fixture exercises ordinary-container playback through the same path.
Matroska and DVD fixtures also open fresh engines at a nonzero start position,
checking that the first ready video position is near the requested resume point
before measuring continued progress. These are resume loads, not post-load seeks.

```sh
mkdir -p /tmp/plozz-disc-fixture/VIDEO_TS
ffmpeg -f lavfi -i 'testsrc2=size=320x240:rate=25' -t 10 -an \
  -c:v mpeg2video -g 12 -q:v 8 -f vob /tmp/plozz-disc-fixture/VIDEO_TS/VTS_01_1.VOB
hdiutil makehybrid -iso -udf -default-volume-name PLOZZ_DISC_FIXTURE \
  -o dvd-test-pattern.iso /tmp/plozz-disc-fixture
```

The separate live test is opt-in: pass JSON in the test process's
`PLOZZ_WEBDAV_PLAYBACK_JSON` environment variable, or set
`PLOZZ_WEBDAV_PLAYBACK_INPUT` to a private JSON file (or `cache:<filename>` in
the test host's cache directory) containing `baseURL`, `username`, `password`,
`relativePath`, and one to three `seekPositions` in seconds. Optional `startPosition`
defaults to zero; supply a finite nonnegative position for a fresh-engine resume
measurement. No server watch state is written. Use a credential-free
HTTPS base URL and a media file or decrypted ISO the tester is authorized to
access. For file input, use a tester-owned file with mode `0600`, outside Git.
For environment input, load credentials only for `test-without-building`, not
build commands that could dump their environment. Remove staged simulator
credentials after the run. Missing configuration skips only that live test;
it is not evidence of remote playback. Each load/seek has a 120-second deadline
and frame/progress waits are bounded separately. Preparation and engine-load
timings are reported separately; the combined metric ends after rendered video
has progressed beyond 0.5 seconds after the requested start position, not at the
first decoder output. Resume coverage also requires the first ready video
position to fall between one second before and five seconds after that position.
After the final seek, the live test observes another 60 seconds and requires
more than 58 seconds of playhead advancement. This is a bounded continued-playback
check, not proof of complete-film playback or physical-device frame smoothness.

## Embedded container chapters

`VideoEngine.chapters` contains normalized chapter starts on the engine's ordinary
seek timeline; `onChaptersChanged` publishes optional metadata that arrives after
load. Plozzigen maps AetherEngine's `mediaChapters` after the normal source probe,
including authenticated/custom-reader sources, without opening another reader.
Native playback loads AVAsset chapter metadata off the startup path using the
same asset and authorization as playback. It cancels and fences that task by load
generation and current player item. Both engines clear chapters on replacement
and stop; the player separately rejects outgoing-engine/load callbacks.

Server chapters remain preferred over embedded metadata. This fallback reads
container chapters, not disc-title-relative chapters or generated scene markers.
Original six-second synthetic fixtures in `Tests/EnginePlozzigenTests/Fixtures`
cover MP4/native, MP4/Plozzigen, MKV/Plozzigen, seeking, and replacement by a file
without chapters. Generate them with:

```sh
cd Tests/EnginePlozzigenTests/Fixtures
ffmpeg -f lavfi -i 'color=c=navy:s=160x90:r=10:d=6' -i chapters.ffmetadata \
  -map 0:v -map_metadata 1 -map_chapters 1 -c:v libx264 -preset ultrafast \
  -pix_fmt yuv420p -g 10 -movflags +faststart chapters.mp4
ffmpeg -i chapters.mp4 -map 0:v -map_chapters 0 -c copy chapters.mkv
ffmpeg -i chapters.mp4 -map 0:v -map_chapters -1 -c copy -movflags +faststart no-chapters.mp4
```

## IPTV live streams

The [IPTV troubleshooting history](iptv-history.md) links earlier routing,
redirect and cancellation repairs, including approaches that later changed.

IPTV playlist URLs can declare live output as `ts` or `m3u8` while publishing
extensionless channel URLs. The provider carries that declaration into its
encrypted loopback URL without changing the upstream address or opening an
extra probe connection. This keeps declared MPEG-TS on the ingest/remux path
instead of the HLS-only native bypass. Explicit stream extensions take
precedence; the hint never applies to movies, episodes, or HLS child resources.

When neither an extension nor a declaration identifies an HTTP live stream,
`PlozzigenLiveSourceProbe` examines a bounded response prefix before choosing the
route. HLS manifest bytes identify a playlist; three framed
MPEG-TS sync bytes select ingest even with a generic MIME type. Undetermined
non-playlist bytes use Aether's container probe, not its HLS bypass. This adds one
sequential, cancelled-after-inspection GET for opaque addresses, with a 1,024-byte
format-identification cap and 15-second deadline. A watched channel with local
rewind on (or a tvOS guide preview preparing that role) can also inspect up to
512 KiB per playlist, at most a master and one rendition. Clear rolling TS uses
ingest unless the provider already offers the full 30-minute rewind horizon
beyond holdback. When the authenticated relay
already has a fresh rewritten root manifest, the probe uses those bytes without
issuing another root GET. If preconnect finishes while that GET is in flight,
the probe uses the published bytes when the relay sends its headers, instead
of reading the playlist byte by byte again. For a master, the probe may read the
selected rendition. The authenticated relay hands a small, clear rolling media
playlist to the player's first full GET of that exact rendition for up to one
second. Later refreshes, byte ranges, keys and segments still go upstream.
The probe never buffers an entire live stream.
The authenticated proxy serializes this request with subsequent root playback;
redirected account headers remain origin-scoped. Stops and replacement loads
cancel the inspection, and HTTP refusals remain typed rather than triggering
decoder retries. Declared raw streams and on-demand playback skip this inspection.
The live IPTV relay streams finite, identity-encoded HLS child responses with
their original content length, including byte ranges. Live roots and child bodies
with unknown or encoded lengths keep chunked transfer.

Authenticated IPTV relay refusals are retained by exact loopback URL for the
current live attempt. This preserves HTTP 451 access restrictions, authentication
rejections, and rate limits when native playback reports only a generic load
failure. Teardown removes the registry entry; the current engine can retain its
evidence until that attempt ends. Recoverable request failures are not latched
as terminal engine errors. The relay does not automatically retry a provider
refusal or substitute an unadvertised stream format.

Single-channel Live TV requests Aether's fast join when the buffer is Automatic,
including when local rewind is on. On tvOS, probed SDR H.264 in raw MPEG-TS
takes the direct sample-buffer route. Other codecs keep their normal routing,
including native playback for Dolby Vision Profile 5. iPhone and iPad keep
automatic routing so a native-capable channel can send video over AirPlay even
when the receiver is selected after tuning. With rewind enabled, the direct host
plays from its bounded packet ring rather than waiting for loopback HLS segments.
If the ring runs dry before building its normal audio lead, the first refill can
resume at the rewind-off startup threshold. Later stalls keep the DVR policy. HLS
keeps its playlist-based route selection. Multiview and manual buffers do not
opt into fast join. A stream probe takes precedence over the URL extension.

On the ingest route, raw live transport streams (`ts`, `m2ts`, `mts`) use Aether's `fastZap`
join profile. Unlike HLS, these sources have no existing playlist window to
fetch: the standard full-holdback gate can wait longer than AVPlayer's initial
playlist timeout on a long-GOP channel. Fast start permits a shallower initial
window after two finalized segments and a bounded grace period. It can trade
some initial buffering protection for earlier playback; it does not remove the
source's keyframe wait or guarantee instant tuning. Native HLS keeps its standard
join policy; detected raw transport streams use the same fast-start policy as
explicit `.ts` addresses. Other unclassified containers keep the standard ingest
join policy; on-demand is unchanged.

On the native HLS route the rewind window is the playlist's own: Plozz reads the
item's `seekableTimeRanges` (Aether reports `0...edge` there) and, once it spans
at least a minute, the live timeline seeks through it — remote left/right in
10-second steps, a drag on touch. Presses stack on the last requested target and
commit together; a target at the edge becomes Go Live. The timeline reaches back
past the current programme's start to cover the window (at most four hours),
split at the guide's earlier programme boundaries, with the seekable part filled.
The watched channel can also seek through Aether's bounded local history on
ingest and software routes. See [local rewind policy](../Sources/FeaturePlayback/README.md#live-rewind-scrubbing)
for role transitions, route selection and storage limits. Playback Info's LIVE section shows the route, delay
behind the newest segment, window length, playlist clock, start-up cost (AVPlayer's
own `startupTime` beside tune-to-first-frame) and segment delivery from the
access and error logs.

Rewind and Go Live share one seek worker per playback attempt, including across
temporary scene inactivity. Replacing or stopping an attempt retires its worker
so an old completion cannot consume the next channel's seek. Guide lookback is
queried separately from a future browsing window to preserve both under cache limits.
Native access/error logs are reduced off the main actor and published only for
the current item. Live codec facts follow the active tracks; an unmeasured Dolby
Vision profile stays unknown rather than being inferred from the sample-entry tag.

## Dependency version

Authored primary ASS/SSA subtitles use libass **0.17.5**, built from the
unmodified upstream sources in `Vendor/Libass/libass`. `UPSTREAM.json` records
the official archive and SHA-256; Apple configuration and assembly wrappers live
outside that directory. SwiftPM compiles ARM NEON kernels on arm64 and the scalar
fallback on Intel, with optimization enabled even in Debug. The former prebuilt
wrapper disabled assembly and spent 36–67 ms per frame on a font-heavy opening
on Apple TV 4K (2nd generation). The optimized renderer and direct premultiplied
RGBA compositor measured 15–28 ms at the same 1920×1080 resolution; no effects or
font sizing are removed to reach the frame budget.

FreeType 2.14.3, HarfBuzz 14.2.0, FriBidi 1.0.16 and libunibreak 6.1 use
checksum-pinned standalone artifacts from `mpvkit/libass-build` 0.17.5.
Their exact public headers are retained in `Vendor/Libass/dependency-headers`
for the C build. These add standalone text-rendering libraries, not MPV or another FFmpeg.
The adapter consumes Aether's public raw-packet/header/font APIs and emits
composited bitmap cues through Plozz's existing subtitle overlay. Font data is
session-local, frame work is serialized off-main, and late frames are fenced
across track changes, seeks and teardown. `App/Resources/LibassNotices.txt`
ships the upstream and transitive-library notices. Preserve all upstream license
headers when updating the vendored sources, and update sources, public headers,
binary checksums, and bundled notices together.

Plozz pins the playback-corrected
[AetherEngine fork](https://github.com/brandomoore/AetherEngine/tree/983b6e528cdb14fb47fa0b23c43832860c891aee)
at commit `983b6e528cdb14fb47fa0b23c43832860c891aee`, integrating upstream
**7.84.0** (`da31ca6ab0286ae2363c6a53b728f7379e81bd76`) and the HDMI
passthrough changes through `8d0c3245ad55eb5d09149d535dd8d7c0db0b496e`,
plus the [TrueHD timing and audio-session fixes](https://github.com/superuser404notfound/AetherEngine/pull/1371)
and selected upstream changes through `ab7e2e47` for transport fallback,
clock recovery, remote resume and software-host Dolby Vision. Further backports
through `dbaeae55` preserve paused seek positions and handle overlapping HDMI
pauses. They also bridge short
E-AC-3 syncframes on the native path before AVPlayer rejects them. Supported HEVC
and AV1 sources can retain Dolby Vision metadata when bitstream output selects
the software host. Profile 5 requires full-range metadata and hardware decode.
Playback diagnostics show `AetherEngine v7.84.0`, read from the linked engine
rather than a duplicated version constant. The exact fork commit remains in
attributions because the upstream version does not identify Plozz's patches.
This fork applies Volume Boost on decoded soundtracks and progressive native tracks.
For audio-only channels, the native host keeps its Now Playing `AVPlayer` and applies
gain on the selected track. The software host uses its existing PCM renderer. Neither
path restarts the station, and shared-audio previews do not apply the profile's gain.
On OS 27 a dedicated audio queue feeds the decoded output of eligible HLS items,
including player-managed streams, against the original video clock. The boosted
renderer follows the player's speed and pauses with the item clock. Small clock
rate corrections do not restart queued audio. For a remux,
spatial consent follows the selected source track; PCM uses the format actually
served by the muxer. On-demand converted and multichannel audio, including
stream-copied AAC 5.1, uses that local mix on all OS versions, without
relying on AVPlayer to supply decoded samples.
Older systems can decode the selected audio from a local
remux's cached fragments. For on-demand playback, the opening video timestamp
of the buffered run anchors boosted audio after a seek. The fragment lookup
allows for a rounded-down start, but placement still uses the original
buffered time. If the buffered range
starts on a later audio packet, the reader subtracts the measured track gap
before checking the picture boundary. If the opening file has already left
the cache, the reader uses the measured timeline at the playhead and the
current fragment's timestamp offset, without pausing or seeking. Live playback uses the
offset stated by the item's first playlist. For direct HLS on earlier systems,
the relay indexes the playlists AVPlayer requests and decodes the selected audio
on a worker. It retains up to 4 MiB of fragment data before Boost and up to
64 MiB with a reader; evicted fragments can be fetched through the same
credential scope. Repaired HEVC uses the same initialization as the player.
A subtitle-wrapped progressive movie is range-read from the original container.
None of these paths replaces or seeks the playing item to change gain.
Protected media, receiver-owned playback, and ambiguous rendition matches keep
native audio. On pre-27 iOS, AVFoundation also does not expose audio samples
from OS-managed offline HLS packages; ordinary downloaded files are unaffected.
Software playback reprocesses queued audio from the playhead, including while
paused, without seeking the video. If a discontinuity or retention limit leaves
part of the queue unrecoverable, turning Boost off restores original audio from
the first available sample rather than continuing to play amplified audio.
Native audio readback and subtitle selection use bounded off-main media-selection
reads, so an unresponsive media service does not block the UI actor. Plozz treats
AVFoundation's media-services reset as one fresh same-engine recovery, not a
codec failure, and retains numeric audio-session failure evidence.
Software playback also samples audio renderer status, readiness and errors
off the main actor. Reads are bounded, and late samples from a previous
renderer or seek cannot trigger recovery for the current one.
The 7.84.0 integration uses FFmpegBuild 4.2.0 (FFmpeg n9.1) and LibDovi 2.2.0.
The fork preserves authored seek intervals alongside the upstream HLS timeline
origin and reports native subtitle selection from the bounded readback. MetalFX
spatial scaling requires tvOS 27.2; earlier systems retain their existing fallback.
The fork also backports the [software VOD read-ahead fix](https://github.com/superuser404notfound/AetherEngine/commit/f9db2e897a1e762af56034d5f15b5229f1e8bf50):
when video packets are stored far ahead of audio in a file, the decoder can read
on to reach the audio without repeatedly buffering. Live playback keeps its packet cap.
Three fork changes shorten opening an on-demand file. Untagged 10-bit HEVC is checked
for Dolby Vision from packets the first open already read, instead of opening the source
again. A Matroska seek index at the end is fetched early even when chapters or fonts
come first. An MP4 text track stored far from its picture is collected separately once
playback has started, when it is small enough, so the main read does not travel to it.
On iOS and tvOS, Plozz opts out of progressive segments except for eligible
remote HEVC files. Native macOS retains the engine's progressive VOD default.
Plozz keeps reading embedded fonts at open so the overlay and frame renderer
both have the authored typefaces for the first subtitle.
VC-1 and WMV3 software decoding now uses frame threads. The fork retains
AAC compensation and shaped EOF tails across the upstream audio refactor,
source-preparation decoder limits, native selection ownership and active-picture
seam invalidation. DASH interleave and advanced audio-sync headroom combine within
the existing packet ceiling. The optional frame ASS patch is rebased to this pin.
It adds upstream AAC/PCE handling, PCM decoder coverage, subtitle-seek corrections
and bounded packet-cache waits. Our authored intervals, custom-title MEL
inspection and cancellation, and native selection-reader fixes remain intact.
On iOS and tvOS Plozz keeps Now Playing ownership; the engine-owned publishers
stay off. On Macs running the iPad app, MediaPlayer can lack `MPNowPlayingSession`.
Both the iOS app and its embedded engine resolve that class at runtime.
Without it, Plozz uses the shared Now Playing and remote command centers.
Verify with `xcrun dyld_info -imports` on the device app executable and
`Frameworks/AetherEngine.framework/AetherEngine`: neither may require
`_OBJC_CLASS_$_MPNowPlayingSession`.
The [native Mac client](../Sources/AppShellMac/README.md) uses
the engine's shared macOS publisher for its custom playback surfaces.
Only the `DolbyVisionFelCurves` optional component is compiled. The fork explicitly
defines it for Xcode, which does not forward the transitive SwiftPM trait define;
integration tests assert the linked capability, not just manifest intent.
Beta on-demand playback uses the profile's FEL conversion setting; previews,
live playback, separate-audio sources, and interactive disc menus stay conservative.
Unknown P7 retains HDR10 fallback. The native audio menu and disk-admission options retain
their upstream opt-in defaults.
It corrects the remote-HLS buffered frontier, uses measured producer throughput
for short forward seeks, bounds bitmap subtitle retention after backward seeks,
and supports HLS byte-range segments. The fork preserves AAC timing compensation,
ASS duration handling, dynamic linkage and active-picture APIs, including seam
invalidation in the upstream weak-session callback.
It also retains bounded position-aware WebDAV preparation, video servicing
during source reads, and active-picture cleanup compatible with older runtimes.
Ready SDR guide/fullscreen transitions on tvOS use its in-place display-matching API,
without reopening media or replacing the player item. Previews explicitly use
host-owned fixed output; HDR pipeline changes retain the reload path. Late native
HLS format callbacks honor the current policy, and an outgoing display owner
cannot clear a newer engine's criteria.
Audio shaping remains disabled. Video upscaling defaults to Automatic for new
and existing profiles, with Off, Standard and Animation alternatives
in Playback settings on TV and mobile. The preference is passed at load time
for on-demand playback, IPTV and library channels; a change takes effect on
the next load. Standalone background previews without a playback preference,
separate-audio sources and interactive disc menus keep enhancement off.
Apple's native player and external players do not use this engine setting.

Seekable, reloadable URL-backed on-demand playback also exposes an in-player override.
It uses `reloadAtCurrentPosition(applying:)`, preserving the session rather than
re-resolving the provider or changing profile defaults. A brief playback reload
is expected; custom-reader and live sources do not expose this switch.
Audio Sync connects `setAudioDelay(_:)` on seekable software/loopback routes,
with 10 ms steps and a +/-10 second limit for on-demand playback. Live TV keeps
its existing +/-2 second limit; the wider range's read-ahead and restart preroll
do not apply to the live/DVR pipeline. Buffered
interleaved PCM on the direct-rendering route can replace only queued audio,
preserving video and the master clock. `setAudioDelayLive(_:)` reports refusal
without reloading; when live application is unavailable, adjustments commit the
latest preview once after 600 ms without input, never during a hold. Rapid
presses coalesce whether playback is playing or paused. Unsupported audio formats and native
loopback retain playhead-preserving re-anchoring. No video or audio format is
changed to obtain support. Remote bypass and non-rewindable live streams hide it.
Large offsets do not imply full-range live PCM coverage; unavailable samples
still require the deferred seek/reload. Advanced on-demand audio reads farther
ahead without moving the video/subtitle clock or expanding the PCM replay cap.

Automatic enhances only sources at most 1280 pixels wide and 720 pixels tall.
Higher resolutions (including cropped 1080p movies) use normal display scaling.
The cap applies to both the initial probe and subsequent decoded size changes.
Within that limit Automatic uses the animation scaler for anime identities or animation
genres/tags. For other eligible SDR video, the engine uses Lanczos above SD (including
720p) and keeps its existing super-resolution route for SD. Episodes can use their exact
same-account series metadata, with a two-second cooperative timeout. If that lookup
fails, the player logs the failure and keeps the general-purpose scaler. Classification uses metadata, not visual
analysis, and cannot reliably distinguish drawn animation from CGI. Explicit
Standard and Animation override classification. Raw IPTV without item metadata
uses the general-purpose scaler in Automatic; library channels use the playing item's metadata.
Bitrate is not used as a quality threshold for this selection.

Standard scales eligible SDR above SD through 1080p (8- or 10-bit, including
cropped movies) to a larger display with Lanczos-3. For 8-bit SD it uses
VideoToolbox super resolution where supported and MetalFX spatial scaling
where available. Animation requests Anime4K for drawn content
up to 1920x1080 inclusive, including 10-bit SDR. Neither mode enhances 4K.
The engine retains responsibility for OS/GPU support, larger-display checks,
HDR/Dolby Vision and wireless AirPlay exclusions, source-route eligibility,
and frame-budget degradation or disablement. OS 26 is required; MetalFX on TV
also requires tvOS 27.2. Enabling the preference does not guarantee enhancement
on every source or prove physical-device picture quality or performance.
The engine uses upstream's single privacy manifest, including local-media file
timestamps; FFmpeg's applicable frameworks now carry their own manifests.
The update retains overlapped VOD/HDR preparation and adds the upstream
subtitle, HLG, chapter-timing, bounded-loading and cache fixes. Bitmap subtitle
OCR is armed only for a native rendition used by PiP, AirPlay or an external
display, avoiding its extra fullscreen read-ahead. Native subtitle readiness
can still wait for OCR. Live startup waits for the requested first buffered
window before attaching AVPlayer, rather than spending its playlist timeout
filling a large cushion.

The 7.48.0 integration adds VP9 hardware decoding on supported devices, with a
software fallback, and AV1 Dolby Vision Profile 10.1 metadata on the software
presentation path. Upstream added optional spatial audio for software/FEL playback
on tvOS and iOS/iPadOS 26+; Plozz no longer enables that path. TrueHD's optional
renderer now decodes the object presentation with matrix interpolation through
LibTrueHD 3.1.0. This is spatial conversion, not lossless bitstream passthrough.
FFmpegBuild advances to 3.10.1, including its libzvbi update and AAC/ALAC
silent-tail encoders; LibDovi remains 2.1.x. The engine also fixes resume-position
publication, HDR refusal latching and software renderer teardown.

Remote MPEG-DASH support is limited to unencrypted static, single-Period
`SegmentBase` manifests, not live DASH or adaptive representation switching.
New host-owned software Now Playing, paused-background pipeline retention and
renderer audio-session controls keep their upstream defaults; the dependency
update does not opt Plozz into a new ownership or background policy.

The 7.47.0 update starts software Live TV picture and sound together at the
first keyframe and no longer reports a brief rebuffer while AVPlayer evaluates
its buffer on resume. It corrects the HDMI route check for the optional TrueHD
spatial-output activator and no longer runs that activator for DTS:X conversion.
The existing 30-second diagnostic probe also reports coarse per-thread CPU
usage. Upstream stereo presentation is additive and remains at `.automatic`;
Plozz's tvOS and iOS targets still present these sources in 2D. Dependency
versions and production component traits are unchanged.

Plozz uses the new session-cache byte budget with its existing Video buffer
presets and exposes a separate Live TV buffer, both defaulting to Automatic.
See [buffering contracts](../Sources/FeaturePlayback/README.md#on-demand-read-ahead)
for route limits, temporary storage, safe-edge semantics and startup tradeoffs.
Upstream moved DTS:X height decoding to FFmpegBuild 3.9.0; Plozz no longer enables
the optional conversion component.
ASS/SSA packets with neither a decoded end nor a packet duration are now discarded
instead of lingering for a fabricated five seconds. This also applies to sidecars;
other subtitle codecs retain their established fallback. This upstream snapshot
does not include this correction; the fork retains it and its regression tests.

The fork also corrects accumulating AAC-LC audio drift in indexed MP4 VOD
([#89](https://github.com/brandomoore/Plozz/issues/89)). When the existing audio
sample index demonstrates a different clock from the decoded samples, the native
HLS path selectively enables timestamp-aware resampling through its audio bridge.
Ordinary AAC and nonaccumulating timing jitter still stream-copy. Stereo uses
FLAC without an extra lossy encoding generation; surround retains the configured
bridge mode. Compensation resets on restart and drains at EOF. The correction
applies independently of provider or transport on tvOS and iOS/iPadOS; it does
not modify SMB reads, video timestamps or Match Frame Rate. Synthetic regressions
cover both drift directions, late-onset drift, 44.1/48 kHz, restart/resume and
decoded HLS timing. The original reporter's media has not been supplied.

The fork exports **AetherEngine as a dynamic framework**, keeping the engine's
decoder runtimes separate from Plozz's Objective-C and C++ text-rendering code.
Both app targets must embed and sign it alongside the FFmpeg frameworks.
Upstream 7.44.0 replaced LibDTSX with FFmpeg's patched `dca` decoder.
`DTSX.framework` and the retired LibDTSX notices are no longer shipped;
existing FFmpeg notices remain.

Plozz explicitly enables no optional engine traits. `DolbyVisionStillReshaping`,
`DualLayerDolbyVision`, `TrueHDObjectAudio` and `DTSXObjectAudio` are disabled:
their engine implementations are excluded, and LibTrueHD is not resolved or
linked. The existing FFmpegBuild binary still contains its dormant DTS:X
`x_heights` decoder option; Plozz does not enable it. This is not a stripped
FFmpeg build. Ordinary FFmpeg audio decoding is unchanged. Both apps consume
this same local package, so no generated-project trait patch is needed. Engine
integration tests inspect the linked engine's `OptionalComponent.isBuiltIn`
flags, not just its load options. Upstream's licensing notices remain applicable;
this configuration does not establish patent clearance.

Dolby Vision Profile 5 / AV1 Profile 10.0 sources no longer receive software-
reshaped scrub or I-frame stills. Ordinary base-layer thumbnails remain available.
Native Dolby Vision playback is unchanged; the pinned engine can retain a held
picture through the system compositor instead of applying its own reshaping.

The 7.23.0-to-7.34.1 range adds live-start/holdback and source-open recovery
fixes, corrected software resume/seek timelines, transport-intent preservation
during rebuilds, and blocking engine work moved off Swift's cooperative pool.
Changing speed while paused now leaves the session paused until `play()`.
E-AC-3 JOC stream copies advertise object audio in the HLS master, including
untagged tracks. FFmpegBuild **3.7.x** fixes dependent-substream spatial signaling;
LibDovi remains **2.1.x**. The earlier 7.36.0 integration used LibTrueHD **2.3.x** and
LibDTSX **1.0.1**. Upstream 7.36.0 added another object-audio rendering path, corrected
spatial speaker positions and a tvOS spatial-output activator for receivers that need it.
It also includes live-replay recovery, software-video recovery after a screen lock,
and the intervening 7.35.x playback fixes; these are upstream changes, not new
Plozz-specific implementations. LibTrueHD and LibDTSX are no longer linked in Plozz.
The fork also includes single-connection spatial-audio probe safeguards and system-composited Dolby Vision
held pictures. The fork retains the persistent HTTP body-reader isolation
correction from its previous integration.

### Lossless surround

Playback's **Prefer lossless audio** toggle defaults on for
both new and upgrading devices. It controls the ordinary Aether audio bridge for
on-demand files, downloads, and Live TV, independently of source channel count.
Each new load reads the device preference. Profile switching and profile sync do
not replace the choice because the connected audio setup belongs to the device.

On selects the existing FLAC bridge, including for 5.1 DTS-HD MA and sources whose
channel count is unknown before the engine probes them. AVPlayer decodes FLAC to
PCM; multichannel output requires a compatible HDMI/eARC path. A legacy ARC or
other stereo-PCM-only path may downmix it to stereo. Off selects Aether's E-AC-3
compatibility-surround mode, which is lossy and caps multichannel sources at 5.1;
stereo sources still use FLAC under the engine's existing policy.

This does not recover quality already lost in a server rendition, change
stream-copy audio, force native playback through a bridge, or override spatial
audio conversion. Diagnostics describe the actual engine pipeline, not the
toggle's desired mode or the receiver's output.

### Spatial audio

**Height-channel conversion is disabled.** The adapter always requests
`objectAudioRendering = .off`, and the engine's `TrueHDObjectAudio` and
`DTSXObjectAudio` package traits are disabled. Neither saved profile preferences,
profile transfers nor old device layout values can turn conversion back on.
The former toggle and layout picker are removed on both platforms. Legacy
`trueHDAtmosEnabled` JSON values are ignored and omitted when settings are saved.

Ordinary channel presentation still follows Prefer lossless audio: FLAC by
default, or the E-AC-3 compatibility bridge when off. Software playback uses
channel PCM, including for E-AC-3/JOC sources; native E-AC-3/JOC stream-copy remains
unaffected. Explicit track selections, language preferences, buffering and
progressive segment delivery defaults are unchanged.

Native E-AC-3/JOC stream-copy keeps spatial audio until the viewer chooses
**Use Volume Boost** in the Volume Boost alert. For on-demand local remuxes,
the player decodes the selected E-AC-3 surround bed from cached fragments,
independent of the output device's AVPlayer sample delivery. For progressive
remuxes it reads complete fragments as they arrive, then reads only the
remaining tail when the segment closes. Native audio continues until
the boosted surround renderer is ready. **Use spatial audio** keeps
the original mix without disabling boost on an ordinary dub of the same video.
Channel count alone does not identify a spatial E-AC-3 track; an unidentified
multichannel format stays native until there is evidence either way. The choice carries
to other eligible tracks for the same profile on this device.
Compatible native spatial audio remains system-owned. Plozz does not override
the OS's Spatial Audio or head-tracking choices. Source format labels do not
promise separate height-channel output. Diagnostic parsing retains recognized
rendered-layout labels for historical/engine reports rather than inferring
output from a preference.

LibTrueHD is no longer linked. Both apps retain its unmodified MIT/Apache-2.0
license and NOTICE resources, and the credits identify it as a former dependency.
Removing this component is not a general patent-clearance or store-approval claim.

The retained 7.23.0 audio-output
flush epoch prevents a buffer decoded before a software seek from entering
the newly flushed queue, where its old timestamp could leave playback silent.
Its subtitle packet store appends in place rather than copying all retained
packets on every addition, reducing contention during dense ASS openings.

The preceding 7.22.2 release waits for an observed,
still-running display switch before offering an unproven HDR master. A rejection
during a switch still falls back for that item but no longer latches a
process-wide HDR-master refusal
([superuser404notfound/AetherEngine#667](https://github.com/superuser404notfound/AetherEngine/issues/667),
[superuser404notfound/AetherEngine#669](https://github.com/superuser404notfound/AetherEngine/pull/669)).
Plozz leaves this timing policy inside the engine; it does not add another
display-criteria writer or an EDR-headroom assertion.

The 7.16.1-to-7.22.2 update also includes bounded input/relay handling, stale
load/seek cancellation fixes, off-main bitmap subtitle decoding, corrected
software-video/still colour tags, and recovery improvements for sequential
sources and live audio. FFmpegBuild moves to 3.6.x for MPEG-TS audio-payload
identification; LibDovi stays at 2.1.x. Platform minimums are unchanged.
Played-media bitrate and network throughput remain separate in the engine's
telemetry. New stream-description and software-escalation APIs do not opt Plozz
into new playback features or change its configured routing/track preferences.
Remote-HLS audio tracks newly published as informational data stay out of Plozz's
selection menus: upstream explicitly cannot switch those tracks through
`selectAudioTrack`. The engine's records remain available to diagnostics.

It retains the two stage-2
recovery fixes behind issue #61: the media fallback comes back where the
refused item was placed rather than where the session first started
([superuser404notfound/AetherEngine#621](https://github.com/superuser404notfound/AetherEngine/pull/621)),
and a recovery reload leaves a paused viewer paused rather than starting the
title behind the tvOS screensaver
([superuser404notfound/AetherEngine#623](https://github.com/superuser404notfound/AetherEngine/pull/623)).
7.16.0 keeps IPTV path credentials out of the engine log. Since 7.10.0 it notices a media
services reset after tvOS sleep instead of reloading onto the invalidated
player, stops waiting on a media server that no longer answers
([superuser404notfound/AetherEngine#597](https://github.com/superuser404notfound/AetherEngine/issues/597)),
keeps the playhead through a rebuild raised just after another, and no longer
latches an HDR refusal made while the display is ineligible. Audio and subtitle
language preferences now match parsed tags (`en-US` answers `en`), which can
change the default track picked for some titles. It contains the structural HDR10+
validator and shared probe limits/cancellation from
[superuser404notfound/AetherEngine#583](https://github.com/superuser404notfound/AetherEngine/pull/583),
plus the follow-up fixes in
[superuser404notfound/AetherEngine#586](https://github.com/superuser404notfound/AetherEngine/pull/586).
Validated positive evidence survives later packet damage or soft pass-budget
expiry; whole-probe cancellation/deadlines still throw. Controlled probing
retains normal stream analysis within its input limit, and bounded HTTP probes
wait for an origin slot until their deadline. Plozz's existing public-API
integration and stricter HTTP transport remain unchanged.

Its iOS/tvOS 18 minimum matches Plozz's existing deployment targets. The engine
owns the FFmpegBuild 3.7.x, LibDovi 2.1.x and LibTrueHD 2.2.x dependencies;
Plozz does not link a second FFmpeg build. This release also retains both earlier
integration fixes:

- [superuser404notfound/AetherEngine#566](https://github.com/superuser404notfound/AetherEngine/pull/566):
  item-bound background access/error-log reads, stale-result fencing, and bounded
  diagnostic admission. The release also includes the upstream dedicated-thread
  follow-up for saturated dispatch pools.
- [superuser404notfound/AetherEngine#568](https://github.com/superuser404notfound/AetherEngine/pull/568):
  Vision subtitle OCR runs off the cooperative executor, with one actual native
  operation admitted process-wide and cancellation-safe cursor replay.

The update also includes Matroska keyframe-boundary, bridged-audio priming,
HDR-route preservation, and screensaver/Now Playing fixes. New prewarm and
live-recording APIs remain opt-in; this update does not enable new app features.
The engine's diagnostic fix does not change Plozz's separate native-AVPlayer
diagnostics sampler.

This dependency update retains Plozz's playback routing and optional-feature
settings. It does not connect container chapters to Up Next; marker-less content
continues using the configured lead-time fallback.

The 7.1.1 to 7.7.1 update preserves HDR routing during audio changes and
background recovery, retains the native Now Playing host across screensaver
recovery, and avoids dispatch-pool starvation in loopback connections and source
size probes. FFmpegBuild 3.4.x adds AV1 Dolby Vision sample-entry support.

## Dolby Vision FEL

**Experimental FEL reconstruction is unavailable.** Its Settings control and
search result are removed on tvOS and iOS/iPadOS. The adapter explicitly sets
`LoadOptions.preferDualLayerDolbyVision = false`, and the `DualLayerDolbyVision`
package trait is disabled. Legacy `dolbyVisionFELEnabled` values are ignored when
loading or transferring profile settings and omitted on the next save.

Debug and TestFlight builds offer **P7 FEL → P8.1 conversion**, on by default
and persisted per profile in Playback settings. Supported on-demand playback uses
`DolbyVisionHandling.profile7KnownLayers`: confirmed MEL converts as before;
confirmed FEL converts with per-scene brightness curve folding, not full picture
reconstruction. The approximation does not recover local detail, grain or full
enhancement-layer precision, and can add startup/seek latency. Accuracy on a
particular display is not implied by the setting.

The TV Playback menu and mobile Video menu expose an override only for a
confirmed FEL source. Turning it off reloads at the current position with the
same play/pause intent and returns to HDR10, rather than merely disabling the
fold. The override lasts for the current player session, not the next title or
the profile default. Both platforms share the existing rendition-restart lifecycle.

Production builds, previews, separate-audio sources, interactive disc menus and
engine-demuxed live playback retain `profile7MELOnly`. Unclassified P7 always retains HDR10.
The engine inspects a bounded number of actual source packets before output
configuration and keeps those packets for playback; provider profile labels do
not decide MEL versus FEL. Live P7 is not inspected and retains HDR10 fallback.

For MEL conversion, the remux drops the EL, converts RPUs and signals Profile 8.1.
For the P7 base-layer fallback, it uses plain `hvc1`, strips the Dolby configuration
record, omits Dolby supplemental codecs, and requests base-layer display criteria.
Source diagnostics can still identify P7; conversion telemetry identifies P8.1
only when that stream is actually served. Read/input-limit failures during the
inspection abort preparation rather than reuse an interrupted parser.

Supported single-layer Dolby Vision profiles, ordinary audio paths, and native
E-AC-3/JOC stream-copy remain unchanged. FEL reconstruction and all optional
height-audio/still-image reshaping components remain excluded. Direct remote HLS
handed to AVPlayer, server transcoding, and external players own their delivered
format; this policy does not rewrite those streams or infer their format from
original-file metadata.

Keeping FEL reconstruction disabled does not establish licensing clearance
for every remaining video or audio feature. The engine still includes Dolby-related
code, including MEL metadata conversion. Open-source licensing and Apple API availability
are not a substitute for reviewing the actual shipped implementation and applicable
third-party rights.

## Remote Matroska startup

On iOS, iPadOS, tvOS and native macOS, `EngineTransport` configures startup
after resolving the source and applying the viewer's buffer preference. For
original HTTP(S) H.264 and HEVC Matroska files, Aether requests the first
4 MiB instead of 32 MiB on resume. Large headers may require another request.
Starting from zero and later range reads keep their normal sizes.

With **Video buffer** set to **Automatic** and a declared video bitrate of at
least 16 Mbps, the native remux targets one-second segments instead of four.
When the server leaves out the video bitrate, a file averaging at least 40 Mbps
(its size over its runtime) qualifies instead. In matched Mac trials that cut
about 0.45 seconds from a 90 Mbps file's start, while a 28 Mbps file started
slightly later, hence the higher bar.
Keyframe spacing limits the actual cuts. Aether scales the automatic window
to retain roughly 40 seconds, so diagnostics report the same target even when
the segment count grows. Shorter cuts cost more temporary files and local
requests. Explicit buffer presets retain their cuts and counts. The software
decoder does not use this segment plan.

When playing an original HTTP(S) file identified as HEVC in Matroska,
Plozzigen lets AVPlayer read fragments of each local HLS segment as they are
written. Otherwise, a high-bitrate opening with widely spaced keyframes can
keep a playable movie waiting for a complete segment until the 30-second
startup watchdog abandons it. Neither the watchdog nor the media probe changes.
Live streams, server renditions, downloads, and custom network-file readers
keep their existing delivery. A connection slower than the video may still
need to buffer during playback.

## Bounded remote file startup

For HTTP(S) original-file AV1 in MKV/Matroska/WebM with provider-known video
dimensions, Plozz bounds Aether's initial stream-information analysis to 2 MiB
and two seconds of media analysis. The upstream default is 50 MiB / 60 seconds;
font-rich files can spend that budget chasing unresolvable attachment metadata
and hit Plozz's 30-second startup watchdog before presenting video.

The same budget applies to direct Jellyfin HEVC transport-stream movies and
episodes with known dimensions, a finite positive file runtime and embedded
TrueHD. A packetless AC-3 companion can otherwise consume the entire scan.
It may be ignored for completeness only when it shares a PID with resolved
TrueHD, is neither selected nor default, and every declared audio track is
accounted for by index and codec. Only the completeness check compensates for
the extra slot in subsequent provider subtitle indices; decoder IDs and explicit
original stream indices do not change.

This is an analysis budget, not a total download cap or wall-clock deadline.
Container headers, read-ahead, seeking, and subtitle readers can transfer more.
Before accepting the bounded result, the adapter checks the declared video codec
and dimensions, audio parameters and selected track, embedded audio and subtitle
coverage, and ASS headers. An incomplete result is logged and gets
one ordinary full-probe retry, fenced against cancellation and replacement.
External sidecars are not expected in the demuxed inventory. Local files, live
streams, server renditions, other codecs, and sources without sufficient metadata
retain their existing probe behavior.

`PLOZZ_ASS_HTTP_REPRO` enables the hosted full-file HTTP regression using a local
two-audio/two-ASS-track fixture; media is never checked in. It separately measures
startup over a 512 KiB/s connection and sustained AV1/ASS playback over a
2.5 MiB/s connection through the full opening. Five-second animation windows and
a main-thread display-link probe expose long pauses that an overall fps average
can hide. Static authored frames do not emit replacement images, so presentation
gaps alone are not proof of dropped animation. The distinction matters: the reproduction averages about
2.7 Mbps but its opening peaks near 16 Mbps. Reducing probe work cannot make a
4 Mbps connection sustain those peaks.

## HDR10+ source preservation

An HDR10-capable playback path accepts HDR10+ source files without requesting a
server video transcode. HDR10+ has an HDR10-compatible base layer: supported
Apple TV/display combinations can use its dynamic metadata, while an HDR10-only
output retains the base picture. Accepting the source does not force an HDR10+
HDMI mode or claim that the connected display supports it.

Jellyfin/Emby HEVC capability profiles include `HDR10Plus` alongside `HDR10`.
Plex's range gate also recognizes the `smpte2094-40` metadata signal and retains
the SDR-only fallback. Source badges keep HDR10+ distinct from HDR10; Emby's
`ExtendedVideoType: Hdr10Plus` is normalized without inventing it when absent.

Native AVPlayer items leave per-frame HDR display metadata enabled even when
server metadata is missing or says SDR. AVFoundation applies only metadata the
stream actually carries. On tvOS the native engine loads the played asset's
`preferredDisplayCriteria` asynchronously, as prescribed for custom player
interfaces by [Apple](https://developer.apple.com/documentation/avfoundation/avdisplaycriteria).
Synthetic source-hint criteria are only a bootstrap for HDR HLS startup, not
the final substitute for the asset's format. Stopped/replaced loads cannot
apply late criteria, and native teardown does not clear a differing request
that another player has since installed on the same window.

Aether remains the display-criteria writer for Plozzigen. Plozz does not supply
an already-HDR panel assertion from EDR headroom: that reading is unreliable
as proof of the current tvOS output mode. The pinned engine already attempts
an HDR master for an eligible but unproven display during on-demand playback,
with a media-playlist fallback if AVPlayer rejects it. Live playback retains
Aether's separate policy. No Dolby Vision or HDR10+ display support is invented.

The diagnostic HDR label describes the **source**, not measured HDMI output.
On original-source playback, a current engine source probe overrides incomplete
provider range hints, including Emby reporting HDR10 for an HDR10+ file. Server
transcodes retain the original-source metadata rather than treating the
re-encoded asset as evidence about the original file.

These are candidate corrections for issue #58, not a hardware-verified fix.

### Neutral Circadian compositing

Circadian Mode's observer stays attached, but its window-wide multiply layer
exists only while it actually changes colour or brightness. Off, scheduled
daytime, and zero-strength settings leave no neutral sRGB compositing filter
above either video engine. Active warmth/dimming and its transitions remain
available; a superseded fade cannot remove a newly enabled tint.

This is a separate candidate for #58 from the engine's display-switch timing
change. The previous overlay was opaque white even when disabled. Hosted
coverage verifies its removal and active-mode behavior, not HDMI metadata.
Keep native MP4 and Plozzigen MKV comparisons on the same HDR10+ test file and
display; require the metadata-dependent picture change and the TV's HDMI
HDR10+ indication before claiming the reported output problem is resolved.

### Supplemental Emby HDR10+ detection

Emby's `ExtendedVideoType` can identify HDR10+, but a missing declaration is
not proof that the file lacks dynamic metadata. The delayed detail-page probe
can confirm HDR10+ on an original HEVC source independently of its audio codec,
including titles whose Atmos badge is already known. It is not a library-wide
scan and playback never waits for it.

Plozz delegates structural HDR10+ validation and Atmos detection to Aether's
combined probe instead of maintaining a second parser and FFmpeg demux loop.
The requested details are independent: a known Atmos badge does not suppress
missing HDR10+ detection. Only positive evidence upgrades the source badge;
an exhausted budget, inaccessible stream or unconfirmed result never disproves
a server declaration. Dolby Vision keeps its primary classification.

The app retains bounded HTTP transport, including 8 MiB of reserved ranges,
two-second request deadlines, validated partial responses and same-origin
redirects. Upstream whole-probe limits cover opening, analysis, seeks and detail
passes; cancellation interrupts the owned reader and rejects late results.
Those engine limits count delivered input bytes, not network-wire traffic or a
hard native-allocation ceiling. Transport safeguards therefore remain separate
from upstream packet parsing. Network-share probes use the same combined API
through their independent, representation-bound transport readers.

Probe coverage and positive results are cached independently for audio and
video, scoped to the original media-source revision. A replaced file invalidates
both, and cancelled or stale responses cannot restore an old revision. Confirmed
facts are reused in the detail snapshot and fresh playback request, rather than
being lost when the server repeats its incomplete metadata.

HDMI acceptance must be confirmed on an HDR10+-capable TV. A successful build,
an HDR10+ source badge, or correct fallback on an HDR10-only TV is not proof of
HDR10+ output.

## Engine Overview

| Engine | Internal name | Underlying tech | Primary use case |
|--------|--------------|-----------------|------------------|
| **Plozzigen** | `.plozzigen` | AetherEngine: native HLS, local remux/AVPlayer, or software decoding | Primary owner for library video, selected server renditions, ordinary downloads, and live channels |
| **Native** | `.native` | AVPlayer / AVComposition | OS-managed download packages, separate trailer audio, constrained HEVC-HLS initialization repair, and bounded compatibility recovery |

> `.hybrid` is a legacy routing value meaning "this item needs on-device
> decode." It historically selected a libmpv-backed `EngineMPV`, which has been
> **retired** (recoverable at the `archive/mpv-engine` git tag). The current router
> no longer emits `.hybrid`; retained compatibility values resolve to Plozzigen.

## Routing Logic

`EngineSelection` chooses the owner, not the decoder:

```
1. Credential-scoped network file -> Aether transport, never a native URL loader.
2. Constrained, transcoded HEVC HLS -> native AVAsset initialization repair.
3. Separate trailer audio or an OS-managed .movpkg directory -> native asset.
4. Otherwise -> Aether when linked; native on native-only hosts.
```

Missing codec metadata, MP4/MOV, Dolby Vision profiles, and subtitle classes do
not reintroduce host-side format gates. Aether probes the selected source and
chooses its supported decode/render path. A progressive file with a legacy
`.movpkg` extension is not an OS-managed asset package.

The adapter loads `PlaybackRequest.playbackSource`, **not**
`localRemuxSource.originalSource`. The latter retains original-file facts and
preview access; substituting it would bypass server-selected quality, audio,
subtitle and conversion choices. Resume and server-session ownership remain
with the existing playback coordinator. VOD uses Aether's ordinary load path,
which classifies finite HEVC-in-TS HLS; forcing `nativeRemoteHLS` would bypass
that classification. Live HLS keeps its separately configured engine path.

Managed server renditions retain the provider's source audio choices, even when
the delivered stream contains only one audio track. Manual picks, imported
language preferences and restored selections renegotiate through the playback
coordinator. Source track IDs are never passed as rendition-local demux indexes.

This follows the single-player, server-selected-input pattern in
[Sodalite's player](https://github.com/superuser404notfound/Sodalite/blob/31799bde53e2d93384216b3f9b2523600896ef2b/Sodalite/Player/PlayerViewModel.swift).
It does not assume that another app's profile or comments override Plozz's
pinned engine API or provider contracts.

## Provider input capabilities

`PlozzigenMediaFormats` is the shared decoder-backed input list for Plex and
Jellyfin/Emby negotiation. It includes MP4, Matroska/WebM, transport/program
streams, AVI, ASF, Ogg, FLV and RealMedia, with their linked video/audio families.
MPEG-2, MPEG-4 Part 2, VC-1, WMV/WMA, Theora, RealMedia and supported FLV-era
codecs are not rejected merely because the old native-remux path lacked them.
The list is not a promise that every file or arbitrary codec/container pairing
works. Decoder availability, actual stream validity, transport, output and
provider policy still matter. DASH is not advertised: compiled demuxers alone
do not establish a supported remote-input path.

Native-only capability profiles remain separate. Server conversion profiles,
quality budgets, selected versions/tracks and session maintenance are unchanged.

Automatic version selection uses that same Plozzigen input list rather than the
native passthrough heuristic. Single-server and merged-source recommendations
share the assessment; explicit and remembered selections still take priority.
The existing resolution/bitrate weights and equal HDR-format bonus remain.
Only a usable HDR hint earns the bonus, with Profile 7 treated as HDR10 under
the current base-layer policy. OS-reported HDR playback ineligibility suppresses
the bonus without rejecting an otherwise supported input. HDR eligibility is
not proof of a particular Dolby Vision/HDR10+ output mode. This does not probe
every candidate, promise real-time software decoding, add audio-quality bonuses,
or change the largest-file-first picker order.

## Deliberate native exceptions

- An `AVAssetDownload` package is an OS-managed asset, not an ordinary file.
- Separate trailer audio needs the existing `AVComposition`; Aether's single
  URL/reader load is not that composition.
- Constrained HEVC HLS retains the tested empty-`sdtp` fMP4 initialization repair.
  It uses Plozz's custom AVAsset resource loader, which Aether's URL load cannot
  accept. `HEVCInitializationPlaybackHostedTests` exercises the original
  rejection and actual decoded frames after repair, including seeking.
- Existing bounded alternate-engine/server-conversion recovery remains.
  A transcoded request is not eligible for arbitrary alternate-engine recovery;
  that ladder is not a substitute for preserving the initialization repair.

These are asset/API compatibility boundaries, not a blanket MP4, HEVC, HLS,
Dolby Vision or subtitle exclusion. Aether's AVPlayer-backed routes are still
native decoding; consolidation does not force software decoding or establish
lower CPU, I/O or energy use.

## Persistent playback diagnostics

`PlaybackDiagnosticJournal` records event-driven request/load/first-frame,
phase-change, failure, retry, stop and server-release evidence. Random
session/attempt IDs correlate retries without persisting server session IDs.
Typed failures are captured before teardown; output codec/range are separate
from source metadata and negotiated output. Live playback records the existing
typed failure evidence even when there is no server reporting callback; unknown
live provider identity remains unknown rather than being labelled IPTV.

On demand, `loading.positionSeconds` is the effective start passed to the engine
after resume rewind. `firstFrame` and `stopped` record the engine clock in whole
seconds only when it is ready. Native failure snapshots distinguish an item
with no buffered media at capture time from a missing or unread item.
Network-file failures in both the diagnostic attachment and the submitted journal distinguish
source resolution, a failed byte read, and a player failure without an outstanding
read error. They record whether bytes reached the player, a fixed classification
of the file prefix (for example EBML or HTML), and any available demux error code.
WebDAV evidence identifies the last opening request or failed read,
its HTTP status, redirect/delivery mode, requested and returned ranges, byte counts
and validator checks. Missing fields mean no observation, not a successful check.
No URLs, filenames, header values, media bytes or raw errors are exported.
Stalls, rebuffering and stops include available pipeline counters, including
dropped video frames; the journal's `discarded` count refers to diagnostic
entries, not frames. A missing journal before first playback is normal;
corrupt or unreadable files still produce a storage error.

Recording neither reads AVPlayer logs nor performs disk I/O. A utility queue
coalesces writes, retaining at most 256 entries and 128 KiB for 48 hours.
No new per-frame observation or polling loop is added. URLs, headers, titles,
account identifiers and arbitrary error descriptions are excluded. Storage
failures are explicit. `releaseFinished` means the provider release API returned,
not proof that the server deleted the session.

Settings' existing consent-gated diagnostic submission asynchronously appends
the journal to its attachment, rechecking reporting availability after export.
This is not an automatic per-event upload. The HUD remains separate.
The `playback-journal-disabled/enabled` performance-lab controls measure 10,000
notifications, synchronous admission separately, and completed persistence with
retention assertions; they do not establish physical-device frame pacing.

## Quality Capabilities by Engine

| Feature | Plozzigen | Native |
|---------|-----------|--------|
| Dolby Vision | ✅ (Profile 5/8; optional dual-layer path, see above) | ✅ (if server delivers DV) |
| Directly compatible spatial audio | ✅ (E-AC-3 JOC on the native path; software playback uses channel PCM) | ✅ (if stream has E-AC-3 JOC) |
| HDR10 / HLG | ✅ | ✅ |
| Full-timeline seek | ✅ | ✅ (if not live transcode) |
| PGS subtitles | ✅ (engine-owned subtitle paths) | ❌ (server burn-in needed) |
| Spatial audio conversion with heights | ❌ (disabled; ordinary channel audio remains available) | ❌ |
| DTS bitstream | Experimental on Apple TV; core only unless lossless formats are included | ❌ |
| TrueHD bitstream | Experimental on Apple TV when lossless formats are included | ❌ |

## Experimental HDMI audio passthrough

Apple TV only, off by default. In Settings → Playback → Audio, choose AC-3,
E-AC-3, DTS core, DTS-HD and TrueHD independently. Existing Standard choices
keep the first three formats; Standard + lossless keeps all five. With only
DTS core selected, DTS-HD can send its core; choosing only DTS-HD does not
enable ordinary DTS. Connect Apple TV directly to a compatible receiver
for these formats. In Apple TV Settings → Video and Audio, turn off Enhance Dialogue
and Reduce Loud Sounds. Under Audio Format, turn off Continuous Audio Connection
and turn on Dolby Atmos. Start playback at low volume: incompatible
equipment can produce loud static or silence even if tvOS accepts the output.
App volume adjustments cannot safely scale the encoded signal.

The on-demand player snapshots this device choice at load. Live TV, shared
or muted players, previews and separate audio sources do not opt in. The engine
requires an HDMI-only route, normal speed, no audio shaping and a compatible
transport. A non-HDMI output temporarily disables passthrough. Returning to
HDMI alone retries an eligible track once at the current playhead. Removing
headphones can pause playback; switching back does not override that pause. The
existing **Prefer lossless audio** setting still controls decoded audio where
bridging is needed. Volume Boost and song identification do not process HDMI
bursts. A receiver may take several seconds to lock after opening, seeking or
resuming. A successful load does not establish what the receiver decoded.

This is not a native compressed HDMI handoff. The [engine](https://github.com/brandomoore/AetherEngine/blob/983b6e528cdb14fb47fa0b23c43832860c891aee/Sources/AetherEngine/Audio/RemoteIOBurstOutput.swift)
sends IEC 61937 bursts as linear PCM through Remote IO. The sample-buffer
renderer keeps time without playing the bursts. Stereo transport checks the
HDMI clock and can use a short silent clip to restore it before sending audio.
On tvOS, channel-count and sample-rate negotiation runs off the main actor.
The engine orders those requests with session activation and teardown so a
slow audio-server reply cannot overwrite a newer load's configuration.
If the clock cannot be confirmed, playback falls back to decoding. Only
eight-channel transports use the `BitstreamMediaClock` trait and undocumented
Audio Unit property `2024`. This remains a compatibility and App Review risk,
not a supported Apple passthrough API.

Switching soundtracks rechecks eligibility. If Remote IO fails or the session
rate or mode changes unexpectedly, the fork silences the failed output and
retries at the playhead. A second failure on the same source falls back to
decoding. A receiver that silently rejects a signal cannot be detected this way.

[FFmpeg's S/PDIF muxer](https://github.com/FFmpeg/FFmpeg/blob/n9.1/libavformat/spdifenc.c)
builds MAT frames for TrueHD. The engine keeps bursts contiguous through
bitrate changes, uses access-unit timing to distinguish cuts from timestamp
variation, and waits for a major sync after a seek.

DTS-HD uses the stereo 192 kHz transport by default. Enabling DTS-HD or
choosing **Test** presents Standard and High bitrate together. High bitrate
requires explicit selection and resets when DTS-HD is turned off. Some receivers
play static in this mode. Declining a test of the other mode leaves the saved mode intact.
When DTS-HD is selected, detected DTS:X tracks decode rather than stepping
down to a stereo transport. For other DTS-HD tracks, a refused eight-channel
transport rebuilds the output for stereo. An oversized frame can lose its HD extension
without forcing subsequent frames to stay on the core. If the route refuses
192 kHz, the engine tries the DTS core only when DTS is also enabled.
Neither the setting nor a stream-copy diagnostic guarantees lossless delivery
or spatial playback. The optional object renderers remain disabled.

### Listening room

Starting a test stops theme audio and pauses music without clearing the queue.
Music resumes only on request. Opening the test prompt does not interrupt it.
The five format toggles use original 20-second 5.1 music samples, not library
media. Each test requests just its own format, starts paused and muted, and
requires the bitstream renderer before playing. Starting a test never changes
the saved selection. Standard DTS-HD tests 5.1 on a two-channel carrier.
The high-bitrate test uses a 24-second DTS-HD MA 7.1 track on an eight-channel carrier.
The player checks the active producer before unmuting and during playback,
so a step down cannot confirm the wider transport. Check the receiver’s reported input as well as the sound
before confirming. Stop, Back, interruption or a decoder fallback never count
as confirmation. Apple playback decodes the 24-second 7.1 FLAC reference to
LPCM without enabling passthrough. The output may be downmixed.

**Height speakers** sends a separate 28-second DTS-HD MA 5.1.4 track through
the same HDMI-only bitstream path without enabling or disabling DTS-HD.
After the five ear-level speakers, listen for front left, front right, rear
right and rear left heights at 14, 16, 18 and 20 seconds, then bass at 22
seconds. These are discrete source channels, not object metadata. A receiver
may ignore or remap them. The compatibility core contains only the 5.1 bed,
so hearing that bed does not establish height playback. Plozz does not
detect which speakers played.

The stage shows **source** positions. Four seconds of ensemble music precede
two-second cues in the order left, center, right, right surround, rear right
and rear left (7.1 only), left surround and LFE. Four seconds of ensemble
music close the sample. During both ensemble phrases every speaker in the
source layout lights up. Only the light travels between fixed positions;
bass pulses across the floor. Each 50 Hz envelope record contains the mix
followed by L, C, R, SL, SR, RL, RR and LFE levels. The height sample appends
TFL, TFR, TBL and TBR; its two ear-level rear slots are silent. The clock reads these
offline measurements without tapping or scaling encoded packets. Use
`python3 tools/generate-hdmi-samples.py --envelopes-only` to refresh the
lighting without re-encoding audio. No sample contains object extensions.

`python3 tools/generate-hdmi-samples.py` uses NumPy and FFmpeg to render the
score and check the channel isolation and envelopes. The committed DTS-HD MA
file was authored separately with the [ChimeraCraftHD XLL encoder](https://github.com/Arrestis/ChimeraCraftHD/tree/ef708d44b793d583d981f7ab9fe8cc0ca9bd783b/hd-suite)
offline, not linked into Plozz. For a new score, pair each 512-sample block of
the 48 kHz, 16-bit 5.1 master (L R C LFE Ls Rs) with its 768 kb/s DTS core
frame, mux as Matroska and rerun the generator.

For `Room-dtshd71.mka`, decode the 7.1 `Room-lpcm.flac` master in WAVE order
(L R C LFE Lsr Rsr Ls Rs). Pair each 512-sample XLL block with a 768 kb/s
5.1 core that folds each rear into its corresponding side at −3 dB.
`--envelopes-only` checks the decoded master and reconstructs the original
stream from all 2,250 high-bitrate bursts (`dtshd_rate` 768000).

Export the ten-channel source with `python3 tools/generate-hdmi-samples.py
--height-master .build/Height.wav`. The offline XLL encoder was adapted to
write two hierarchical channel sets: primary 5.1 and secondary Lh/Rh/Lhr/Rhr
(speaker bits 13/15/23/24, pair bits 5/15), with no embedded downmix.
Use five-bit Rice parameter fields, interleave the sets per 128-sample segment
in both the navigation table and payload, and pair each frame with the
corresponding 5.1-only core. `--envelopes-only` verifies the layout, compares
the decoded sample with the master and reconstructs the entire encoded track
from all 2,625 simulated 192 kHz type IV bursts. This checks software framing,
not a receiver or the physical link. Original audio
and offline authoring are not codec licensing or distribution clearance.

## AirPlay 2 / HomePod Audio Recovery

Native and Aether's AVPlayer-backed routes use `AVPlayer` +
`AVAudioSession`, so they can encounter the **AirPlay 2 / HomePod silent-drop**
that was root-caused and fixed for music. The cure (a full audio-session
deactivate→reactivate cycle — `setActive(true)` alone is a no-op), plus what
did/didn't work and how to port it to video seek/route-change handling, is
documented in **[airplay-audio-recovery.md](./airplay-audio-recovery.md)**.

## Source Code References

- Provider input formats: `Sources/CoreModels/PlozzigenMediaFormats.swift`
- Engine routing: `Sources/FeaturePlayback/EngineSelection.swift`
- Plozzigen adapter: `Sources/EnginePlozzigen/PlozzigenVideoEngine.swift`
- Engine factory: `Sources/FeaturePlayback/EngineFactory.swift`
- AetherEngine dependency: `Package.swift` → `brandomoore/AetherEngine` (patched upstream fork)

## History

Plozzigen replaced a custom local-remux engine (CRemuxCore + cue-table approach)
that suffered from audio/video desync, fragile resume behavior, and inability to
handle Plex content correctly. The prior engine's experimental branches are
preserved under `preserve/remux-*` git tags for reference but are not used.

AetherEngine was adopted because it solves the exact same problem (MKV → AVPlayer
with Dolby Vision, spatial audio and seeking) with a battle-tested pipeline. Plozz wraps it via
the `PlozzigenVideoEngine` adapter conforming to the `VideoEngine` protocol.

An earlier libmpv-backed `EngineMPV` engine (routed via `.hybrid`) was also
retired once Plozzigen covered the on-device decode path. Its source, build
scripts, and staged xcframeworks were removed; it's fully recoverable at the
`archive/mpv-engine` git tag.
