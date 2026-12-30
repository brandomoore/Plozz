# FeaturePlayback

Aether-primary playback coordination, engine-agnostic playback surface, resume
reporting back to the server, caption style rules, trickplay scrubbing,
and the diagnostics overlay.

On tvOS and iOS, Rewind on resume applies once when reopening a title or
resuming a viewer pause. Choosing a new position while paused takes precedence.
Scrub previews and automatic pauses do not arm a rewind.

On Apple TV, if preparation fails because the selected version is unavailable,
**Choose a version** offers the other files in the current inventory without
another discovery request. **Retry** still requests the original file. A server
fallback never silently replaces an explicit selection.

For Jellyfin and Emby movie/episode starts, `AutomaticPlaybackRecovery`
uses the normal negotiation response before an engine or progress reporter
starts. A source-specific unavailability or a tiny direct file contradicting
the advertised size and duration or audio can trigger another file on the
same account and item. Automatic ranks matching alternatives. First from Server
tries eligible files in provider order without reranking them by quality or
filename. Both modes make at most three file selections, not
parallel probes. Rejected sessions are released without reporting progress.
Failures are kept in memory for two minutes, scoped to the profile, account,
server user, item and file. Ambiguous network errors, rate limits, authorization
failures, explicit picks and ongoing quality changes do not
trigger version switching. This is not recovery from a mid-stream failure.

### Trailers before playback

The initial player presentation resolves the feature's source and version
before asking `CinemaPreviewDiscovery` for a queue. A resume, local download,
external handoff or in-player transition does not start a new pre-show.
By default, only the movie's own server can supply previews. An empty queue
starts the movie without library picks. Plex promotional trailers are opt-in.
In [Automatic](../FeatureSettings/README.md), an eligible server queue wins,
including a single custom pre-roll. An empty queue falls back to library
trailers; an authorization failure or cancellation does not. The managed
picker interleaves eligible movies in the profile's library order within the
same discovery deadline. A library disabled for trailers can still play the
main feature.

`CinemaPreviewSession` plays each existing clip through an isolated player.
The transport projects clip clocks onto a single segmented timeline; it never
adds clip time to the feature. Only a finished trailer goes into the
profile's trailer history. The history tracks the viewer's clip ID, not the
movie: a later trailer with a different ID is eligible after a teaser. A file
replaced under the same ID is not distinguished. Each identified movie appears
at most once per queue. Actions require an identified advertised movie.
Request uses the profile's [Seerr movie preferences](../SeerService/README.md)
even before an episode. The trailer pauses for choices and returns to its
previous playback state on submission or cancellation.
On iPhone and iPad, Watchlist and Request appear in the portrait playback
menu or in a separate group of icons beside the landscape track controls.
Request choices open after the menu closes, anchored to its ellipsis. The
skip controls share one row with the available Info and Cast tabs and use
the same untinted glass and reduced-effects fallback as the transport.

**Next Trailer** advances one clip (**Next** for custom pre-rolls or compact
layouts). **Skip All** starts the selected movie or episode immediately.
The final or only clip offers just **Skip Trailer** or **Skip** for a custom
pre-roll. Apple TV keeps focus on the primary action if it or
the departing **Skip All** button had focus. Seeking back restores both actions.

Skip, failed clips and unavailable catalogs fall through to the next clip or
feature; leaving playback cancels both. The feature's player isn't created
until that session has finished.

### OpenSubtitles during playback

**Use OpenSubtitles**, under **Subtitles → Downloading subtitles → OpenSubtitles**, lets the active profile search for a
different subtitle in the player, including on media shares. Guest access uses
the app's consumer key; a viewer can sign in to use their own allowance. Only
the login token and its API host are stored in the profile's device-local Keychain
entry, not the password. Builds without a consumer key retain server search.

Automatic downloading is a separate opt-in. It runs after a movie or episode
shows its first frame, not while browsing or preparing Up Next. Embedded,
adjacent, server-provided and cached tracks take priority. If a subtitle is
missing, Plozz checks the server first; a direct download requires a matching
release filename and language. This is not a content hash or a guarantee of sync.
For movies searched by title, Plozz filters out fuzzy results for other titles
and checks the release year when it is known.

Search doesn't spend a download. For an uncached direct selection, Plozz requests
one download ticket, then fetches the SRT without credentials. It caches the file
on this device for this profile and edition, without writing to the source.
Replay can reuse that file while the cache is retained. An uncertain automatic
ticket isn't retried automatically; manually choosing a different file can use
another download.

The optional tracker-playback callback carries actual engine-clock evidence at
bounded checkpoints and final stop, independently of server progress reports.
It retains one viewing identity across engine/request recovery, ignores metadata
runtime as evidence, and honors ordinary-watch suppression. App composition
captures profile, server viewer and opt-in tracker consent before playback.

Original HDMV disc navigation shares the existing player through
`VideoEngine.discMenu`; this module does not import the native runtime.
Java (BD-J) menus are excluded from distribution builds and retained only as an
explicit local Debug experiment. Unsupported menus retain direct title playback.
The profile default and transient entry intent keep direct playback separate
from menu navigation. Menu failures require an explicit retry or direct-play
choice, and menu clocks never reach ordinary watch reporting.
Stopping an unidentified menu/playlist also bypasses shell watch-state mutations;
the captured account/profile session is released separately without publishing
progress. Confirmed disc-authored subtitle choices are reapplied after a load
clears the live overlay, without changing profile or series defaults.
Disc actions on mobile use a native menu anchored to the disc control; only
playlist selection opens a shared sheet. TV dialogs use native bordered rows
without individual glass highlights and remain in the player hierarchy so
presenting one does not tear down playback. TV action-to-picker transitions
wait for dismissal.
Startup loading follows first-play setup, not an implicit top-menu request:
authored movie playback returns to normal controls after its first presented frame.
Nonfatal disc notices use the shared transient status toast across menu and movie
surfaces. Audio warnings require ready playback and a known missing transport PID;
pending track discovery or a representation switch is not an unavailable track.
Disc presentation retains localized resources until rendering. Native failures
keep their diagnostic detail in logs while presenting localized actionable copy
or the shared menu-unavailable message.
See [disc navigation](../../docs/playback-engines.md#original-disc-navigation)
for the initial compatibility and track-selection limits.

## Responsibility

Automatic video upscaling uses the shared metadata classifier before engine
load. An episode without animation hints may query its exact series through
the current provider, with a two-second cooperative timeout and source-account validation.
Unavailable or unrelated metadata is logged and selects the general-purpose scaler; cancellation
does not continue loading. Explicit Standard/Animation/Off skip this lookup.
Automatic keeps a 1280x720 source ceiling even when series metadata selects the
animation scaler. Only explicit Standard or Animation opts in through 1080p.
Native playback is unchanged. The engine still owns decoded-format, resolution,
display and route eligibility; metadata never enables HDR or 4K enhancement.

The player also offers a session-only upscaling override on seekable, reloadable,
URL-backed AetherEngine video. TV uses Playback > Upscaling; mobile uses
Video > Upscaling. Switching reuses the engine's session-preserving reload,
not a fresh provider load, retaining the playhead, pause intent, track choices,
subtitle timing and audio offset. This is not a seamless A/B switch.
Automatic uses the same source-scoped metadata classification as initial load.
Only one change runs at a time; stop/new-load cancellation fences stale results,
and failures leave the selected control unchanged with visible feedback.
Custom-reader shares, interactive disc menus, separate audio and Live TV do
not offer this switch. The saved profile default is never changed.
Transient empty track lists during session reloads do not clear secondary
subtitle selection or styling; readiness triggers reconciliation with the
replacement tracks.

Audio Sync is available on AetherEngine routes that can retime audio and
re-anchor playback. TV's Audio header opens the shared single-focus settings
control; mobile exposes Audio Sync in the Audio menu. Both use 10 ms steps
and Reset. On-demand playback allows ten seconds in each direction, matching
Kodi's default range. Live TV retains its two-second limit because the wider
read-ahead and restart preroll apply only to on-demand sources.
Positive means audio later,
negative earlier. TV Left/Right holds repeat and accelerate to 50 ms steps.
Buffered direct-rendering PCM changes the audio queue without seeking or moving
the video clock. When live correction is unavailable, the shared audio editor
previews immediately and waits 600 ms after input settles before committing.
Rapid taps, successive swipes and holds accumulate one pending value; no commit is
scheduled during an active swipe or hold, including at the bounds. This is independent of play/
pause state. Reset supersedes pending work; cancellation, dismissal, backgrounding
and a new playback session discard unapplied previews. Native
loopback and other unsupported formats still seek/reload on that final commit.
Audio may briefly skip/repeat during a correction; output latency still applies.
Large offsets can require a reload and temporary silence when the required
samples are not buffered; the wider range does not imply live coverage of every value.
No format or route is downgraded to enable the feature. Offsets reset with a new stream. Native AVPlayer, remote bypass,
audio-only sources and live streams without an engine rewind window do not
advertise this control. Live controls use the same engine capability and offset;
their editor, TV stepper, mobile stepper and final setter share the narrower range.

TV Subtitle Sync uses the same single-focus settings stepper and Reset. Its
existing 50 ms steps and +/-10 second range are unchanged; held Left/Right repeats
without losing focus at the limits. Subtitle offsets apply immediately to the
overlay timeline, with no audio-style reload debounce.
Both sync controls opt into distance-based remote swipes: a short swipe keeps
the fine step, and continued travel adds a step per 20 points without requiring
another gesture. Longer swipes move farther, with no momentum after lift.
Taps, held-arrow timing, value limits and compact styling remain unchanged.
Both sync panels give the compact stepper a full-width native focus section so
Back, the control and Reset remain vertically reachable. On submenu entry,
Back and Reset become eligible only after the stepper reports actual native
focus; writing the panel's row FocusState does not focus a separately hosted
stepper. This entry gate resets on reopening, not on ordinary Up/Down movement.
Reset clears the offset and explicitly returns focus to the stepper's own
button. Disabling Reset at zero does not itself move tvOS focus; the next Up
from the stepper must reach Back.

Automatic on-demand subtitle selection applies the profile's **SDH subtitles**
preference to embedded tracks and external files, including network shares and
offline playback. Prefer SDH falls back to regular subtitles in the chosen
language; Only SDH is strict, including remote search/download. Full dialogue
still outranks forced-only passages unless the subtitle mode is Forced Only.
Forced Only leaves subtitles off when no forced track matches the preferred language.
Remembering a forced track keeps that choice on resume and later episodes, even
when the track number changes. An older language-only choice still respects
the current title's Forced Only mode, including on server-transcoded playback.
Manual choices and remembered Off take precedence. Server conversion, native
rendition matching, and bitmap-engine routing preserve the selected SDH class.
Provider flags and explicit SDH/CC track titles identify accessibility tracks;
unlabelled content cannot be assumed to contain SDH cues.
The debug playback journal records each automatic subtitle decision, including
the effective SDH preference, remembered-choice precedence, selected track, and
bounded language-match/accessibility flags without track titles or URLs.

- **Engine abstraction** — `VideoEngine` protocol + the two seam files:
  - `NativeVideoEngine` — the always-shipped AVPlayer-backed engine.
  - `EngineFactory` — closure-based factory that the composition root
    (`AppShell`) wires up. The on-device decode engine (Plozzigen /
    AetherEngine) is injected here as a closure, so `FeaturePlayback`
    never imports `EnginePlozzigen` directly. This keeps the dependency on
    the FFmpeg xcframeworks out of the rest of the app.
  - `EngineSelection` chooses Aether without codec/container/subtitle gates.
    Native owns OS-managed download packages, separate trailer audio, and the
    constrained HEVC-HLS initialization repair; bounded recovery is retained.
    The adapter loads the server-selected source, never a preview-only original.
    See [playback engines](../../docs/playback-engines.md#routing-logic).
- **View model / view** —
  - `BorrowedTrailerPlayer` hosts the same TV transport and seek coordinator over
    the hero's existing AVPlayer and persistent video surface. The app shell
    injects this presentation into Home, keeping feature modules independent.
    Up requests controls with the manual interaction delay; the Trailer button
    opens the same surface without showing controls.
    It does not resolve a source, start provider reporting, change display mode,
    or stop the borrowed player on dismissal. Only available transport capabilities
    are exposed; the hero owner restores ambient playback and mute state.
  - `PlayerViewModel` orchestrates engine lifecycle, audio/subtitle
    selection, scrub state, resume, and progress reporting.
  - Resume progress is saved independently of Continue Watching eligibility:
    `ContinueWatchingPolicy` requires 5% of the duration, bounded to 5–60 seconds
    (60 seconds when duration is unknown). Provider-supported trailer progress
    is preserved, but trailers never appear in Continue Watching, converge onto their parent,
    or scrobble their parent's identity to trackers.
    This client-side visibility rule does not override server resume policies.
    A brief play alone never earns an episode a card or displaces an independently
    established next episode. That suggestion still starts at the beginning.
    Plex can accept a short progress write without retaining a resume offset;
    live verification observed that behavior at 60 seconds and below.
    Plex trailers and special features additionally retain a device-local,
    profile/account/server-viewer-scoped resume fallback; ordinary movies and
    episodes remain server-managed. See ProviderPlex's extra resume contract.
    Tracker playback samples honor the same original-item and resolved-extra
    exclusions as scrobbling, without suppressing provider progress reports.
  - `PlayerView` + `CustomPlayerContainer` host the engine's vended
    bare video surface and overlay the shared transport chrome.
  - `PlayerCardMetrics` scales touch-player typography to a wide-tablet maximum
    of 24-point titles, 17-point body text, and 14-point metadata. Card geometry,
    weights, and controls retain their existing styling; TV keeps its separate
    across-the-room type scale.
- **Song identification** (#351) — `SongRecognitionKit` shares matching,
  expiry, tap lifecycle and service links with the native Mac player.
  `EngineTransport.DecodedSongTap` supplies the same bounded stream on both
  software and loopback video routes. `SongRecognizer` feeds the engine's
  decoded-audio tap (not the microphone) to ShazamKit's streaming matcher while
  a title plays, when the profile's **Identify songs** setting is on. A song is
  shown beside the Info card only after a second match whose offset advances
  consistently with rendered source-time progress; sound-effect albums and genre-less uploads are ignored. A skip clears
  the song. Errors (offline, service unavailable) show nothing and rest the
  matcher for 30 seconds with the audio tap removed. Pausing also removes the tap
  while retaining the displayed song; seeks clear it and restart analysis only
  after the seek settles. Engine handoffs replace the recognition owner. A generation-scoped owner
  rejects late results and teardown from superseded sessions. The adapter pulls
  directly from the engine's bounded PCM stream without a second queue or a
  per-buffer main-actor forwarding task. A cancellable pacer holds decoded-ahead
  audio until its end is within 50 ms of `audioTapPresentationTime` (the engine's
  rendered source PTS, not a normalized scrub position). Pending chunks wait in
  cancellable 100 ms intervals; chunks covered by the sampled clock reuse it.
  No additional PCM queue is introduced. Upstream overflow remains bounded and
  marks a discontinuity instead of blocking playback. Audio discontinuities restart matching
  rather than stitching unrelated samples. Only supported Plozzigen routes take
  part; standalone native playback and remote-HLS/server-transcode bypass
  return no tap. On Apple TV the compressed software route also skips the
  tap so HDMI passthrough does not start a separate decoder for recognition.
  `SongRecognitionModel` independently expires the card after
  25 seconds without an accepted match. Pausing preserves the remaining lifetime;
  resuming restarts it even if the new matcher never returns a result. Repeated
  accepted sightings renew expiry without changing equal observable state, and
  cancelled timers cannot clear a newer song.
  The separate neighboring card (stacked on phones) places a rounded square album cover beside the song
  details, matching the Info thumbnail's height, content insets, and shared media-edge
  treatment on wide layouts.
  TV song cards reuse Continue Watching's over-video focus treatment and
  reduced-effects fallbacks. Info actions receive focus before the song becomes
  eligible; Right can then continue from Restart through episode actions to the
  song. The visible panel allows focus lift/shadow overflow, while the parked
  panel still clips its shadow. Song titles and artists wrap rather than
  truncating to fixed line counts. Mobile retains the shared Info panel surface.
  Selecting a song offers Spotify, Apple Music, YouTube Music, Amazon Music,
  Deezer, and TIDAL, in that order. Apple Music uses the exact recognition link
  when supplied and is omitted otherwise; the other services search by title and
  artist. YouTube Music replaces regular YouTube. The first four follow global
  music subscription shares in
  [MIDiA's Q4 2025 report](https://www.midiaresearch.com/blog/music-subscriber-market-shares-q4-2025-the-chess-board-is-set)
  (published June 2026). Deezer and TIDAL follow as smaller services; that public
  chart does not rank them individually. This is a static approximate popularity
  order, not a live or country-specific ranking.
  The chooser pairs album artwork with wrapping song
  metadata above full-width native service buttons, rather than inline text links.
  TV uses a compact floating card with scroll fallback, the shared detail-dialog
  heading, and extra space around song metadata; iPhone/iPad use an inline
  navigation title and native sheet sizing. All service rows use an external-open
  accessory. Bundled monochrome service marks inherit
  the native control's contrast. Apple Music, Spotify, YouTube Music, Deezer, and
  TIDAL marks come from
  [Simple Icons](https://github.com/simple-icons/simple-icons/tree/1bb2f6e6ea50f920de8d2f3d273ae48564a5eaee/icons)
  under CC0 (see `Resources/SongServiceIconsLicense.txt`); trademarks remain their
  owners' property. Amazon Music uses a generic system music-note symbol:
  [Simple Icons removed Amazon assets pending permission](https://github.com/simple-icons/simple-icons/pull/13056).
  Searches use the title and artist, not inferred service track IDs, and need no
  catalog API or account connection in Plozz. The destinations are public HTTPS
  search routes, not an in-app streaming integration; playback on those services
  may require an account or subscription. YouTube Music's
  [OpenSearch template](https://music.youtube.com/opensearch?locale=en_US)
  uses `search?q=`, while Spotify, Amazon Music, Deezer, and TIDAL use an encoded
  path component. Deezer publishes its
  [OpenSearch template](https://cdn-files.dzcdn.net/xml/opensearch.xml);
  Amazon Music and TIDAL's path routes are also listed in
  [DuckDuckGo's public search shortcuts](https://duckduckgo.com/bang.js).
  TIDAL redirects `listen.tidal.com` to `tidal.com`; its anti-bot page prevents
  automated end-to-end search verification. No third-party native-app handoff is
  guaranteed. TV attempts
  an installed universal-link handler; if unavailable, it shows a locally
  generated QR code for the selected service. App routing depends on that app's
  supported links. The chooser retains the selected song if recognition expires.
  Space is used only while a recognized song card is visible. Without a match,
  Info keeps its full width and phone layouts have no empty row or gap. Song
  appearance, expiry and availability changes preserve the Info view's identity;
  disappearing song focus returns to Playback Info. `PlayerSongLayoutPreviewTests`
  captures the production controls over native video with a seeded song match.
  Opt in with `TEST_RUNNER_PLOZZ_SONG_PREVIEW_DIRECTORY` pointing to an owned
  directory containing `film.mp4`, `still.jpg`, and `album.jpg`; these captures
  are layout evidence, not evidence of a live Shazam result.
  The [performance lab](../../docs/performance-lab.md#song-recognition) exercises
  real local-catalog recognition separately. Fingerprinting is not free, and
  simulator measurements do not establish device energy or native-route cost.
  Matching Apple's music catalog also requires enabling ShazamKit under the
  app identifier's **App Services** in the Apple Developer portal, separately
  for each app ID including the Mac app. Local custom catalog tests and hosted
  fixtures do not verify that service authorization.
- **Subtitle rendering** — `SubtitleOverlayView` draws in-app captions from
  sidecars, Plozzigen decoders, and `NativeSubtitleCueOutput` for native legible
  tracks. `SubtitleStyleRules` remains the reduced AVPlayer styling adapter
  for system-owned external presentation.
  Live cue replacement compares timing and payload, not only cue IDs: revised
  text, styling, placement, or bitmap frames reach both subtitle lanes even when
  the decoder retains an ID. Unchanged active cues do not republish on clock
  ticks; immutable bitmap identity is compared without reading pixels.
  Core Text views are configured before their first measurement and measure
  the current cue before UIKit updates, avoiding empty or stale line dimensions.
  A per-cue cache keeps at most four measured layouts so speculative sizing
  does not replace the glyph paths for the accepted view size. Zero-width
  probes do not shape text; unchanged measurements and control-only repositioning
  reuse cached paths. Configuration changes clear the cache.
  Shadow and outline exclusion subtracts the winding-rule glyph silhouette,
  preserving real letter counters without exposing overlapping font contours.
  The exclusion path shares the layout cache; translucent text joins receive
  only their normal fill, including with raised or depressed edges.
  These updates do not depend on pausing or revealing controls, and do not
  change saved positioning, subtitle offsets, or cue end times.
- **Native-only video assets** — when that engine is selected, tvOS feeds the resolved URL directly to
  AVPlayer even when sidecars are available. Track menus still use provider
  tracks; the owned overlay authorizes and fetches selected SRT/WebVTT sidecars.
  Embedded captions retain native cue extraction. Local files on every platform
  also keep their original asset, preserving selectable audio and saved captions
  through the owned overlay. Injecting a local MP4 into the HLS wrapper is not a
  supported file-delivery route and can prevent playback entirely. iOS retains
  `SubtitleHLSComposer` / `SubtitleInjectingResourceLoader` for remote non-HLS
  sources; real provider HLS, trailer audio composition, and Plozzigen are unchanged.
  Saved sidecars use the in-app overlay, not native PiP/AirPlay caption injection.
  For original playback, each native audio row selects its exact audible option.
  Unambiguous provider matches keep their IDs and labels; otherwise the menu
  uses the asset’s own choices without assuming provider order. A manual choice
  takes precedence over startup language preferences. Multi-track diagnostics
  follow AVFoundation’s confirmed selection, including while paused. A field
  that cannot be attributed to that option stays unknown. Managed server
  rendition changes and live-stream sampling retain their separate paths.
- **Trickplay scrubbing** — `ScrubGeometry`, `ScrubThumbnailProviding`,
  `TrickplayThumbnailLoader`, `PlexBIFThumbnailLoader`: focus-driven
  scrub bar with per-provider thumbnail loaders (Jellyfin "trickplay"
  PNG/JPG tiles + Plex BIF). When the server has neither,
  `GeneratedScrubThumbnailLoader` decodes keyframe stills on the device from
  the original file through `ScrubStillExtracting`, which Plozzigen supplies
  via `EngineFactory.makeScrubStillExtractor`. On-demand playback disables the
  engine's separate background preview reader so it does not fetch distant
  parts of the file for thumbnails nobody requested. Pending requests in the same
  two-second cell share one decode. The shared preview coordinator completes
  one request at a time and retains only the latest pending position, so
  continuous scanning cannot starve the decoder. Cache hits remain immediate;
  late results cannot overwrite them or cross a direction reversal. Transient
  misses retain the last useful frame. Clearing a preview cancels generated
  extraction, and a replacement waits for cancelled work to finish rather than
  opening another decoder concurrently. Server index/tile warmups remain reusable.
  TV touch swipes separately pace preview requests using the smoothed finger
  speed: up to 30 requests/second for precision below 500 points/second, easing
  down to four/second above 2,500 points/second. The playhead still follows every
  input. Deferred requests use the latest position, remain anchored across
  flick-bridged swipes, and catch up when motion slows; reversing requests a new
  frame immediately. Commit, cancellation and teardown discard pending requests.
  Held directional scanning, button skips, and mobile scrubbing are unchanged.
  For a tvOS Debug launch with `PLOZZ_REMOTE_TRACE=1`, the playback journal
  pairs `CONTACT` (relative travel, peak displacement and duration) with `PAN`
  (axis decision or undecided lift) by contact timestamp. Distances are points
  and velocities are points/second. Contacts below UIKit's pan threshold
  have no `PAN` entry. A normal relaunch disables capture.
  Final settling may require finishing the current extraction and one latest
  extraction; this trades a bounded extra decode for continuous motion feedback.
  The opt-in `seek-generated-*` and `seek-plex-bif` workloads in
  [the performance lab](../../docs/performance-lab.md) cover this contract.
  Playback teardown invalidates stills and
  closes every network-reader clone before awaiting transport drainage, even
  while the outgoing preview view remains mounted. Original-quality Plex,
  Jellyfin, and Emby transcodes retain a preview-only original source; reduced
  streaming quality and offline playback never use it. Missing BIFs (404/410)
  fall back permanently, while timeout/rate-limit responses remain retryable.
- **Diagnostics** — `PlaybackDiagnosticsSampler` +
  `PlaybackDiagnosticsOverlay`: opt-in HUD with engine, codec, bitrate,
  dropped frames, etc. The Aether adapter supplies `AetherEngine v<version>`
  from the linked engine's public version API for both VOD and Live TV.
  Delivery stays a separate Direct Play/Remux/Transcode fact.
  `PlaybackDiagnosticJournal` separately retains bounded lifecycle and typed
  failure evidence for Settings' consent-gated Send diagnostics action. Recording
  is event-driven, disk work is off-main, and no HUD polling is enabled by it.
  On-demand failures retain quality/codec preference, source range, failure
  stage, first-frame state and the selected route. A native item is pinned
  before retry/teardown; the shared `NativePlaybackFailureCapture` reads its
  numeric error chain, last four error-log codes and latest access counters
  off-main, with a 500 ms deadline and at most two active readers. The initial
  failure explicitly marks a pending capture; its `failureEvidence` event keeps
  the original attempt even if playback has moved on. Missing, busy and timed-out
  captures remain distinguishable. No descriptions, addresses, headers or
  identifiers from player logs are retained. Export can report a still-pending
  capture rather than block the UI or imply complete evidence.
- **Display matching** — `DolbyVisionDisplayCriteria` /
  `VideoEngine.preventsDisplaySleep`: AVKit display-criteria match + platform-specific keep-awake.
  Mobile playback owns a foreground presentation lease through startup and
  buffering; pause, failure, EOF, backgrounding, and dismissal release it.
  tvOS continues to follow actual engine playback.

## Live channel recovery

Live video dimensions are sampled by the existing player monitor and passed as
an explicit input to the retained video surface. A late aspect ratio or a format
change updates Normal/Crop/Stretch geometry without a zoom gesture, retuning, or
resizing the subtitle overlay; no additional polling loop is created.

On iPhone and iPad, the Live TV guide's inline preview uses the shared
previous/play-pause/next controls and an in-place fullscreen action.
Fullscreen also exposes a bottom-trailing inward-arrow action to return to the
preview, matching the expand control's placement; the top-left Close remains.
Mobile fullscreen video in Normal uses the full player bounds. The cutout-safe
Auto-crop level still respects horizontal cutout insets. Controls keep their own safe area.
Showing or hiding controls, including opening Info with a recognized song,
does not resize the picture. In landscape the two cards size to the width
inside the transport margins; the episode still yields before the actions do.
The status bar and persistent system overlays hide with the
fullscreen controls and return when controls are revealed or fullscreen ends.
The mobile fullscreen playback cover opts out of iOS 27.1's vertical system bar,
so iPhone Duo does not reserve a side strip beside the video and custom controls.
This is a stable presentation policy, not a controls-visibility toggle; physical
safe-area protection, aspect-ratio fitting, and the browsing/embedded Live TV
page's native bars are unchanged.

On iOS 27.1 and later, an active horizontal display division puts fullscreen
video and subtitles above the fold and the existing touch controls below it.
Both panes accept playback gestures. The title, timeline and actions have their
own rounded glass tiles. In tabletop mode each native menu opens from its
own button, including its glass background. Brightness and volume flank the playback buttons
at full row height when level gestures are enabled. Each tile shows a faint
level that brightens on touch. Drag vertically to adjust without shifting the playback buttons.
Buttons and level sliders share the same native press lift, limited to
3 points into the 8-point gap between tiles.
Scrubbing expands the timeline into the rows above and below while keeping
its center steady. Tap the empty strip below the tabs to hide the controls.
Opening an on-demand panel raises the tabs just enough to fit the card below,
replacing the playback tiles, level controls and timeline. The panel fades in once the tabs
settle. Switching tabs keeps the row in place. Tab labels share the available
width and scroll horizontally if they cannot fit. Landscape panels use the
same height even when Info reserves space for a song match.
Opening a menu blocks input without removing the level tiles.
The lower pane mirrors a small copy of the current decoder frame without
adding a material tint or boosting saturation. The blurred
reflection is brightest near the fold and diffuses at both edges
as it fades into black. The image extends past the fade
so the whole frame isn't compressed into the visible glow.
While folding, the mirror can appear in unused space below the picture
before the horizontal division activates. At 90 degrees it reaches the
bottom edge. Closing farther shortens the bottom fade, while opening toward
flat contracts, softens and dims the reflection.
The picture eases into and out of the upper pane when the division changes
state. The mirror fades in when its first frame arrives.
Reduce Transparency leaves the lower background black. Flat
and book layouts, inline previews and external displays keep their usual layout.

The engine, video surface, and its native parent remain mounted across expansion, return,
and rotation. Dark inline previews mirror that same compositor surface above, below,
and into available side gutters with native blur and gradual transparency fades.
Light pages instead use a bright, hue-derived gradient, not dark mirrored pixels.
At most twice per second, a scoped native video output or the software renderer's
borrowed enqueued frame supplies a 24-by-14 color sample. Core Image reduction runs
off the main actor; three gradient colors crossfade without per-frame SwiftUI updates.
There is no second player, decoder, demuxer, or software display readback. The software
sample can lead the picture by its render queue. Black/neutral areas add no invented hue.
Source generations reject stale asynchronous results, paused pictures do not resample,
and hidden/detached/background previews release their output and sampling task.
The production `LibraryLiveChannelEngine` wrapper forwards frame readiness and
software-frame access only for its current, ready source; direct-decoder tests
alone do not cover this Live TV integration boundary.
Pictures with space on both horizontal sides use the shared content corner radius.
The glow follows the page theme independently of dark player controls. Dark pages
retain their original reflection treatment without sampling. Only the surrounding
mask fades; the playing picture's opacity does not change.
Both appearances keep reflection bounds during channel changes and retarget
interrupted fades from the currently displayed state. Both start their three-second
fade-in without a dwell delay and fade out over 0.6 seconds. Sampled colors
crossfade over 0.6 seconds without restarting the reveal. Channel changes stop sampling immediately but
keep the light-mode glow's bounds while its old colors fade out; no decoded
frame is retained for the fade. Reduce Motion disables these color animations.
Leaving the visible inline presentation clears its colors and animations immediately.
Fullscreen, multiview, external playback, and Reduce Transparency disable the reflection. Reduce
Transparency retains inset-picture rounding; fullscreen restores the unmasked,
black-backed video surface.

Apple TV Multiview uses a separate soft audio indicator behind the
audible picture: a 96-point color stroke with a 96-point blur at 36% opacity,
not a focus border. The narrower bright band starts fading closer to the picture;
the unchanged outer blur keeps a similarly broad, gradual tail into the surrounding
black without changing picture size.
It reuses the same 2 Hz, 24-by-14-pixel color sampler
and native/software frame access. Neutral footage uses a faint neutral glow.
The indicator starts fading in as soon as the video becomes audible and fades out
when another video takes over. Fade-in takes three seconds; fade-out and palette changes retain
their 1.5-second duration, retargeting from their displayed state without resizing
or replacing the renderer.
Moving focus to the toolbar leaves it
on the audible video.
When the video is not visibly focused, a rim uses a brighter tint of
the same sampled colors at 44% opacity, with a width of two physical pixels plus
one point. A one-pixel-radius dark shadow separates
the rim from bright imagery. This treatment does not change the broad glow,
picture bounds, or decoder sampling; it hides during native focus.
Muted, unavailable, hidden, fullscreen, external, unauthorized, and background pictures stop sampling;
Reduce Transparency removes the indicator and Reduce Motion disables its fades.
The existing Audio on/Muted accessibility value remains authoritative.

Multiview retains one native card and renderer host across idle, editing and
fullscreen layout changes. Focus never detaches the live output into a separate
window bridge. The native sheen, caption, glow and picture share one motion
container; TVUIKit's default focus sizing is applied there rather than through a
second content transform. Entry starts from the displayed frame and takes half
a second. Ordinary focus changes use the native focus animation coordinator,
interrupting entry from its current presentation when necessary. Reduce Motion
bypasses the surface animation.

When loading a new mobile native source, disconnect the outgoing player from
the retained `AVPlayerLayer` before teardown and replacement. Retuning must
present real video frames on that same surface, including on iOS 27.1.

On tvOS, temporary scene inactivity from Control Center or Siri does not issue
a player pause, cancel a live seek, or reload the stream. Playback and explicit
pause intent survive the overlay; genuine system audio interruptions remain
engine/OS-owned. Actual background entry (Home, sleep, or switching apps) still
checkpoints and suspends VOD and tears down live playback. Foreground recovery
keeps its existing play/pause policy.

On iPhone and iPad, **Settings → Playback → Player → Start Picture in Picture
automatically** defaults on per profile. It applies to playing inline video,
including Live TV, but not paused video, radio, disc menus, multiview or an
iPad app running on a Mac. Turning it off leaves manual PiP, AirPlay and
background audio independent.

On iPhone and iPad, a non-interactive external display scene hosts the fullscreen
video and subtitles at the display's preferred mode. On iOS 27 and later, the
device player registers a scene accessory for its entire presentation, including
recovery. Earlier systems connect the scene from the manifest. Transport controls stay
on the device. Guide previews, multiview, interactive menus, PiP and AirPlay
do not use this output. During external playback, iPhone allows Auto-Lock.
iPad keeps the foreground playback wake lease because Auto-Lock can blank
the connected display. When the fullscreen controls hide during playback,
the iPad dims its own screen to minimum brightness. Showing controls, pausing,
leaving the foreground or disconnecting restores the prior brightness unless
the viewer changed it elsewhere. This is not screen sleep.

Both request continued background playback. If the external window goes away
while the device scene is inactive, the frontmost player keeps its session
only while the same HDMI, DisplayPort or Thunderbolt audio route remains.
Losing that route or returning without a display ends this exception.
The system and adapter determine whether video remains visible after a manual lock. If iOS
backgrounds the entire app, Aether's software renderer switches to audio only
outside PiP. Disconnecting restores local playback and the user's background
audio policy.

Only AVKit initiates automatic PiP. An eligible player stays playing through
inactivity (including Control Center); VOD checkpoints without capturing a
tvOS clock-reset snapshot. `AutomaticPictureInPictureHandoff` allows up to
three seconds after background entry for AVKit's will-start callback. The
system preference is not readable, so a declined start may produce no callback.
For Live TV, the player's scene deactivation reserves the guide's authorized
stream before the guide backgrounds. Both this pending handoff and manual PiP
use `.continuesIfPossible` on the retained AVPlayer and any replacement.
The inline picture stays in place until AVKit takes over. Neither path issues
Play over a viewer's pause.
Without a handoff, or if the presentation fails or ends in the background,
normal suspension resumes: live streams stop and VOD pauses unless another
route or background audio keeps it playing. Returning cancels the wait.

Movie/episode loads explicitly select non-mixing `.playback` / `.moviePlayback`
audio on tvOS and iOS/iPadOS, including when an engine instance is reused.
Browsing trailers and theme music retain their non-interrupting mixing policy,
but that process-wide setting must not carry into primary video playback.
Both engines restore `.longFormAudio` for tvOS video after a mixing preview.
Plozzigen declares the category off-main before loading, preserves an existing
playback route-sharing policy on iOS/iPadOS, and leaves activation to the engine. Muted or
shared-session channel players do not claim this policy; live multiview keeps
its existing ownership.

Live source-reset recovery retains its three-attempt cap and 20-second minimum
spacing. `LiveChannelRetuneBudget` replenishes attempts only after five minutes
of observed playing state, a presented frame and advancing playback position.
Pause, suspension, buffering, seeking, new loads and missing/stale clock samples
discard healthy credit. The existing monitor samples this policy; no additional
watchdog, periodic reload or engine-phase inference is added. See
[Live TV reliability](../../docs/live-tv-reliability.md).

## Player appearance

**Ambient Mode**, next to Zoom in the player, softly lights the black bars with
colors from the video. It is off by default and remembered per profile on Apple
TV, iPhone, and iPad. It applies to local fullscreen playback, including live
channels, without changing picture framing, subtitles, or the existing Live TV
preview and multiview effects. The glow falls off over a distance relative to the
screen, not the width of each bar: narrow bars stay lit to the edge, while wider
bars have room to darken gradually. The player uses its displayed video bounds and,
on supported engines, its existing active-picture detector for bars encoded in
the video. No color sampler runs when the picture fills the player. The first
sampled color starts the same three-second fade-in as Live TV, with no dwell delay;
later colors change without restarting it. Reduce Transparency disables the
effect; Reduce Motion shows the sampled colors without animation.

**Circadian Mode** sits beside Ambient Mode in the player's More menu. On and
Off are listed in that order, with a checkmark on the active profile's selection.
Each profile keeps its own settings on each device; neither iCloud sync nor
device setup transfers them. A settings refresh for the same profile keeps the
player and the visible tint connected to the same Circadian settings model.
On reveals the schedule, warmth and dimness below a divider. On Apple TV, this
inset line uses the same HDR-aware stroke as the menu header. Off hides the
settings without resetting them. On follows the schedule; it does not mean
the picture is tinted outside the scheduled hours. On iPhone and iPad, the
Warmth and Dimness menus stay open as you select levels to compare the picture.
Auto shows the sunset-to-sunrise hours for the selected location;
Manual lets you edit both times. On iPhone and iPad, the player's native menu
stays over the video while you adjust either clock by hours, quarter-hours or
single minutes. Choose Always On to apply the tint regardless
of the hour. Editing a schedule doesn't change the fade duration.

**Continue Watching** uses Home's visible row and profile-scoped artwork, label,
and playback-detail preferences. Artwork + logo, thumbnails and portrait posters
reuse Home's artwork renderer, including spoiler protection and fallback rules.
The player owns geometry: every horizontal card fills the same fixed-height
stage as Chapters, fitting its artwork width to the measured caption and chosen
aspect ratio. Hiding labels returns that space to the artwork. Framed cards use
Chapters' surface and focus clearance, with the same `contentPadding` inset as
Info. Captions add only a four-point horizontal inset; top and bottom padding stay
equal, with no extra footer or reduction in artwork size. Hidden labels keep the
full artwork area. Borderless cards retain their own caption padding and omit the
glass. Reduced-transparency fallbacks remain available.
Phone portrait keeps the existing bounded, compact vertical-list layout, with
the same row height and natural content sizing as Chapters. Playback details
and progress-only bars sit beside the small artwork rather than shrinking Home's overlays.
The Continue Watching button label defines the whole rounded card's touch area,
including artwork and padding, even with labels hidden or a borderless surface.
The shared artwork renderer stays non-interactive; taps must not fall through
to the player's background gesture surface.
Home's Showcase background and absolute card sizing are not copied into playback.
Narrow artwork keeps detailed playback indicators on one line. It uses the same
fitting order as mobile Home: drop the play glyph, then the progress bar, before
reducing text. The fixed-height player additionally prioritizes remaining time
over an episode qualifier rather than stacking the decorations or wrapping text.

Settings > Playback > **Player tabs** controls Chapters, Cast, Episodes, Playlist,
and Continue Watching independently on TV, iPhone, iPad and native Mac. All five default on;
existing Continue Watching choices are preserved. Info is always available.
The profile-scoped preferences filter the shared tab list without changing its
order or fixed panel height. Enabled tabs still require relevant content.
Hiding Episodes or Playlist does not disable their playback contexts, autoplay,
or the Up Next card. If an open tab loses its content, its panel closes and a
later TV card entry falls back to Info when the remembered tab is unavailable.

The current title and other episodes from its series are excluded within their
source account, not by raw IDs across servers. Selection uses the normal version
preparation and authorized playback handoff, saves the outgoing position, and
resumes the chosen title on its own provider. Missing/failed preparation is
reported without swapping the outgoing provider. The tab remains part of the
existing fixed-height horizontal player stage and follows the other media tabs' idle fade.
Current-title filtering retains the playback origin account when a provider's
fresh playback metadata has no app-owned account tag; matching IDs on other
accounts remain available.
`PlayerContinueWatchingModel` observes the shell's cached Home snapshot and
playback identity, deriving the filtered row only when those inputs change.
Controls reveal, playback-clock updates and native focus moves read the cached
array; they do not reaggregate Home or request provider data. Replacing the source
invalidates pending observations, and stopping releases the source and clears the
row. Disabled playback settings never read Home. Artwork remains asynchronous
and is mounted only with the selected, lazy Continue Watching panel.

On tvOS, iPhone, and iPad, **Chapters** joins the bottom player tabs only when the
server metadata or the playing file supplies usable chapter positions. Individual
chapter cards use Cast's shared over-video glass, focus treatment, and reduced-effects
fallback without an enclosing panel. Their leading edges align with the player tabs;
horizontal cards match Cast and Info's panel height and corner radius. When no chapters
have thumbnails, portrait rows show left-aligned text without an artwork placeholder,
and wide layouts vertically center that text in narrow, full-height glass cards.
Text-only cards use Cast's width with a minimum text allowance on small screens;
cards with thumbnails retain their wider artwork layout. Mixed-thumbnail lists
retain aligned artwork slots. All horizontal artwork cards size their width from the
measured caption so thumbnails have equal top and side insets, using Info's
`contentPadding` rather than a separate corner-based allowance; the thumbnail's
continuous corner radius is the outer glass radius minus that inset.
Artwork captions share one leading text edge, inset four points from the artwork.
Their bottom inset matches the artwork's top inset.
Cards show titles (or numbered chapter labels),
start times, available server thumbnails, and the current chapter. On portrait iOS,
Cast and Chapters use the same tab-to-content gap as Info, with directional scroll
fades only at edges where more content remains.
Opening Chapters positions the current chapter without fading that first visible
row; its top fade activates only after a user scroll, not the initial automatic jump.
Selecting a chapter closes the panel and uses the normal
seek coordinator, preserving play/pause intent. Existing skip buttons and intro/
credits controls are unchanged. Mobile tabs scroll horizontally when needed.

Plex, Jellyfin, and Emby supply chapters through their existing playback metadata
requests; Emby intro/credit markers are excluded. Invalid, duplicate, and
out-of-duration positions are omitted. Missing thumbnails do not hide chapters.
Existing episode spoiler protection also applies to chapter names and images.
Usable server chapters take precedence, preserving their titles and thumbnails.
Otherwise, Plozzigen exposes container chapters from its existing file load (including
MKV/MP4 over network shares and direct URLs); native playback asynchronously reads
chapter metadata from the already authorized AVAsset, including local downloads.
This does not add a second file probe or fetch chapter metadata from external
services. Engine/load generation guards reject late results after replacement or
stop. Files without chapters still have no tab. Title-relative DVD/Blu-ray chapters
are not exposed by this container fallback.

The tvOS transport reserves the bottom card's fixed-height stage immediately,
but initializes its optional content only when a card is first requested.
Timeline/title/buttons do not wait for off-screen Info layout or artwork.
After first use, the selected card stays mounted while parked, preserving state
and the existing single-transform reveal. First insertion has no extra fade.
This shifts card initialization to first use; it does not eliminate that work
or defer it with a timer. Mobile card presentation is unchanged.
Native tvOS focus owns movement between Info, Chapters, Cast and the other card
tabs. One focus observer switches their content without replaying the reveal or
queuing a focus restoration; an older tab must never reclaim a newer native
focus move. Deferred selected-row focus remains limited to floating track menus.

On tvOS, the shared Audio menu offers **Reduce Loud Sounds** and **Enhance
Dialogue** when Apple TV reports support for the current output. These are
Apple TV-wide settings, not profile preferences or engine capabilities; VOD and
Live TV share one system-backed state, even with only one audio track.
Adjustments appear above the track list, separated by the shared panel divider
only when both groups are present. Long audio labels and subtitle search results
scroll only while their row has focus. Moving focus restores the previous title
to its beginning immediately; Reduce Motion keeps all titles still.
`SystemPlaybackAudio` uses the undocumented sound-preferences/distributed-
notification bridge, fails closed when it is unavailable, and requires bounded
state readback before showing a changed selection. Controls refresh while visible,
on route changes and on foreground return. No preference is changed on startup,
profile changes, or teardown, and Plozz never writes the system preference domain.
Preference synchronization and validated commands run on a serial actor, never
on the UI thread. Initialization, reveal, route-change and confirmation refreshes
share one in-flight read; the menu retains its last confirmed state until that
read completes. Pending changes are reserved before awaiting preflight, so rapid
repeat presses cannot post duplicate commands. Cancellation is checked again
after preflight and before posting. A delayed preference service must not block
the transport's existing fade animation or remote input.
When tvOS reports dialogue-level support, **Enhance Dialogue** opens the existing
player-style submenu with **Enhance More**, **Enhance**, and **Off**. Outputs with
binary-only support keep a toggle. The tvOS Audio menu and its submenu use a
580-point width so the default English title and level fit on one line, without
widening other menus. A level change must confirm both enablement
and the requested strength; Back returns to the Audio menu. An existing Isolate
state is displayed accurately but is not offered without a verified signal for
its additional Accessibility gate.
This does not configure audio sessions, decoding, channel layouts, Atmos, Spatial
Audio or head tracking. System processing and its audible effect still depend on
the output/content; availability and preference acknowledgement are not proof of
processing for every engine route. Undocumented integration carries OS
compatibility and App Review risk. This system-preference bridge is tvOS-only.

**Volume Boost** defaults to Off. The Audio menu remembers the last selection,
including Off, for this profile on this device. On Apple TV, focus its Audio
row and press left or right; on iPhone and iPad, choose a percentage in Audio.
Percentages are added signal amplitude
(100% doubles it), not device volume. Gain changes ramp in the running audio
output. Peak limiting uses the same gain for every speaker, including height
channels; Off leaves the original samples alone. Decoded soundtracks can use Boost even on
non-seekable sources. Audio-only channels use the same setting without reopening the station:
progressive native playback amplifies the selected audio track, and software playback
amplifies the decoded samples. On
iOS/tvOS 27, HLS playback can feed boosted samples alongside the original
picture. For on-demand local remuxes, Boost reads converted, multichannel
and approved spatial soundtracks from the cached fragments even on OS 27.
Progressive playback can use each complete
fragment without waiting for the entire segment. The selected soundtrack determines eligibility; alternate tracks need
not have the same format. Native audio stays on until boosted audio covers the
playhead, and resumes if the boosted queue runs low. UI work does not feed that queue.
On older systems, on-demand and live remuxes decode their cached fragments;
direct HLS decodes the rendition selected by AVPlayer. Changing Boost never
reloads the video or changes device volume. Protected or receiver-owned audio
stays native, as does playback when the selected rendition cannot be identified.
OS-managed offline HLS downloads need iOS 27 for Boost; ordinary files do not.
On an eligible native spatial track, the first conflict with a nonzero boost
prompts the viewer. Spatial audio stays intact until they choose **Use Volume Boost**.
This applies the saved boost in multichannel surround on this and future
eligible spatial tracks. **Use spatial audio** preserves the original mix.
Switching to an ordinary track, including a 5.1 dub in the same video, restores
the saved boost without a prompt. The decision is remembered for
this profile on this device. After declining, explicitly choosing a percentage
on a spatial track offers the choice again. The menu shows Off until gain is
actually applied. Choosing Off on a spatial track restores native audio and
disables boost for spatial audio only. Receiver-owned playback, protected native
assets, shared-audio previews, and routes without an eligible audio output
keep their original audio.

On iPhone and iPad, VOD and Live TV share adaptive native `PlayerMoreMenuButton`
controls. Portrait uses one ellipsis. Landscape keeps Subtitles then Audio
beside the ellipsis, omitting unavailable controls. In either layout, open
**… → Playback Speed** to change the rate during supported on-demand playback.
Quality lists the server-supported presets and marks the current limit. Selecting
a preset keeps the codec and other stream settings; Advanced opens the full editor
for custom limits, transcoding and stream details. Version (on demand) or Multiview (live) also lives
in overflow when available. Layout follows the actual player
viewport, including iPad split windows, not the device's global orientation.
Subtitles and Audio offer their existing tracks directly with real active-track
checkmarks. Audio has no redundant track-section heading. Subtitles lists all
tracks first, then Search & Download, then Advanced. Native menu configurations
preserve this top-to-bottom order even when opening upward. Advanced opens a touch sheet for supported
appearance, timing and dual-track controls. Live TV
does not offer search/download or dual subtitles. Native speed presets and Video
modes apply immediately; Custom Speed, Advanced Quality, Version and supported sync controls
open their existing editors. Live multiview is another menu action; Go Live
remains a transport action. A sole audio track stays visible as disabled metadata.
Opening a menu pins transport controls; playback-clock updates do not rebuild
its snapshot. In landscape, late changes to More do not dismiss an open
Audio or Subtitles menu while its control remains available.
Volume Boost stays open for repeated changes and follows the level the
player actually applies, even if playback resumes after the menu opens.
When the selected track or spatial audio requirement changes, the open menu
refreshes its actions even if the applied percentage stays the same.
The menu gives way to the spatial audio prompt when consent is required.
`PlayerMenuPresentation` releases editor requests only after native
menu dismissal completes. Context changes invalidate pending requests and old
audio/subtitle/speed/quality/zoom actions, and programme transitions release live controls.
Each native popup has its own presentation owner, so overlapping dismissal and
teardown callbacks cannot unpin a newer popup or release a sheet too early.
Popup rows are text-only: checkmarks belong to real track/mode/rate choices.
Custom Speed is an unselected, icon-free command outside the preset selection
group rather than a pretend selectable option. Toolbar controls retain their symbols.
An Enhance Dialogue submenu is offered only for an actual engine enhancement
capability, never inferred from `moviePlayback` eligibility. Neither current
iOS engine exposes that control, so no nonfunctional switch is displayed.
The OS may still process eligible content/routes; this is distinct from proving
that a custom in-app menu can read or change its system setting.

Native and tvOS track menus share `TrackLabeling` and `TrackMenuBuilder`.
Bare language titles no longer suppress known codec/channel facts, for example
`English (Opus 5.1)`. Custom names and commentary are retained, existing format
facts are not duplicated, and unknown formats are not invented.
Plex and Jellyfin/Emby keep original container track names separately from
generated display titles. Audio, primary-subtitle, and secondary-subtitle menus
retain names such as `Director Commentary`, `Full subs`, and `Signs & Songs`
alongside the existing language/format label. Names are content, not translated
app copy; empty/generic names keep the previous fallback. Matching provider
names fill engine metadata gaps without replacing an explicit engine name.
Plozzigen also retains names read directly from the container when the server
omits them. Its generated language/codec and numbered fallback labels are not
treated as authored names. Real-world metadata regression cases cover release
groups, translation credits, regional/script variants, colored SDH and commentary;
names never change automatic selection or forced-subtitle disposition.
`Full` is displayed only when authored. A regional subtitle name does not repeat
the language or an already-displayed SDH/Forced flag. Compact `DDP5.1` audio
names do not repeat a confirmed Dolby Digital+ layout or its `BTM` prefix in
the picker, even alongside a named mix. The original track metadata is unchanged.
For original-file Silo playback, an embedded subtitle's extraction URL and its
demuxed stream share one row, keyed by the absolute stream index, not the
inventory position or language. Standalone sidecars remain separate.
After a quality change, `PlaybackTrackSnapshot` preserves both subtitle picks
across Mac, mobile and TV. A delayed decoder inventory is not an Off selection.
Renewed sidecars match by provider identity or name and role, not language
alone or a reassigned URL.
Silo's inventory track ID keeps the selection even when changing quality moves
the same subtitle between a server sidecar and an embedded stream.
Colliding subtitle labels first expose known format differences, such as SRT,
ASS or WebVTT. Codec aliases normalize to the same format, and missing/unknown
formats are not invented. Labels still identical after that gain a localized
track-number suffix. This applies to primary and secondary subtitles, including
the native mobile menu; unique names,
selection IDs, preferred-language ordering and external-subtitle markers are unchanged.
This keeps the useful title/language/format distinction found in
[Kodi](https://github.com/xbmc/xbmc/blob/master/xbmc/video/dialogs/GUIDialogSubtitleSettings.cpp)
and [mpv](https://github.com/mpv-player/mpv/blob/master/player/lua/select.lua)
without adding format noise to every subtitle row.
Native subtitle renditions also reserve original names before numbering duplicates,
so a title such as `English 2` cannot collide with a generated suffix.
Source version tags are deduplicated only when actually shown in the label; conflicting
source/display metadata is preserved, not interpreted as a correction or a language.
Explicit audio-description flags from Plex, Plozzigen and native local audio
selection appear as `Audio Description`, independently of commentary. Jellyfin/Emby
titles remain intact; their current stream DTOs do not expose a separate equivalent
flag, but direct Plozzigen demuxing retains the container disposition.
MP4 stream `title`, `name` and custom `handler_name` values are resolved in the
engine, not guessed in the app. Muxer defaults such as `SoundHandler` and
`SubtitleHandler` retain generated fallback labels.

`TrackMenuBuilderTests.testSampledServerMetadataHasDistinctLabelsAndStableSelections`
accepts a private normalized corpus through `PLOZZ_TRACK_METADATA_CORPUS`; it
checks audio and both subtitle menus in four locales without changing selection.
The corpus must contain track metadata only, never tokens, server URLs, media paths
or item identifiers. Do not commit personal-library samples or rendered output.
The small `track-names.mp4`, `track-metadata-name.mp4`, `track-defaults.mp4`
and `track-names.mkv` fixtures
contain 0.2 seconds of generated silent AAC and the original cue
`Track metadata fixture.` They verify actual demuxed names, default handlers and
accessibility flags without downloading copyrighted media.
`track-name-collisions.mp4` repeats the same original cue on three subtitle tracks
to cover native rendition names that collide with numeric suffixes.
Explicit French audio/subtitle version tags (`VFQ`, `VFF`, `VFI`, `VFB`, `VQ`, `VOF`,
`VOQ`) survive generated server titles, matching-track provider enrichment, and
app-locale changes. These are source-authored community conventions, rendered
verbatim, not codec names or proof of a particular dub inferred from `fr`.
For example, `fr` plus `VFQ` and DTS six-channel metadata becomes
`French (VFQ, DTS 5.1)`. A container's existing version tag takes precedence over
conflicting provider hints. Release-wide counts such as `VF2`, subtitle labels
such as `VOSTFR`, and encoder-name substrings do not identify an audio version.

Audio and subtitle display preserve explicit BCP 47 details, including Brazilian/European
Portuguese (`pt-BR`/`pt-PT`), Latin American/Spain Spanish (`es-419`/`es-ES`),
Canadian/France French (`fr-CA`/`fr-FR`), and Cantonese (`yue`/`zh-yue`).
An explicit Mandarin `cmn` is labeled Mandarin even if the OS calls it Chinese.
Script subtags describe writing, not proof of an audio dialect; a generic
language tag alone never establishes a regional dub. Audio menus rank the
requested variant ahead of other tracks in the same language; subtitle
preferences and selection IDs are independent. Locale extensions such as calendar
preferences are not track-language details. This preserves metadata actually
supplied by the provider/engine, not distinctions missing from that metadata.
With **Remember audio per series** enabled, a manual selection also carries its
role (regular, commentary, or audio description), name, channel count, and codec.
Each episode matches its own tracks, including during autoplay. A named dub
must match by name; channel count and codec can distinguish versions of the
same dub. If the dub is missing or the best candidates tie, the episode uses
normal audio selection without replacing the saved choice. Only a manual pick
changes what later episodes remember. If another server supplies the preference
during startup or playback, it supersedes the older local choice. The player
waits for an identifiable match rather than switching to another dub of the same
language.

Primary and secondary subtitle menus retain these distinctions together with
localized Forced, SDH, Commentary, and auto-detection qualifiers and bitmap format
hints. For example, two forced French tracks titled `French (VFF)` and
`French (VFQ)` remain distinct as `French (VFF, Forced)` and `French (VFQ, Forced)`.
Plex and Jellyfin/Emby preserve version tags from raw titles when their generated
display titles omit them; matching provider tags also fill engine-label gaps.
The secondary menu enriches only its presentation, without changing eligibility.

Conventions: [French version tags](https://github.com/TRaSH-Guides/Guides/blob/master/includes/cf-descriptions/french-vfq.md),
[BCP 47 language tags](https://www.w3.org/International/articles/language-tags/),
and [Matroska language handling](https://mkvtoolnix.download/doc/mkvmerge.html#mkvmerge.language_handling).

Audio labels retain per-track codec profiles and confirmed spatial-format flags:
for example `Dolby TrueHD Atmos`, `Dolby Digital+ Atmos`, or
`DTS-HD MA + DTS:X IMAX`. These identify the encoded source independently of
device capabilities, spatial-rendering preferences, and the active output path.
Plain channel audio keeps its codec and channel layout; unavailable profiles
fall back to the known codec rather than inferring a richer format.
The Aether adapter's native-bypass track list also retains observed media subtype
and channel information from the already-playing asset, rather than manufacturing
language-only tracks. Single tracks are exposed as metadata without offering a
redundant switch. Synthetic native-selection IDs remain separate from provider
IDs and still route through AVPlayer's own selection group or muxed tracks.

Live TV channel selection does not display an "Opening [channel]" toast in the
guide or player. Existing in-player loading indicators, playback errors, retry
actions, and cancellation on navigation remain unchanged.

SwiftUI video containers defer attachment when their replacement host is
offscreen and the engine's output is already windowed. The replacement claims
that same output when it enters a window. This prevents controller preparation
from stealing a visible renderer; initial
unattached outputs can still mount before playback becomes ready. Once the new
host owns the windowed output, updates to an outgoing label cannot steal it back
during its removal animation.
When native fullscreen playback enters Multiview, a temporary, noninteractive
window host carries the same live renderer across cover dismissal. The inline
host must be windowed, laid out at full size, and have a visible presentation
layer before the resize begins; a task yield alone is not a presentation boundary.
Subsequent native card focus/layout changes keep that host and renderer together.
A rejected Multiview request restores the inline output; cancellation
releases the handoff without starting Multiview. Focus spacing outside each Multiview picture
is transparent, so an inset does not mask the main picture with a black border.
Multiview startup uses an opaque, shimmering picture-sized skeleton, including
engine initialization and the wait for the first frame. The skeleton lives
inside the native video card's inset and clipping boundary, never across its
transparent focus clearance. The renderer remains mounted underneath it so
readiness does not depend on showing the output first. Interrupted and paused
states retain their status UI without an animated loading skeleton; fullscreen
and inline-preview startup treatment is unchanged.

The retained channel engine keeps output muted until the current source has
finished loading and its first-frame signal permits presentation. Scheduled
programme boundaries and live-clock reconciliation close the same gate; decoder
playback continues underneath it. Readiness changes are pushed immediately, not
delayed until the watch-reporting timer. Readiness never overrides the requested mute,
pause intent, or multiview audio owner. Confirmed audio-only output uses its own
readiness signal. A playing radio station clears the startup indicator and
fullscreen fade without emitting a video first-frame event. Native HLS also
requires an enabled audio track on the current ready item, no video track and
no variant advertising video. Retrying native HLS through the audio decoder does
not turn missing video into radio; a video stream without a picture still times out.
For confirmed local radio, the picture area shows a square cover over the music
player's artwork gradient. Programme art takes precedence over the station logo;
if neither loads, a radio symbol remains. When the transport hides, the programme
and station names stay on screen. These are guide listings, not song metadata.
External playback retains the engine's receiver-readiness
contract rather than waiting for a local video layer.

On tvOS, opening a fullscreen HDR channel uses the same probe-aware fade as
movies and episodes. The local veil reaches black before enabling display
matching; playback and display-settle signals govern its reveal, with the
existing bounded fallback. Returning to the guide fades the player first, then
engages the root display veil before restoring fixed-output preview playback.
The retained preview clears its local exit veil after collapse. Profile
dynamic-range and frame-rate fade preferences apply; guide channel browsing,
secondary multiview panes, and mobile playback do not acquire an HDMI veil.
Opening the same SDR channel already playing behind the guide keeps its renderer
on screen while the guide slides down. Selecting a channel that is still loading
uses the same guide movement without delaying the load. The window holds a
playing renderer until the native fullscreen host can display it; expansion alone does not raise a black
veil. The **Frame rate** veil can cover an observed tvOS mode
switch, but returning to the guide without one does not start an exit fade.
Other known SDR entries and exits use only the **Frame rate** fade preference,
not the **HDR & Dolby Vision** preference, unless replacing HDR output. Both
preferences retain their existing defaults; neither changes the Apple TV's
system Match Content settings. Frame-rate entry has a two-second safety cap.
With only dynamic-range fading enabled, an unknown channel starts in the
guide's fixed output mode. Once its own probe reports SDR, matching is enabled
without a fade; for HDR or Dolby Vision the veil reaches black first. A
previously matched HDR channel still covers teardown when changing stations.
Live loads publish generation-fenced source range after probing and when native
HLS discovers its video description later. The native mount's provisional SDR
default is not evidence; confirmed source facts and display-settle notifications
resolve the probe-aware veil, with the bounded timeout as fallback.

Mobile transport buttons, timelines, and tabs use native **clear** Liquid Glass,
without tint or a colored backing. Like AVKit video chrome, their symbols and
progress remain white in both appearances. Mobile Live TV's top presentation
group contains only available Picture in Picture and AirPlay controls, with no
separate Stop button. Pause/resume, player dismissal, and session cleanup retain
their existing behavior. When playback is behind live, a separate **Jump to live**
button returns to the live edge and disappears. Scheduled channels use **Jump to
now**. In landscape the button sits immediately before the playback menus.
Playback options, track selection, and multiview sit
at the bottom trailing edge above the timeline. Portrait keeps the title on its
own row above a single options menu; track menus open upward without covering the seek
bar. The controls scrim dims the video
beneath the transport as well as the edge chrome, so white scenes remain legible
without coloring the glass itself. Mobile Info, Cast, and Live TV Info/On Now/Guide
cards use that same native media (`clear`) material, without a colored backing or an added border;
their labels and badges retain light ink over the dimmed video, and their
actions use native secondary bordered buttons rather than nesting glass surfaces.
Their semantic foreground follows the panel's contrast; the system owns the
button's fill and interaction states. Other inline
panels retain regular native glass. Material variants describe the surface's
role, not a replacement for the user's system Liquid Glass preference. Do not
add a custom Clear/Tinted setting or force a color scheme on mobile sheets,
panels, or their host. Badge-only contrast is scoped to the badge content, never
the card's glass or its presentation host.
tvOS playback chrome retains build 57's dark appearance with regular native
glass, scoped by `playerPlatformAppearance` without changing the browsing theme
or window. That scope clears inherited browsing accents so Live TV's guide tint
cannot recolor native playback buttons, including disabled menu-owner buttons.
TV panels retain their thin edge and selected tabs their highlight.
The mobile reduced-glass/older-system fallback follows light and dark mode with paired
foreground colors. Text directly over video stays white. UIKit-backed route and
options buttons resolve the same icon contrast. The native playback-options
menu alone uses a dark appearance on its owning UIKit button, retaining light
menu labels over video in either app theme. UIKit still owns the popup material,
accessibility adaptation, and interaction; there is no painted menu background,
and presenting a speed/quality/subtitle sheet does not carry that override.

Volume and brightness gesture meters reuse the seek track's native clear surface
and `PlayerTouchProgressFill`: 62% white at rest, 90% while adjusting.
All playback tracks, including Live TV and reduced-effects fallbacks, keep light
progress on a subdued track in both themes; never invert to black progress on a
pale solid track. This contrast rule does not tint or override native glass.
Symbols invert only where covered by the fill. Their vertical geometry, inward
direct-touch expansion, overshoot, and fixed 44-by-156-point interaction area
remain independent of the material. The shared gesture feedback view owns
window-safe-area padding once. VOD and Live meters clear the Dynamic Island,
but a Duo camera corner outside the meter's reach doesn't inset the whole edge.

On iPhone and iPad, the main transport row is centered on the video. Its 92-point
play button and 64-point skip buttons use 68 points of edge-to-edge spacing in
landscape and 39 in portrait, contracting further in narrow windows. Short
landscape windows use the compact transport so it stays clear of the bottom
controls. VOD and Live use the same full-viewport sizing calculation, not the
Live menu layer's already-inset bounds. Very short windows keep a single
headline instead of stacking metadata into the center controls; Live retains
its position badge beside that headline. Mobile Live headers are text-only:
channel name and position share a baseline above the programme title, or a
single headline when guide data is absent. Artwork remains in the panels.
Position badges show LIVE/BEHIND LIVE (ON NOW/DELAYED for scheduled channels),
not transient connection, seeking, or error messages. Those keep their existing
activity/error presentation; pausing remains visible in the transport. Hide the
badge during transient phases and while paused at the edge, retaining its
localized layout space so the header and timeline do not shift.
VOD and Live chrome use the larger of the
window safe area and native edge margins (21 horizontal, 24 vertical), rather
than adding the two. When UIKit identifies a landscape corner occlusion on a
phone with a one-sided safe inset, main and Live use the ordinary margin on
unobstructed rows. Close moves inward when its corner is occupied. The timeline
keeps both time labels aligned with the title and options; if its 44-point hit
area meets a lower camera corner, it rises just enough to clear it. Video is not inset.
Fullscreen controls ignore a side inset reserved for a vertical system bar when
UIKit reports no occlusion there. Compact Live TV controls do not reserve fullscreen
camera clearance. Without that geometry, the controls keep the conservative safe margins. Adjacent
routing and playback-option controls share one untinted glass capsule while
retaining independent actions. Grouped children have no individual glass
backgrounds or circular clipping, including UIKit menu buttons; Close and the
main transport remain separate. Timeline-only skip feedback preserves the
track-control group's space but hides its native hit and accessibility targets.
Mobile card tabs use native glass buttons with player-sized labels, 8-point gaps,
and a 44-point minimum touch target instead of TV padding. Open cards sit 12
points below their tabs. The mobile Guide fills the card's width in both
orientations; current-channel details belong in Info, not a repeated sidebar.
Phone rows stay compact, with extra width available for programme time.
The Guide uses one media-glass underlay, with no standalone guide gradient on top. Its grid
uses media-contrast text/cell colors on native glass and the selected theme on
the reduced-glass fallback; the standalone guide and tvOS remain unchanged.
The timeline occupies
a 38-point layout row while VOD and Live scrubbing retain a 44-point touch target.
Live uses the same inline timestamp layout, with the picture/seek-target clock
on the left and programme end on the right (`--:--` without guide data).
Clock columns reserve their locale-aware widths, and drag coordinates belong
only to the bar, never its neighboring labels. Programme boundaries, unavailable
history, and the live edge retain their existing timeline semantics.
VOD's elapsed and remaining labels align to the outer chrome edges, including
when reserved clock widths are wider than the visible times.
VOD timestamps always include seconds and choose their fields and column
widths from the video's total duration: `mm:ss` below an hour, `h:mm:ss` from an
hour onward, with extra hour digits reserved only for longer videos. Both elapsed
and remaining columns stay fixed across playback rollovers and scrubbing, with
4-point gaps beside the track. Clock mode retains its locale-aware width samples.

During mobile VOD or Live scrubbing, only the original timeline, its timestamps,
and an available thumbnail remain visible. Top/center controls, title, track
actions, routing controls, cards, and gesture feedback are hidden. The preview
floats above the timeline without changing its layout or touch target; its 16:9
frame grows to 360 points wide, bounded by the available window. Releasing or
cancelling a scrub restores the controls. TV's remote scrub presentation is unchanged.

Double-tap skip, speed, and unavailable-level feedback are Plozz components
using native media glass and SF Symbols, not stock AVKit HUDs. They share the
transport's foreground pairing: light ink on native media glass in either theme,
theme-aware ink on the reduced-glass fallback. A press that lands on the Skip
button belongs to it, never to the shortcut surface, so it cannot become a
±interval skip or pair into a double-tap; shortcuts stay live everywhere else
while that button is visible.

## Skip-marker timeline

Skip behavior resolves the profile's master enablement and Movies/TV Shows/Anime
selection through the same content classifier used for audio and subtitles.
Each marker can override behavior and timing independently for those three
content types; anime films and episodes both use the anime rules. Unedited
content rules inherit the profile's shared default; saved legacy per-marker
choices remain exceptions. **Use default** removes a selected exception without
changing other content rules, so subsequent shared-default edits reach it again.
Disabled categories do not present skip buttons, skip automatically, or request
community markers. Server markers can still load for the independently enabled
Up Next card. Each automatic marker skip uses its configured immediate or 1–30-second
delay and seeks only to that marker's end.
Countdown deadlines and rings share that duration and remain tied to playback
time, preserving pause, seek-entry, dismissal and focus behavior.

Server markers are authoritative per kind; community markers only fill kinds the
server does not report (IntroDB first, then TheIntroDB for gaps). A server window
is never extended or replaced by a community report, and overlapping reports are
not unioned into a new one.

Every marker passes one coverage policy before it can drive the player
(`SegmentPlausibility`, shared by server and community lists): a segment may
cover at most half the known runtime, only an opening (`intro`, `recap`) may sit
inside the opening, and an opening may not reach the final frame. A marker that
fails cannot trigger a button, an automatic skip, or an early credits-based offer,
so a server outro running from an intro's end to EOF cannot turn Skip into a jump
through the episode. Contiguous same-kind pieces are coalesced (a server can split
an intro at a chapter boundary), while exact duplicates collapse and windows with
a real gap — a scene between credits — stay separate.

One press, or one automatic skip, moves to that window's end and retires it for
the rest of the load. Consumption is per window, not per report id, so markers
re-published under another id cannot bring the button back, and re-entering the
window by seeking never offers it again. A skip's own landing offers nothing until
playback has moved the opening grace window into whatever begins there, so a
marker starting where the skipped one ended cannot appear as a second press of the
same gesture.

On tvOS, Down on any focused segment-skip button dismisses that window and
opens the last-used player tab (initially Info) without seeking. Up or Menu
dismisses to the video instead. None of these dismissals pause playback or
leave a pending automatic skip.

Separate credits windows remain separate: a mid-credits scene is not a duplicate
marker. With **Show Up Next card** enabled and another video queued, the card
appears when the last marked credits start or the configured time before the
end is reached, whichever comes first (30 seconds by default). Ignoring or
dismissing the card does not advance playback, even during a post-credits preview.
In a playlist the card offers the next entry in playlist order, including repeated
videos, without opening a stream for it. Outside a playlist it offers the next
episode, if there is one. Standalone movies and final playlist entries have no card.
The episode browser and Up Next use the same season listing as detail when the
series is known. A generic folder can include unaired episodes as ordinary files.
Advancing to the queued successor during terminal credits completes the outgoing
episode even if its credits begin before the usual watched-percentage cutoff.
Dismissing Skip Credits does not change that result or mark an ordinary exit as watched.
A whole-second marker end can match fractional EOF, but never across a known
following scene, chapter or marker.
A finite earlier window retains its normal Skip Credits behavior and
lands at its own end; neither a short unmarked tail nor a missing scene marker
justifies skipping to the next item. Natural EOF still follows episode/playlist
autoplay preferences. Unknown duration defers the credits-based handoff.
Exact duplicate ranges collapse, and only directly abutting same-kind pieces
coalesce; windows with a real gap stay separate, and none of this overrides a
kind's Off/manual/automatic setting.

The on-demand and Live touch timelines keep the native glass surface continuous wherever
segment cuts would strand tiny pieces. Each uses its measured track width, not
orientation or device type: a cut needs enough room on both sides for the
20-point touched diameter plus the existing gaps. Both cuts around a short
marker or short unmarked interval are omitted, including near the track ends.
The same threshold applies at rest and while dragging, so touching does not
change which cuts appear. Wider layouts retain cuts wherever they fit.

Segment marks are guaranteed independently of that cut threshold: a dedicated
overlay draws one gap per segment, floored to a legible minimum width, so a short
intro (~1% of a long episode) is still visible even though the cut mask omits it.
The overlay only floors subpixel widths; wider segments keep their proportional
width. The player's secondary line uses the app's separator (`S2 · E2 · Title`),
never a comma.

The timeline does not enlarge or retime normalized marker ranges; linear seeking
and existing touch targets remain unchanged. On iPhone and iPad, progress is shown
only by the advancing fill, without a vertical playhead at rest or while dragging.
The track is 8 points tall at rest and 20 while dragging. The dimmer buffered or
aired fill remains behind it. Live preserves programme timing, rewind availability,
and its paused/live-edge indicators. tvOS retains its playhead and segmentation.

## Live rewind scrubbing

**Local live rewind** is on by default in each profile's Playback settings.
On Apple TV, iPhone, and iPad, the expanded single-channel player asks Aether
for up to 30 minutes of footage received since tuning. It uses the playback
connection, not a second recorder. Guide previews and all Multiview panes
(including the audible or enlarged pane) do not request local history. With
rewind enabled, a tvOS guide preview chooses the HLS route it will need for
watching. Short, clear TS playlists use fast-join ingest without a DVR window;
Select grants the running segment cache a bounded history allowance. Returning
to the guide withdraws that allowance without replacing the player. A native-only
or sufficiently long provider playlist keeps using its own window. Software
playback prepares a bounded packet cushion regardless of the incoming format.
Select expands retention in place; Back withdraws optional history, keeping
the feeder alive for the next Select. A fixed live delay keeps its cushion
in both roles. A role change reloads only when the running route cannot adopt
the requested policy.
Changing channels, stopping, or tearing down playback on backgrounding releases
the session; there is no recent-channel recording or persistent archive.

Raw transport streams use Aether's local segment cache or software packet ring.
For watched HLS, a bounded manifest read checks the media playlist (the highest
bandwidth variant for a master). A clear rolling TS playlist uses local retention
unless it offers at least **30 minutes of history before its live holdback**.
A provider that meets or exceeds that horizon stays native, preserving footage
from before tune-in, even beyond 30 minutes. Expanding a preview that already
exposes the full window keeps the same stream open. A native HLS preview also
keeps playing if its relay's fresh root media playlist confirms fragmented MP4,
encryption, or an end marker: reopening would not extend its history.
Fragmented MP4, encrypted media, EVENT
playlists, masters with separate audio playlists, and unknown carriage stay
native rather than sacrificing playback.
These native routes offer only the provider's actual seekable range; turning
local rewind off does not disable provider rewind. Scheduled library channels
use their schedule cursor, and guide replay opens a separate finite asset.

The duration is a ceiling, not reserved space. Aether sizes retention against
unclaimed free volume capacity (normally a quarter, capped at 2 GiB; the
software route retains a minimum playback budget). Its segment cache must
also retain a working playback window. High bitrates and storage pressure
shorten history. Controls follow the actual resident range, not the requested
duration. Seeking opens as soon as the range has a reachable point outside
the live-edge tolerance and oldest-segment safety margin; there is no one-minute wait.
Managed-route thumbnails read
resident media and do not reopen the channel.

The live timeline previews a pending seek without moving playback. On tvOS,
horizontal Siri Remote swipes seek on release, without a Select press. Rapid
flicks join into one seek. Turning off **Seek without pausing** requires pausing
first; releasing a scrub while paused does not resume playback. Small swipes
back from Live rewind from the picture, not from the playlist's newer edge.
iPhone/iPad drags also seek on release. The timeline keeps the chosen position while the
engine's playhead and live-delay readings catch up. After landing, the picture
clock drives the bar; publishing a whole HLS segment changes the seek limit,
not the picture position. Channel/source changes and overlay teardown cancel
pending preview work and discard outgoing frames.

With guide data, the live bar shows the programme's scheduled time span; without
it, Live is at the right edge. Neither position measures time since tuning in.
On Apple TV, a seekable timeline shows at least three minutes of context and keeps
the same number of seconds per point while the controls are open. Only actual
history is highlighted. Swipes are finer with less than 30 seconds available;
this does not change button skips or delay rewind. New segments and programme
changes update the rewind limit without zooming the bar. Seeking beyond either visible end scrolls it
without changing scale. The playhead, fill and time label follow a swipe
directly; discrete skips animate together unless Reduce Motion is enabled.
Drawing intermediate positions does not send additional seeks. A short tick
marks the earliest reachable point when it is in view.
The duration beside the live status shows the available history, not the
configured recording limit, and excludes the oldest segment's eviction margin.
Live-only streams and finite guide replays do not show a rewind window.

Native HLS previews use bounded segment prefixes, not a second persistent player.
Relative playlist URLs resolve against the final serving URL after redirects.
CDN requests and redirects retain User-Agent, Referer and Origin; credential
headers remain restricted to the original origin. Every redirect hop rejects
HTTPS-to-HTTP downgrades, including after an initial HTTP request upgrades.
If a selected preview rendition is refused, subsequent previews can follow
AVPlayer's playing playlist; cancelling a request does not discard that selection.
Unsupported encryption/layouts omit the preview without affecting playback.
Byte-range playlists and playlists switching initialization maps currently omit
previews. Segments are capped at 2 MiB, playlists at 512 KiB, initialization files
at 2 MiB, and identity keys at 16 bytes. Truncated frames are never intentionally
shown; unsupported or oversized resources leave the preview unavailable.
The decoded-image cache holds 32 entries; init and key caches each hold at most
eight. Reduced-transparency/performance presentation retains the non-glass frame.
On iPhone/iPad, Live TV previews are capped at 180 points wide and still shrink
to fit small viewports. VOD retains its existing 360-point maximum.

## Playback completion reporting

Playback lifecycle reports capture the request, position, duration, and tracker
percentage before suspension and drain in order. At most one unsent heartbeat
is retained, with newer progress replacing its snapshot; lifecycle events
discard that obsolete heartbeat. Ending a session rejects new heartbeats/state
changes; its single stop report follows in-flight reports and queued lifecycle
events, not a backlog of old progress. Rendition replacement resets start/deferred-state admission without
relabeling queued events. Teardown and reporting are owned tasks, so cancelling
a presentation handoff does not cancel the final network request, and repeated
stop callers await the same teardown. Reports remain best-effort on real server
failures; final-report failures are logged explicitly, not retried as potentially
duplicate watched/scrobble writes.

Native teardown disconnects the presentation layer, removes owned subtitle/video
outputs, cancels pending seeks and asset loads, and replaces the outgoing player's
item with nil before releasing it. A retained presentation or diagnostics reference
must not keep a stopped media pipeline attached. Reloads perform the same cleanup
before resolving the replacement URL on both platforms. Cancelled loads return to
idle only while they still own the load generation, and late audio-track selections
cannot mutate a stopped or replaced item. Stop does not deactivate the app-wide
audio session, which may still be in use by another player.

## On-demand read-ahead

Playback's device-local read-ahead setting controls Plozzigen's existing disk
buffer, not the transport reader's byte window. The on-demand factory injects a
preference reader, sampled once for each new load and shared by its probe retry.
Automatic leaves `forwardBufferSegments` unset (about 40 seconds); 1, 5 and
10 minutes request 15, 75 and 150 segments. Maximum available requests the
pinned engine's ceiling of 2,700 segments (about 3 hours). These are approximate
targets, not guaranteed durations or an extra startup wait.

Aether retains its free-space budget, process-wide retention claims and producer
backpressure. Automatic leaves the byte policy unset. Explicit durations and
Maximum request `Int.max`; the engine clamps this to its safe temporary-volume
allowance (a quarter of available space, or 2 GiB when capacity is unknown).
This removes the ordinary 2 GiB cap as an early limit on a requested duration,
but does not reserve space or promise unlimited buffering. It can also retain
more already-played segments for backward seeks. The protected playback window
may exceed the nominal budget rather than evict media the player still needs.
Storage and network use depend on bitrate and playback path, and may include unwatched material.
The cache remains temporary; this does not implement downloads or next-episode
preloading. Changing the preference does not reload active playback.

Direct preview constructors, scheduled library-channel requests and local
downloaded files keep Automatic. `softwarePacketCacheStorage` stays automatic:
tvOS software playback retains its separate purgeable-memory policy, not the
larger loopback disk allowance. Native AVPlayer/server HLS buffers are not
governed by the segment-cache byte budget.

Playback diagnostics identify an active cache's actual memory/disk storage,
usage/budget, and read-ahead target. Software/FEL packet caches publish bounded
metadata alongside native segment-cache status, without a synchronous cache scan.
The software producer reports a byte-limit status only while actually parked
at its budget, not from the file's Dolby Vision profile or a bitrate estimate.
The memory count excludes purgeable played history; disk counts include retained
segments/packets. Neither is substituted for contiguous playable seconds ahead.
Unsupported routes, cleanup, missing telemetry and replacement sessions clear
the rows. This is temporary cache usage, not download progress or guaranteed duration.
The TV overlay uses consistent label/value rows across all sections and groups
the source and engine beneath its left-aligned title. Numeric values use tabular
digits; the panel still yields to playback controls rather than covering them.

`PlaybackReadAheadBufferingHostedTests` uses the real engine with synthetic
H.264/AAC media and a range-serving loopback source. It compares Automatic with
5 minutes across the same 45-second supply outage at 2x playback, checks actual
displayed-frame changes (the clock alone is not playback proof), recovery,
source-byte growth and cancellation before server teardown. This is a controlled
simulator regression, not a reproduction of a particular rclone installation.
A buffer can absorb temporary shortfalls after it fills; it cannot make a source
whose sustained throughput is below the media bitrate keep up indefinitely.

## Live TV buffer

The separate device-local `LivePlaybackBuffer` defaults to Automatic and offers
10, 20, 30 and 45 seconds. Both app shells sample it for each real stream load.
`liveEdgeCushionSeconds` requests a minimum safe distance behind live; it never
moves playback closer than the source's normal holdback. Automatic preserves
the existing route policy. The option works across native HLS, loopback and
software routes independently of local rewind and on-demand read-ahead.

A raw transport stream can take real time to fill the cushion. HLS with retained
segments can fill at source speed. More buffering therefore trades broadcast
delay and potentially slower channel changes for resilience to short outages;
it cannot repair a sustained bandwidth deficit. Plozz allows the sampled
cushion in addition to its 30-second startup watchdog, bounded at 75 seconds.
Settings changes cannot alter an in-progress load's allowance. Scheduled
library playback does not inherit this stream-startup allowance.

For explicit cushions, the live indicator and Return to Live affordance use the
engine's safe-edge verdict so the deliberate delay does not look like a rewind.
Automatic retains the existing time-shift presentation. Returning to Live
respects the selected cushion rather than bypassing it.

## On-demand player clock

The on-demand timeline normally shows elapsed and remaining playback time.
On tvOS, stationary touchpad taps cycle through controls with playback times,
current local time at the scrubber and estimated finish time on the right, then
hidden controls. Clock values replace the two existing numbers in place without
adding a label or row; the current time keeps following the scrubber.
Turning off the remote tap setting leaves both visible and hidden controls alone
on a light tap. A center click then reveals hidden controls without pausing.
Otherwise physical clicks retain their transport actions, and swipes begin seeking without waiting for tap
recognition. Moving, held, cancelled, or clicked contacts cannot toggle the clock.
iPhone and iPad use native buttons on the two time labels instead of changing
the video-tap or scrubber gestures.

Scrubbing always shows the media position. On tvOS, hiding the controls preserves
the outgoing clock labels through their fade and stops clock ticks; the next
reveal resets to elapsed/remaining time. Mobile retains its reset-on-hide behavior.
Finish estimates use the current position and selected playback speed, and update
after seeking or pausing. Unknown duration or invalid timing omits the estimate.
Clock formatting follows the device locale/time-zone conventions. The clock only
ticks while requested, and mobile label slots retain their width during scrubbing.
Live TV retains its existing guide-based program times.

The TV timeline isolates text measurement in `PlayerTimelineLabels`: unchanged
display strings reuse their label view, while its geometry continues observing
fractional playhead updates. Text, clock-mode, model-identity, and Dynamic Type
changes still refresh the labels. Controls stay mounted and keep their existing
reveal/fade behavior; hidden playback positions are not frozen.

## Mobile player orientation

The iPhone full-screen on-demand and expanded Live TV players read the active profile's
`PlaybackSettings.orientation`: Follow device orientation, Portrait, Landscape auto
(the default), Landscape left, or Landscape right, in one flat native settings menu.
The existing playback-settings store and profile snapshot transfer carry the
preference; it has no effect on iPad, tvOS, or inline trailers.
Landscape auto permits either sideways direction and follows stable sideways
gravity even with iOS Rotation Lock enabled. One shared Core Motion source samples
at 5 Hz only for the active compact-phone landscape player. Two consecutive
unambiguous sideways readings are required; upright, face-up/down, and uncertain
readings retain the current side. Motion data stays in memory and is neither stored
nor transmitted. Native menu presentation defers side changes; backgrounding,
dismissal, ownership loss, and other preferences stop motion tracking.
Fixed left/right choices refer to the top of the phone, not UIKit's oppositely
named interface-orientation constants. They never follow physical rotation.
Compact iPhone browsing stays
portrait, including the guide when no eligible preview is playing. Expanded phone
windows with at least 600 points in both dimensions follow system rotation,
like iPad; opening a larger display does not itself request fullscreen playback.

Orientation is configured only in Settings > Playback, never in the player's
options menu. Existing persisted `auto`, `portrait`, and `landscape` values remain
compatible; `landscape` now displays as Landscape auto. Older settings without an
orientation still use that default. Both fixed directions use the same
profile-scoped persistence and transfer path.
The player opens immediately in the saved orientation, before version loading or
stream preparation. The first-use question and initial version picker use the
shared chooser directly inside that player, not a second sheet that can rotate
during presentation or dismissal. The exception is an upright iPhone opening a
movie or episode that is not known to have a single version when the profile asks
each time (or has not answered the first-use question) and the saved orientation
is a landscape one: the player opens in portrait so the chooser stays upright,
fades to black once a version is chosen, then rotates to the saved orientation.
A title known to have one version opens landscape at once. If an unknown inventory
needs no chooser (one server version or an offline file), the loading screen
rotates as soon as preparation finishes. Episode/version handoffs and in-player
version switching never change orientation. There is no extra browsing-screen loading overlay.
No stream or engine opens while a version choice is pending. Cancelling the choice
closes the player; profile/server session checks still gate playback. Episode/version
handoffs retain the preference. Loading and ready controls share the same top-leading
Close button and insets.
The mobile presentation owner supplies the shared player's dismissal action.
Failure-screen Back and end-of-playback dismissal use that same owner as the
mobile X button, rather than a SwiftUI dismiss action outside a SwiftUI cover.
On compact iPhone windows, closing a landscape player releases its orientation
policy as dismissal begins. A UIKit transition snapshot preserves the outgoing
screen coordinates and slides the player away while revealing already-upright
browsing. Reduced Motion, or an unavailable snapshot, uses the native crossfade.
Portrait exits retain the native slide transition. An existing native transition
finishes before dismissal starts; iPad and expanded phone windows keep system rotation.

The actual presented UIKit hosting controller owns on-demand orientations.
Live TV keeps one window-scoped owner while its destination is active, without
moving or recreating the playing view. With Auto selected, a visible, authorized
preview in a compact phone window that has presented video permits system rotation: accepted landscape
rotation expands that player, and rotating upright returns automatically expanded
playback to the guide preview. Manual fullscreen does not collapse on rotation.
Closing fullscreen restores portrait browsing and suppresses automatic expansion
until the phone is physically upright again. Forced interface rotation on Close
does not clear that suppression. Hidden previews, multiview, interrupted playback,
external playback, and inactive destinations cannot automatically expand.
Channel changes retain automatic return while fullscreen; callbacks still use
the coordinator's current authorization and source checks.
Native options menus and Custom zoom controls retain the
expanded player's window restriction, including when a presentation temporarily
covers its embedded owner; only removing that owner ends its policy.
Follow device orientation follows accepted system interface rotation rather than forcing rotation from
sensor notifications, preserving system rotation lock. Playback ownership never
applies a different window's or inactive profile's preference. Closing on-demand
playback also restores the browsing policy.
iPad follows system rotation and offers no app orientation control, preserving
multitasking. iPadOS refuses forced Portrait/Landscape changes in multitasking
mode, even when a window fills the display.
Rotation waits for native presentation transitions, including dismissal of the
pre-play sheet, rather than racing the selection continuation. A pending
presentation permits only the requested playback orientations plus the current
interface orientation needed to finish an existing sheet. Opening a native audio
or options menu must not unlock portrait during landscape playback. Transient
geometry rejections are logged and retried at most three times within a bounded reconciliation
window; they never replace the saved preference with Auto or show a window-management
toast. Dismissal, ownership changes, and newer requests cancel stale reconciliation.
Returning to the foreground rechecks the active player's orientation.

The mobile in-player Guide reuses the guide grid without its standalone top
inset, aligning the ruler with the current-program column. That column uses the
shared raised content surface inside the single outer glass panel, not another
glass layer. The standalone guide and tvOS grid retain their existing spacing.

## Mobile player gestures

On iPhone and iPad, double-tapping either side skips using the active profile's
backward/forward interval. Additional taps while the feedback is visible
accumulate from the requested position, not a lagging playback clock. Directional
chevrons and the signed total share a compact dark glass pill, replacing the main
controls while retaining the player's actual timeline in its normal position,
with its time labels, playhead, buffer and segment styling, and scrubbing behavior.
Each accepted skip launches one native chevron outward: right for forward, left
for backward. It starts partially folded, not flat, and opens to its normal shape
while traveling 20 points over 0.25 seconds. It then stops fully visible for half
a second and fades in place over 0.3 seconds. The pill reserves that travel
inside its layout before adding a 16-point outer inset, mirrored for backward
skips. The number-to-icon layout gap is 4 points, and the icon slot uses its
native width rather than extra blank space. Reduce Motion needs no travel space.
Rapid taps add independent,
overlapping chevrons without restarting earlier ones or queuing a replay.
Each chevron is removed after its own animation finishes; the signed total
retains its existing feedback lifetime. Reduce Motion shows one steady chevron
instead, and enabling it removes any moving chevrons immediately. Single taps
still toggle controls; native controls and open menus keep their own touches.

The mobile on-demand player owns hardware-keyboard playback commands: Space
toggles play/pause and Left/Right skip by the profile's configured intervals.
Keyboard skips reuse the cumulative gesture feedback and real timeline, including
while Up Next is visible. Commands yield to open menus, sheets, expanded cards,
scrubbing, external playback, and inactive scenes. Mobile key events do not also
enter the Apple TV remote recognizers. The native keyboard owner remains attached
through loading and engine handoffs; the visible overlay supplies its current
actions. Left/Right and Space have been confirmed on a physical iPad; simulated
full-player key delivery remains an unresolved interaction-test limitation.

When the iPad app runs on a Mac, moving the pointer over the on-demand player
reveals the controls. The video surface requests a hidden pointer while the
controls are hidden. Use the system window controls for full screen.

Mobile Up Next uses a tappable card with spoiler-aware artwork, the series or video
title and available metadata, plus a separate dismiss control. There is no separate
Play button; selecting the card advances to the next video. With playback
controls hidden, the card rests at the
bottom trailing corner with equal space to both player edges, clear of the
camera and home indicator. Revealing the controls lifts the same card
above the title and timeline; hiding them lowers it again. Play/pause and both
skip buttons sit above the card when visible. On Apple TV the card likewise
lifts for the transport overlay; its focus effect grows inward to keep both
resting margins equal. It still yields to menus that take remote
focus. When Up Next opens a version picker on Apple TV, the preferred file
receives remote focus, including when the episode ends while the card is
focused and autoplay advances. Cancelling the card's version choice before the
current episode ends returns to the paused player on both platforms. On Apple TV,
Up Next regains focus and Select reopens the picker. Cancelling an initial
version choice still closes the player.
Both platforms change position without sliding when Reduce Motion is on.
The mobile thumbnail fills its content row, preserving equal outer insets even
when the adjacent title wraps. Open player menus, expanded information cards
and scrubbing temporarily hide Up Next.

Holding on-demand video for at least one second temporarily accelerates moving
playback to at most 2x when the engine supports it; shorter presses do not boost
speed. Releasing, pausing, seeking, leaving the player, or backgrounding cancels
the override without changing the saved speed. Only a top-centered glass pill
with the active rate and fast-forward symbol is shown during the hold; the
timeline and its backdrop stay hidden. Both gesture pills reuse the player's
shared native Liquid Glass surface and its reduced-transparency/older-system
fallbacks. Text and native icons inherit the Info/Cast buttons' semibold callout
style together, keeping symbols proportional to their labels as text size changes.
They do not intercept touches. Live TV supports skips only inside an available
rewind window, not speed boosting.

In Auto-crop, pinch inward for cutout-safe active-picture fitting and outward for
screen-edge active-picture fitting. Neither deliberately trims detected picture
content, though the screen-edge level can extend behind the notch. Outside Auto-crop,
pinch outward for explicit Crop and inward for Normal's whole-frame fit.
Landscape safe fitting uses the full height behind the home indicator; portrait
keeps the full safe-area inset. Controls and ordinary captions retain their safe-area
placement. These choices use the existing zoom preference path without reloading video
or revealing the timeline. Authored subtitle geometry follows the displayed picture;
ordinary captions retain their screen-relative placement. Inline, tvOS, and external
playback keep their existing geometry. Horizontal seeking on the video surface is
not implemented.

Vertical, one-finger swipes in the outer 30% of the video adjust screen brightness
on the left and **system** volume on the right. The center, horizontal movement,
system-edge gestures and native controls do not change either level. The
profile-scoped Playback setting enables these gestures by default without
changing tap-skipping, pinch or keyboard preferences. They work in full-screen
on-demand and Live TV playback, including while Up Next is visible, but yield to
menus, sheets, VoiceOver, external playback and inactive scenes. Multiview and
inline Live TV do not adjust shared device outputs.

Timeline scrubbing disables shortcuts and both level recognizers without
deactivating the foreground playback session. Beginning or ending a seek must
not restore saved brightness; restoration belongs to leaving foreground playback
or dismissing the player. This applies to both on-demand and Live TV timelines.

Level feedback is a 32-by-156-point monochrome vertical capsule, inset 8 points
from the respective edge, plus any clearance needed there. It fills upward with
the swipe, without revealing the timeline. Only the fill and 16-point native output icon
are visible; the percentage is available to accessibility, not drawn on screen.
Volume uses the muted speaker at zero, then native one-, two- and three-wave
speaker symbols across the lower, middle and upper thirds of its range.
The icon is white over empty glass and black where covered by the fill, using
the same bottom-aligned mask as the fill. This preserves contrast through zero,
partial-icon crossings and full output without flipping the whole symbol at a
threshold. Native glass and reduced-effects backgrounds share the same layout.
The capsule slides through its nearest edge and scales on entry and exit,
without fading; Reduce Motion presents and removes it without animation.
Keep the feedback host mounted while idle so expiry can animate out.
Once visible, its fixed 44-by-156-point hit region accepts direct taps and drags:
the finger's vertical position sets the level absolutely, with the top at full.
Direct contact widens the capsule inward to 44 points, preserving its edge inset;
release returns it to 32 points. Ordinary screen swipes stay relative to the
whole player height and do not widen the capsule. The existing gesture surface
owns both interactions and excludes skipping, play/pause and speed holds during
direct adjustment. Window-coordinate geometry keeps the hit region aligned
with the safe-area-padded feedback, including Live TV and rotation. Expiry stays
cancelled throughout contact and restarts 1.2 seconds after release.
Dragging beyond full stretches the capsule upward; dragging below zero stretches
it downward. The opposite end stays anchored while the body gently narrows,
with increasing resistance and at most 20 points of extra height. Output remains
clamped, the icon keeps its size, and release springs back without changing the
level. Reduce Motion disables stretching and the spring.
Successful adjustments emit subtle selection ticks on supported hardware after
each further 5% movement from the last tick, in either direction. Small reversals
do not repeatedly buzz. Reaching zero or full output emits a stronger light
impact instead of a tick, not on every clamped update. Moving away and reaching a
limit again re-arms the feedback; starting at a limit does not buzz immediately.
Unavailable-output messages retain their wider inset and do not emit haptics.
The system-volume bridge drives an `MPVolumeView`'s
native slider, the same approach used by
[AetherPlayer](https://github.com/superuser404notfound/AetherPlayer/blob/main/Sources/iOS/Player/PlayerSystemVolume.swift);
it does not attenuate the engine or amplify past the system limit. The bridge
belongs to the actual player view and is removed when the swipe ends, preserving
the system hardware-button HUD elsewhere. An unavailable native output reports
unavailability rather than pretending to change volume. Brightness is restored
when playback leaves the foreground or closes, unless something else has since
changed it. The fullscreen presentation owns that brightness lifetime across
episode, channel and engine handoffs, not each replaceable gesture overlay.
System volume remains at the user's chosen level.

## Mobile playback settings

Before the first multi-version movie or episode, both platforms ask the profile
to **Ask every time** or **Choose automatically**, using the shared Live TV
introduction layout. Asking opens the version picker; choosing automatically
immediately resolves and starts that video without another choice.
Settings > Playback > Version selection can change the mode later; the existing
profile settings payload carries it through switching, transfer, and cloud sync.
Unanswered older profiles retain their per-title memories but still see the
introduction on their first multi-version playback.
The old Remember my choice mode migrates to automatic selection.

Before deciding whether a picker is needed, the gate awaits the provider's
authoritative `playbackItem(id:)` inventory, even for a cached one-version seed.
Both shells await the existing bounded cross-server discovery rather than relying
on the detail page's speculative background pass. Same-account edition sources
are refreshed before presenting their files; partial lists and failed
remote discovery cannot fall through into playback. On iPhone/iPad, ordinary
Play prefers a usable download and skips server inventory and version prompts.
If the viewer explicitly chooses a server file, only a downloaded original of
that same account, item, and file can replace the stream. For editions stored
as separate single-file items, the selected item identifies the file. A reduced-quality
download still plays from Downloads or when selected in Offline Mode.
Incomplete or missing copies cannot hide a completed file. Matching uses captured
provider identities or account-scoped source references, never a bare server item
ID; media kind and episode ordinals remain boundaries. Local subtitles and metadata
follow the chosen file. Episode prefetch resolves the incoming episode locally,
and a newly available eligible download supersedes an already-prefetched server stream.
tvOS shows a loading indicator during its server inventory wait.
Cached automatic recommendations are recomputed against the complete inventory;
deliberate selections keep their precedence.
Discovered primary references are stamped with that fresh inventory before a
choice is routed, so selecting one file cannot collapse the remaining choices.
Preparation failures retain their typed message on both platforms and record a
safe stage/error code in the playback journal; raw server descriptions and URLs
are not shown.
When Jellyfin or Emby explicitly refuses conversion but advertises direct play
for an identified version, the managed player offers **Try original quality**.
Only that action lifts the current selection's limit. It renegotiates the same
version. Even after an automatic codec retry, another version or the next item
uses the original quality limit; profile defaults do not change. A generic
incompatibility or authorization failure does not offer this action.

**Remember series version choices** is an independent, default-on profile setting,
not a first-use question. It controls reads and writes of episode/series version
preferences across detail pages, player switches, and the pre-play picker.
Disabling it retains stored preferences without applying or replacing them;
movie-specific memories and explicit selections remain intact. Asking always
opens the picker, with the preferred/recommended version selected.

On tvOS, the introduction and version list stay in the player's existing overlay
as centered, content-sized cards, up to 1,100 points wide and 860 points tall.
Longer content scrolls within the available safe-area height; shorter content
must not stretch the card or push Cancel to the screen edge.

`PlaybackVersionChoiceModel` gates player creation and next-episode/playlist
handoffs. Ask every time includes autoplay. Automatic selection uses the shared
detail-page resolver: explicit selection, permitted movie/series preference,
then the existing device-capability recommendation and server-default fallback.
A missing preference never opens a picker in automatic mode, even when only one
version remains. Automatic choices do not overwrite explicit memories or turn
an automatic source into a manually locked source. Cancelling does not start playback
or record an unchosen file. In-player version changes and retry/failover do not
repeat the introduction. Qualified picker IDs still resolve to original
account/item/file identities before playback.

Mobile Playback settings keep network quality limits on the main page and move
codec selection and forced transcoding into Advanced. Only unsupported codec
selections and enabled forced transcoding show brief contextual notices.
The community-marker row retains a short disclosure of the services and title
IDs used for lookups; changing this layout does not change playback preferences.

Quality selection observes `NWPath.usesInterfaceType`, including the physical
interfaces reported beneath a tunnel. When several types are eligible, it uses
their `availableInterfaces` preference order rather than always choosing cellular.
An interface must still pass `usesInterfaceType`: availability alone does not
establish eligibility. `isExpensive` is not an interface type either; Personal
Hotspot can be expensive. Missing preference evidence retains the conservative
cellular fallback when cellular is eligible.
An offline transition retains the current session's selection rather than
restarting playback with the cellular limit. A usable new route immediately
re-evaluates the saved settings and server locality. An initially unresolved
or explicitly cellular path retains the existing conservative cellular policy;
no VPN is disabled or bypassed. Diagnostic path records include interface
booleans and type preference order, not network names, addresses, or credentials.

Jellyfin/Emby compatibility renditions retain the server's stream-copy decisions
when the source fits the selected quality and conversion is not forced. Codec
preferences do not turn compatible copied video into a new encode. Oversized,
unknown-size capped sources, forced conversion, and bitmap burn-in still
prevent video-copy escape. Plex likewise permits compatible native video copy
and validates the decision before starting the same owned server session.
Unsupported audio remains server-converted; only an explicit video-and-audio
copy decision earns the lossless server-remux label. A codec fallback forces
encoding for that retry, so it cannot copy the same failed bitstream again;
the saved quality, codec, and force-conversion preferences remain unchanged.

Native server HLS renditions start and resume through AVPlayer's automatic
stall-minimizing buffering, rather than explicitly bypassing its buffering
decision. Playback speed is preserved without a fixed buffer duration
or client-side delay. Ordinary direct files, trailers, and non-server streams
retain immediate playback. `StreamingBufferingHostedTests` exercises an actual
decoded H.264/AAC stream with a delayed second segment and checks recovery at
the selected speed without replacing the player. Automatic buffering cannot
predict an arbitrary encoder pause or compensate for a server that cannot
sustain playback; this fixture does not validate a real server's capacity.

Converted-stream format inspection waits up to 60 seconds for the current
AVPlayer item to become ready before starting its five-second track-probing
window. Cold server encoders must not consume that window before media arrives.
Failed or replaced items stop the probe; missing formats stay unknown rather
than being inferred from request flags. This affects measured codec and dynamic
range reporting, not playback buffering or the server's conversion policy.

Plex renditions opt into a session-scoped keepalive every ten seconds after
playback starts, including while paused or buffering. It does not depend on
position changes, scan a library, update watch progress, or scrobble to Trakt.
The playback owner cancels and drains an in-flight ping before stopping or
replacing its rendition. Original files and providers without this capability
do not start a maintenance loop. This preserves an active server session while
the app can execute; it cannot keep a session alive while iOS suspends the app.

The native AVPlayer engine supports the same iOS Picture in Picture contract
as Plozzigen, including server renditions. Its inline layer is retained across
player replacements, and the controller is notified when the player changes
even if the layer does not. PiP continuation and background-audio preferences
remain independent. Native captions switch drawing ownership for external
presentation and revert to the shared overlay afterward; stop clears the
presentation state and detaches the old player.
Returning after backgrounding restores active PiP to the inline player on iOS
and iPadOS. PiP opened while browsing in the app stays active; transient
inactivity such as Control Center does not trigger restoration.

## Invariants

- **Engine-agnostic.** All transport chrome drives engines through the
  `VideoEngine` protocol — never down-casts. A second engine
  (Plozzigen / AetherEngine) must work with the same chrome and `PlayerViewModel`.
- **Resume is the contract.** Progress reports back to the provider on
  pause/seek/end so `Continue Watching` is always accurate.
- **Subtitles through the rules pipeline.** No view directly twiddles
  AVPlayer text style — it all flows through `SubtitleStyleRules`.
- **No secrets in URLs logged.** Stream URLs frequently embed tokens —
  `PlayerViewModel` redacts before logging.
- **Fade before switching on tvOS.** For on-demand playback, a matching
  dynamic-range or frame-rate change gets a 0.35-second fade to black before
  teardown or engine commit. The separate black hold covers the display switch.
  When neither matching preference applies, use a 0.15-second fade without
  waiting for a display callback. tvOS can report that both matching settings
  are off, but not which one is on; otherwise consult the two profile settings.
  Between prepared episodes, keep a compatible display range to avoid resetting
  through the menu's mode. Only known matching range **and** frame rates permit
  an early reveal. Live TV keeps its own `LiveChannelDisplayTransition` rules.
  `PLZXHAND DISPLAY` lines (opt-in) time each switch and veil.

Plozzigen's Audio **Processing** row samples Aether's active audio pipeline
label, independently of source-video probe availability. `TRUEHD → FLAC
bridge` or `TRUEHD → EAC3 bridge` identifies ordinary channel processing.
For on-demand original-source playback, source audio diagnostics sample the
confirmed active engine track on every tick, not the initial provider snapshot
or a pending menu selection. Codec, profile, channels/layout, sample rate, and
bitrate are replaced together; unavailable properties clear the previous track's
values. Server-transcoded renditions and live-stream sampling retain their own
metadata paths. Source-track refresh does not change Processing or Encoding.
Apple TV shows **Passthrough** from the active bitstream renderer, not the
saved preference, HDMI connection or stream-copy label. **Source quality**
describes the selected track before processing. Neither confirms what a TV or
receiver decoded; a lossless DTS-HD MA source can still send only its DTS core.
Both TV and mobile also show **Encoding**: **Lossless encoding** for an active
FLAC bridge, **Lossy encoding** for EAC3 or APAC, **No re-encoding** for stream-copy,
and **Decoded to PCM** for the software decoder. These display-only descriptions
recognize the active engine's pipeline labels; unknown labels keep their raw
Processing detail without an encoding claim. They describe the local encoding
step, not the original recording's fidelity, resampling/downmixing, or the
receiver's final output. In particular, stream-copy of a lossy source is not
labelled lossless. The same shared rows follow live pipeline changes on both
platforms, without changing audio selection or conversion behavior.
Height-channel conversion and experimental Dolby Vision FEL reconstruction are
disabled in load options and excluded by engine package traits. Their controls,
search results and request fields are removed; legacy saved profile values are
ignored. Ordinary surround audio, standard Dolby Vision playback and native
E-AC-3/JOC stream-copy remain unchanged. Software playback uses channel PCM.
The separate beta-only **P7 FEL → P8.1 conversion** setting defaults on per
profile. It uses native P8.1 curve folding, not full FEL reconstruction. Confirmed
FEL playback exposes a session-only override in TV Playback/mobile Video options;
off reloads at the current position and play/pause intent using HDR10. Unknown P7,
previews and live playback remain conservative; MEL still converts automatically.
See [FEL policy](../../docs/playback-engines.md#dolby-vision-fel) for limitations.
Diagnostic parsing still recognizes historical rendered-PCM and APAC labels;
those labels do not imply that Plozz enables the corresponding conversion.
Both native and Plozzigen engines declare multichannel content to the audio session.
Compatible AirPods use Apple's spatial rendering and head-tracking preferences;
Plozz does not force either setting or require an AirPods-specific toggle.
Stream-copy and software-decoding routes retain the engine's own labels.
If an engine reports compressed E-AC-3/JOC, its label is **No re-encoding**,
not inferred from the source badge or mislabeled as PCM.
The row is unknown until the engine publishes a pipeline and follows track
changes, fallbacks, and teardown. Do not infer it from the Atmos source badge,
channel count or requested bridge mode, or parse the label to make
playback decisions. **System output** reads `AVAudioSession.renderingMode`, and
**Connection** reads fixed output-port types (HDMI, AirPlay, Bluetooth, etc.).
Both refresh while diagnostics is open, on every playback engine. Unreported
values are omitted, never inferred from the source, channel count, settings, or
an older sample. No personal device names or route identifiers are collected.

Mobile VOD and Live TV diagnostics inherit the app's shared sheet palette for
both text and background. The TV video-overlay palette must not override mobile
sheet content, including when the app is in Light mode.
Descriptive output labels are localized; format and connection brands such as
Dolby Atmos and AirPlay remain verbatim in both layouts.
The system's rendering mode does not detect the physical speaker layout.

The TV diagnostics use three columns capped at 1280 points (two-thirds of a
1920-point TV viewport), above the measured visible playback controls, including
the Info/Cast tabs and cards. Format summaries combine related video/audio facts;
system output includes the connection, while Processing remains separate.
The buffer row labels player and engine measurements independently. Both platforms
use **Source** for the video format summary (for example, `Dolby Vision P7 · 10-bit`);
server transcodes use **Stream** because those facts describe the current rendition.
The summary retains reported color/range facts without inferring compatibility,
FEL processing, or display output from the profile or bit depth. It does not label
Profile 7 as a confirmed dual-layer decoding route. Playback-health metrics, including zero
stalls/drops, memory, thermal state, and seeking, remain visible. Mobile retains
its expanded, scrollable rows. Long filenames are
limited to two lines on TV (the mobile sheet keeps the complete value). If a
tall menu leaves no room for the complete panel, diagnostics temporarily yield
to the controls instead of overlapping them, clipping rows, or shrinking text.

Native asset diagnostics identify `original-url`, `provider-manifest`,
`provider-initialization-repair`, `subtitle-wrapper`, or `trailer-composition`
without recording the URL or tokens.
Bypassing the legacy tvOS wrapper preserves native media delivery; it is not
proof of HDR10+ HDMI output, nor a change to the Plozzigen path.

Negotiated HEVC server transcodes also inspect a bounded, same-origin fMP4
initialization segment for an empty `sdtp` in an empty sample table. Emby's
muxer can emit this box, which makes AVFoundation fail with -11829/-12848
before decoding. Only that empty box and its ancestor sizes are changed;
codec headers, HDR metadata, timing, audio, and encoded samples are preserved.
The repaired initialization and fixed VOD playlist are served by an item-owned
resource loader; media segments keep their exact provider URLs. Adaptive,
live, encrypted, byte-range, foreign-origin, and multi-initialization playlists
remain untouched. Inspection failure retains normal playback and codec fallback.
`HEVCInitializationPlaybackHostedTests` covers the native rejection, repaired
decode, and seeking with a six-second synthetic FFmpeg `testsrc2`/silent AAC
fixture (160x90, 24fps, x265 `hvc1`, one-second keyframes), not captured media.
Its video initialization deliberately adds the empty 12-byte `sdtp` box.

WebVTT sidecars distinguish caption class names from literal CSS colors.
An unstyled `<c.green>` is a compatibility alias for bright `lime` (`#00FF00`),
while CSS `color: green` and SRT `<font color="green">` retain `#008000`.
Header `STYLE` foreground colors support global `::cue`, cue-element/class
selectors (including compound classes and selector lists), common named colors,
hex and RGB/RGBA values, inheritance, specificity, source order and `!important`.
Explicit rules override class defaults; nested spans restore their parent color.
CCExtractor's blank line after `STYLE` is tolerated. External stylesheets,
conditional/complex selectors and other CSS properties are not interpreted.
All resulting colors still obey the viewer's existing source-color preference;
unstyled text retains the viewer's chosen color. Native/engine-decoded attributed
captions keep their decoder-supplied colors rather than reinterpreting them.

Foreground recovery captures a request- and engine-scoped position before
suspension can reset the decoder clock. An internal engine recovery at zero is
not proof that the correct position survived. Restoration uses the normal
latest-wins seek queue and verifies the landing before reconciling play/pause;
an explicit user seek supersedes the saved point. Continuing PiP/background-audio
sessions are not rewound. Paused/recovering heartbeat callbacks cannot report
false playback at zero, and a stop retains the saved position even after load
generation invalidation.

After a committed seek, a software output that is playing or refilling is
allowed to prime its queues without a pause/play kick. The resume check has a
bounded lifetime, but its timeout is not a viewer pause.

On iPhone/iPad, `PlayerSceneLifecycleReader` forwards UIKit lifecycle notifications
from the player's own window scene, including when a full-screen UIKit host has
retained an active SwiftUI environment. It detaches with the player and ignores
other scenes. This is the mobile lifecycle source; the SwiftUI scene observer
remains the tvOS source. A paused engine released in the background must rebuild
even when its playback clock still contains the saved position.

Diagnostics resolve the active internal AVPlayer on each sample, including
Plozzigen player/item replacements. The player buffer, engine cache frontier,
stall count, and dropped-frame count are separate measurements; unavailable
values remain unknown. A ready player with no contiguous loaded range reports
zero buffered seconds. Loopback delivery throughput is not labelled as media
server/network throughput, and encoded stream bitrate is not a network rate.
The instance counter labels native adapters rather than claiming to count every
AVPlayer hidden inside third-party engines. New stall records retain measured
player/engine buffer context in the existing playback journal.

The existing TV overlay and mobile sheet also expose the engine's cached 1 Hz
statistics: recent (~10 seconds) and session-average **played audio + video**
bitrate, audio-bridge output bitrate, active video decoder, transferred bytes,
producer restarts, source/mux/server byte counters, bridge buffer, and resident
memory. These reads add no network requests or second sampling loop. Missing
measurements disappear rather than retaining a prior route's values or inventing
zeroes. Real zero counters remain visible.

The TV panel retains its existing background scrim and avoids live-video
backdrop sampling. Its glass-like edge is a subtle one-point gradient highlight,
not a full-panel blur or a bright opaque outline. The highlight stays visible
around the whole perimeter, with only a slight top-to-bottom variation.

**Audio delivery** maps the engine's typed outcome independently of its decoder
label: stream copy, converted, decoded to PCM, player-managed, no source audio,
or audio dropped. No source audio and a failed audio pipeline remain distinct.
The value clears with the rest of the snapshot on teardown or route changes;
an unknown outcome is omitted, never inferred from the source codec or receiver.

**Local delivery** is the engine-to-AVPlayer link, never the media server's
network speed. **Source read rate** measures transfers from the source,
which can also be a local file. **Read / muxed** lists source bytes then
mux output bytes; **Local server** lists served bytes and requests. **Mux A/V gap**
is the producer's audio/video timestamp gap, not measured display/speaker lip sync.
The remote-HLS bypass does not relabel declared playlist bandwidth as measured
played bitrate. Native AVPlayer transfers, dropped frames, and stalls sum all
access-log entries for the current item; the engine's session-wide dropped-frame
counter takes precedence across its internal item replacements. Engine RSS and
the app's physical memory footprint are distinct measurements.

Playback diagnostics row labels use the shared app localization catalog on TV
and mobile. Media filenames, server names, codec identifiers, and the HDR format
label remain verbatim; do not mark app-owned field labels as developer content.
TV rows wrap longer translations and values rather than truncating them.

Diagnostic builds also journal cached Plozzigen pipeline snapshots at most once
every two seconds, independent of whether Playback Info is open. These read the
engine's existing off-main telemetry rather than issuing additional synchronous
AVFoundation reads. The record separates source bytes fetched, muxed bytes,
served bytes, reader-window bytes, and cached media; the native consumer's
loopback throughput must not be called the media server's network rate.
`audio POLICY` records language/default-selection inputs and `audio SELECTED`
plus the pipeline snapshot identify the engine's actual audio track and delivery
path. None of these diagnostics change the audio selection policy.

## Playback options and zoom

On Apple TV, open **More (…) → Speed** during on-demand playback. Press Left or
Right to adjust the rate inline (0.25–2×, in 0.05 steps). Speed has no separate
transport button. Zoom Mode opens a submenu. Normal, Crop, and Stretch apply and return; Custom
adjusts directly on its row (50–200%, in 1% steps), including values below 100%
for zooming out. Back returns to More and restores the Zoom Mode row.
The rows and native input scope are shared with subtitle appearance. All screens
retain one native input host and menu width. The host forwards presentation
environment values explicitly, not the outer SwiftUI graph's focus environment,
which can retain duplicate highlights. Mobile adds Zoom Mode to its existing
native playback menu. Live TV offers the same zoom controls without playback-speed
changes.

Normal centers the entire encoded frame in the full video surface without cropping
or stretching. Any letterboxing or pillarboxing from the fit is symmetric, even
when the camera cutout is on one side. Normal is not every player's default.
Crop enlarges proportionally, Stretch fills both axes without
preserving proportions, and Custom scales from the cutout-safe fit in mobile
fullscreen or the full surface elsewhere. For these manual
modes, `VideoPresentationView` transforms and clips only the stable video surface,
without restarting playback, changing the engine layer's gravity, or processing frames.
The subtitle overlay uses the same displayed-video rectangle for source-positioned
and bitmap cues, including both axes under Stretch; ordinary text size, screen
position, and transport geometry stay independent. Plozzigen uses the software
renderer's displayed size or the native item's presentation size before falling
back to coded dimensions.
Authored bitmap clearance maps the image, lower-region envelope, and protected
artwork boundary through that same zoom/stretch geometry before moving a region.

The profile's **Default player zoom** is stored separately for iPhone, iPad and Apple TV.
It applies to movies, episodes, extras, trailers and Live TV; each platform starts
with Normal. Older saved Auto-crop defaults reset to Normal once;
other modes, Custom percentages and cutout-safe preferences remain intact.
New explicit Auto-crop choices survive reloads and profile transfer.
Unsupported engines fall back to Normal without changing
the saved choice. Unidentified disc-menu timelines retain Normal framing.
An explicit zoom-mode choice, including Normal or a Custom percentage, is remembered
per profile, device type and movie/series. Synced choices apply only on the same
device type. Older title choices without a device type give way to the platform
default until the viewer makes a new choice. Auto-crop's
screen-edge/cutout-safe pinch level instead updates the profile's shared framing
preference for the current device type. It carries across movies, shows and live
channels, including titles with an older saved Auto-crop level. It does not change
the default zoom mode or another device type's framing. Player composition binds
the profile's existing `PlaybackSettingsModel` to `PlayerVideoZoomModel`; Live TV
receives that same model through the shell environment. Only presentation choices
are saved, never detected rectangles. Until the first shared pinch choice, Auto-crop
defaults to screen-edge fitting. Defaults and temporary
unsupported-engine fallbacks do not write preferences. Series choices follow later
episodes and shared external IDs across servers; movie keys use strong external
IDs with an account-scoped fallback, never title matching. Existing series keys
and profile-transfer storage remain compatible. Changing a live channel restores
the platform default rather than the previous channel's manual choice. PiP and AirPlay retain
their system-owned presentation rather than inheriting this local viewport crop.
Both production playback engines offer **Auto-crop black bars**, with no
menu subtext. A shared, cancellable
AetherEngine analysis measures encoded borders in SDR, HDR10/HDR10+, HLG, and
Dolby Vision output, using existing frames
and no additional decoder or stream. It scales and translates the original surface
uniformly, including asymmetric borders, and caps automatic magnification at 2x.
The detected picture maximizes the screen-edge viewport by default, preserving its
aspect ratio without deliberately trimming picture content; the notch/Dynamic Island
can obscure part of that larger picture. In Auto-crop, pinching inward fits the same
active picture inside the cutout-safe viewport; pinching outward restores screen-edge
fitting without switching to Crop. Both levels preserve the entire detected picture,
including on videos without encoded bars. Height-limited videos can have the same size
at both levels. In landscape, the home-indicator strip does not reduce video height.
Encoded black borders do not consume usable width. Outside Auto-crop, pinching outward
selects explicit Crop and pinching inward restores Normal, never Auto-crop.
Controls and subtitles keep their existing placement.
On TV and inline surfaces without safe-area fitting, the picture uses the full viewport.
Aspect-ratio differences can still leave bars.
Before the first confirmed measurement, Auto-crop fits the whole frame to its selected
viewport. Once confirmed,
framing survives seeks, buffering and unavailable/expired detector evidence for
the same source and display aspect ratio. Fresh confirmed measurements, including
full-frame evidence, replace it without an intermediate Normal zoom. A separate
source identity changes on loads/stops, not on seeks or analysis resets; source
replacement, known display-aspect changes, unsupported/invalid measurements and
presentation teardown clear retained framing. Engines without a source identity
do not retain unavailable evidence. Missing or provisional dimensions during a
seek keep the last confirmed display aspect until playback is ready. Sparse detection
can miss changing edge content; fitting is best effort, not a guarantee against
clipping tickers or burned-in captions. Dark or uninformative frames cannot
establish a crop. Native quarter-turn rotation and mirroring map measurements
into the upright display canvas after clean-aperture/sample-aspect correction.
Multiview keeps its original slots and defaults; visible
panes share the engine's bounded four-session analysis admission.
Native analysis borrows the decoder's original pixel format and size. A bounded
worker converts its private copy to CPU-readable NV12 for SDR, P010 for PQ/HLG,
and half-float RGB for Dolby Vision or unknown source color. It does not
interpret a Profile 5/10 IPT base layer as ordinary PQ luma or change playback
color settings. Output selection follows source color, not the panel-clamped
playback badge, including on SDR displays. `NativeVideoEngine` receives the shared analyzer from both app
composition roots; its default/test initializer remains explicitly unsupported
without injection. Load, seek, teardown and PiP release or invalidate analysis.
Pixel-format and size requirements must not be placed on the AVPlayer output:
they also renegotiate the displayed format and can persist after the tap is
removed, affecting HDR/Dolby Vision presentation. Private conversion runs at the
2 Hz analysis cadence into a buffer no larger than 320x180; the borrowed decoder
buffer can remain full resolution. Its original display canvas is retained
separately and size changes invalidate pending results. Disabling analysis
releases only its owned tap.

Manual movie audio selections remember the track for the same profile, account,
movie and file, independently of the per-series audio-memory toggle. Playback checks
current track metadata before reusing a stream index. Only the language preference
travels across servers and versions. The Mac and mobile/TV players share
`SeriesTrackMemory`, initial track selection and decoder inventory matching.
Silo's audio ordinals and original MPEG-TS provider indexes can differ from
the decoder's stream IDs. Match those inventories by unambiguous metadata,
not overlapping numbers. Without a language tag or declared default, transport
movies start on the first usable program mix. Rendition changes map back to a provider
row only when the metadata identifies it.
Regional preferences match the supplied tag
first; an unambiguous VFF/VFQ label can distinguish otherwise generically tagged
French audio. Bare VF does not identify a region. Audio memory captures the outgoing title before
a server-rendition replacement clears its request. Series audio/subtitle toggles
and series-only subtitle memory are unchanged. Storage is read during playback
setup and written for manual choices, not during frame analysis or seeking.
Server-rendition selection receives remembered language before requesting the
stream, using the selected title's metadata or a passive provider metadata read
when an ID-only caller has no item. Next-title preparation must not reuse the
outgoing title's preference metadata.

Dark picture content can establish a crop without reaching a bright-scene
average: the detector also accepts a broadly supported center distinguishable
from black, with a candidate spanning at least half the frame. Near-black noise
and isolated dim objects remain unknown. This does not shorten the existing
three-sample, one-second confirmation or hold playback for detection.
When a dark foreground hides the center but distinguishable content reaches
all four sampled edges and covers at least a quarter of the frame, the detector
can confirm full frame instead of losing confidence. This additional path can
only preserve or expand to full frame; it never authorizes an inward crop.
Detector evidence still expires normally, and seeks/source changes still reset it;
the presentation's retained framing is not a fresh detector observation.

The hosted active-picture regression uses original `testsrc2` fixtures at
320x180/24 fps for 18 seconds: 28-pixel top/bottom bars before 8 seconds and
from 14 seconds onward, with full-frame content between. The MP4 uses libx264,
CRF 28 and yuv420p; its WebM counterpart uses libvpx-vp9, CRF 32. Tests require
real native/software detection, continuous cropped presentation through forward/
backward seeks, positive expansion to full frame, pause, and retained surface
identity. The native case serves the MP4 stream-copied as finite loopback
HLS, avoiding an assumption that the simulator supports hardware H.264 decoding.
Checks seek to a known starting position after loading so startup latency cannot
consume the short test clip. The performance lab uses the existing 1080p fixture
packaged the same way, with players paused until all have loaded.
Hosted coverage includes synthetic 4:3 video and a 720x576 H.264 fixture with 64:45
sample aspect (16:9 display), checking real native and software playback without
changing the video layer, playback position, or subtitle text geometry.
The rotated fixture is a stream copy of `active-picture.mp4`, produced with
FFmpeg `-display_rotation 90 -i active-picture.mp4 -map 0:v:0 -c copy
active-picture-rotated.mp4`. Native analysis must retain the original upright
aspect and crop axis while retaining the native output's original dimensions.
Engine regressions bound the worker-owned buffers to 320x180. A hosted HDR
regression compares the same displayed frame's native format and linear RGB
before, during, and after analysis, including the half-float conversion policy.
This does not substitute for physical-device Dolby Vision output verification.

`active-picture-dark.mp4` is an original six-second SDR fixture with an animated
dim pattern and 28-pixel top/bottom bars. The native and software hosted regression
requires a crop within three seconds of the first displayed frame, without a
bright scene or paused playback. Generate it with FFmpeg:

```sh
ffmpeg -f lavfi -i "nullsrc=s=320x180:r=24:d=6,geq=lum='if(between(Y,28,151),28+mod(X+Y+N,6),16)':cb=128:cr=128" \
  -an -c:v libx264 -preset fast -crf 12 -pix_fmt yuv420p -color_range tv \
  -colorspace bt709 -color_primaries bt709 -color_trc bt709 -movflags +faststart \
  active-picture-dark.mp4
```

`testLocalSDRActivePictureSceneReproduction` accepts a private JSON configuration
file through `PLOZZ_CROP_MEDIA_REPRO` (`TEST_RUNNER_PLOZZ_CROP_MEDIA_REPRO` from
xcodebuild), containing a local-file or loopback `url` and a `start` time in
seconds. It uses Plozzigen for SDR media, including HEVC files that the native
player rejects, and retains twelve seconds of timestamped measurement/unknown
states and the selected engine route. It checks initial recognition within three
seconds and advancing playback, not uninterrupted confidence or HDR color
fidelity. Inspect the entire trace for subsequent confidence loss. Credentials,
source media, and captures stay outside source control; the operator owns and
closes any authenticated loopback source.

`testLocalActivePictureVariety` extends real-media coverage through a private
`PLOZZ_CROP_VARIETY_REPRO` JSON file (`TEST_RUNNER_PLOZZ_CROP_VARIETY_REPRO` from
xcodebuild). Supply an array of at most twelve cases, each with `label`, local-file
or loopback `url`, `start` seconds, `videoRange` (`SDR`, `HDR10`, or `DolbyVision`),
and independently inspected `references`. Each reference contains `from`/`to`
seconds relative to `start` and a normalized `[x, y, width, height]` `rect`.
Use reference intervals only where source framing is known; leave transition
intervals out rather than pretending sparse screenshots locate an exact cut.
Verify source signaling independently and do not derive reference bounds from
the detector being tested.

The twelve-second replay retains per-case first-frame readiness, first accurate
measurement, advancing source positions, unknown states, geometry and route.
It checks recognition within three seconds of enabling analysis, boundary error
within 0.015 per normalized edge, no clipping beyond that tolerance, no later
confidence loss, at least one accurate sample in every reference interval, and
more than ten seconds of playback progress. Each case runs
even if an earlier case fails. Native presentation additionally compares a paused,
same-time displayed frame before, during and after analysis using the HDR
regression's readback helper; software presentation explicitly reports that
native color readback is unavailable. This is neither a startup-overhead benchmark
nor physical-device Dolby Vision verification. Preserve complete traces, including
failed cases; a single early correct measurement does not establish stability.
Reference thumbnails may be brightened privately to inspect boundaries, but
their appearance is not evidence of HDR color fidelity.

The optional `testLocalPictureRelativePGSStaysInsideMeasuredPicture` hosted
test accepts an authorized local HDR clip through `PLOZZ_PICTURE_MEDIA_REPRO`
(`TEST_RUNNER_PLOZZ_PICTURE_MEDIA_REPRO` when invoking xcodebuild). It verifies
decoded dialogue bitmap geometry and actual painted caption bounds against
the measured picture, then verifies that clearing the overlay removes that text.
Media and captures stay outside source control. Validation covered real SDR,
HDR10 and Dolby Vision Profiles 5/8 on macOS, including 4K HDR10 and Profile 8,
and real HDR10/PGS presentation on both simulators. HLG has pixel-buffer
regressions, not real-source playback evidence; simulator/macOS results do not
establish physical-device HDR output or energy use.

## Subtitle appearance

**Position** selects **Bottom of screen** (the existing default) or
**Bottom of video**. **Vertical offset** keeps the existing percentage adjustment
measured upward from that reference's bottom. Saved choices, offsets, and the
default are unchanged; these labels do not introduce new placement presets.
This lives in the existing profile-scoped subtitle style, including the separate
Live TV style. Bottom of video uses measured active bounds when available and otherwise
the displayed video, intersected with the visible viewport. It does not change
source aspect ratio or resize authored subtitle canvases. Ordinary dialogue and
dual lanes use that reference vertically; their horizontal center, offset, and
wrapping width use the displayed video, not the detected side bars, so a held
line doesn't slide as a scene changes. Eligible lower bitmap regions move together
without scaling, while fixed artwork and independently source-positioned text
retain their authored placement. Font/color controls do not apply to bitmap
subtitles; their player editor exposes picture positioning instead.

`Match Apple TV Subtitle Style` (`Match Device Subtitle Style` on mobile)
reads this device's subtitle appearance through
MediaAccessibility and applies it to Plozz's text overlay, including Plozzigen
playback. The actual system typeface is retained even when it is not in Plozz's
font picker, including descriptor features such as small capitals. Text-line
backgrounds and the enclosing window keep separate colors/opacities; the window
retains its corner radius, including square corners. Plozz maps device text sizes
to its overlay scale and derives window padding from the resulting point size.
System appearance changes and foreground return
refresh the overlay. All appearance controls remain visible and show effective
system values. The first real edit freezes that complete appearance into the
profile, applies the edit, and switches matching off; a no-op edit does not.
The toggle and custom appearance remain profile-scoped and sync only with that
same profile. Matching resolves against each device's own system settings; it
does not copy one device's accessibility appearance to another profile/device.
Turning matching back on resumes the current device settings. New/default styles
start with matching enabled, while persisted choices and legacy custom migration
retain their existing behavior.
`Reset to App Default` restores Plozz's own Atkinson/outline appearance and turns
matching off; it leaves the profile's ASS/SSA override unchanged.
Enabling matching over a custom style requires confirmation in both editors;
Cancel leaves the style untouched. Disabling matching and the first custom edit
remain immediate.
On tvOS, numeric and choice rows reserve Left/Right for adjustment, including
at numeric bounds. The native focus scope prevents diagonal escapes to Back
without changing Up/Down navigation. It consumes horizontal clicks and swipes
directly instead of relying on SwiftUI's fallback move command. Each click/swipe
starts with one fine step; held clicks repeat after a short delay and accelerate,
stopping on release, cancellation, focus loss, dismissal, or app deactivation.
The scope also declares horizontal input ownership so window-level sidebar
observers cannot mistake an adjustment's unchanged focus for a page boundary.
Right opens submenu rows, including the nested System Fonts list, once per
click/swipe; Select remains available and holding Right does not repeat navigation.
All subtitle-style screens retain the same native input scope so changing screens
does not tear down the focus binding before the selected font receives focus.
The matching option names the device directly, without a focus-dependent helper
paragraph changing the rows' positions.
Explicit system font, text-color and opacity overrides take precedence over
the corresponding source formatting. Image-based subtitles retain their authored
pixels. This maps Apple's public appearance settings, not its private layout
algorithm or pixel-identical glyph/effect rendering.

Frozen styles retain a securely archived font descriptor (traits, feature
settings, variations and cascade), text opacity independently of overall
opacity, line-background and window colors/opacities, window radius, edge style,
and all ten public source-override policies. Policies for attributes absent from
Plozz's cue model remain preserved rather than being presented as parsed source
data. Apple does not expose native padding, base point-size/layout rules, line
spacing, or edge color/thickness; those controls remain explicitly Plozz values.
The low-level per-field source policies are retained as compatibility data, not
exposed as a long list of switches. The separate **Subtitle file formatting**
page controls file positions, colors, and bold/italic emphasis for text captions.
Library subtitle settings also offer the profile-wide ASS/SSA override.

`Font > System Fonts` puts all eight Apple subtitle families first, separated from the
device's installed font families by a divider on TV and native sections on mobile.
Installed families come from UIKit rather than a fixed OS-specific list.
The main list retains Plozz's curated fonts; its System Fonts submenu uses normal menu
typography and a separate divider/section rather than another font preview.
Selecting a system font alone
does not enable system appearance or overwrite other style controls. Its choice
persists per profile and independently for Live TV; a named font unavailable on
another device logs a diagnostic and uses the saved Plozz fallback.

Settings exposes the same appearance controls on tvOS and iOS. Live TV inherits
the profile's library appearance by default. Enabling `Use a separate style for
Live TV` starts from the current look and saves an independent override, including
its own system-style choice. Disabling it removes that override and resumes
inheritance. This applies to IPTV and library-generated channels, including
retained multiview panes. Saved edits update active panes without retuning.

Live playback sends the selected style to both the owned overlay and the engine.
In-app native captions are extracted rather than painted by AVPlayer. PiP and
external presentation retain their native rendition handoff and
`SubtitleStyleRules`; the app overlay must not draw a second copy. System-owned
rendering supports fewer effects than the overlay.

### Caption timing and control avoidance

Plozzigen's primary embedded ASS/SSA tracks preserve their packet text, script
header and embedded font attachments for libass. By default, even with device style matching on,
the adapter composites authored layers, vector drawings, transforms and
karaoke into bitmap cues; it does not flatten animation fragments into dialogue.
**Override ASS/SSA styling** in the profile's Settings → Subtitle file formatting
uses the viewer's device or Plozz appearance instead. It is not a player control
and does not change ordinary text captions or the saved system-matching choice.
The main-thread cue bridge passes raw packet strings through without scanning or
rebuilding their contents. Only newly admitted events are split on the rasterizer
actor; replayed read-ahead snapshots must not reparse thousands of old packets
on the presentation thread. The rasterizer skips unchanged snapshot revisions,
admits only appended packets on cumulative updates, and periodically extends
its future-cue window without losing cues after a seek. Plain-style fallback
still normalizes joined packets before parsing text.
The read-ahead window is two seconds, and libass's native pruning periodically
removes expired packets without rebuilding the live track, reducing work without
lowering text resolution or modifying authored effects.
Rendering is serialized off the main actor with at most one frame in flight,
coalescing busy display ticks to one latest timestamp rather than building a
backlog. Authored animation follows the source video frame rate (24–60 fps)
rather than rendering duplicate 60 Hz display ticks for 24 fps material.
The raster task runs at user-initiated priority because its result is needed
for the current video frame, while the frame pacer still reserves time for
software video and audio work.
When a frame exceeds its budget, subtitle rendering yields more time to audio
and video instead of running continuously. Authored cue starts and ends bypass
that animation backoff so short-lived glyphs appear and expired artwork clears
at the next available display tick; seeking still draws immediately.
On the immediate overlay path, recent render latency leads the sampling clock by at most 200 ms while playback
is advancing, compensating for slow frames without pushing paused subtitles
ahead of the video. Costly, heavily layered ASS animations can still drop
subtitle frames on older hardware; the renderer reserves video/audio headroom
rather than degrading the underlying playback.
Animated ASS reads the software presentation timebase directly; native
playback converts the item's continuous clock through Aether's presentation-axis
map. Seek/wait states retain the engine's held picture time. The published status
clock is too coarse for animation and must not throttle it to roughly five fps.
On the native player, the fullscreen host can present authored ASS images on
an `AVSynchronizedLayer` tied to the current player item. The renderer seats
the current frame, then prepares up to 350 ms of upcoming artwork. Each image
replacement or clear is scheduled on the item timeline, including the user's
subtitle offset; the preparation window is not a subtitle timing adjustment.
The native scheduler drains cue starts and ends inside that window before
pacing intermediate animation samples. It skips expired backlog rather than
letting dense, frame-by-frame typesetting fall further behind the picture.
Each bitmap region keeps its layer across replacements. Its contents and geometry
step together at item timestamps rather than fading layers in and out per frame.
The same fullscreen controller owns this surface on Apple TV, iPhone and iPad.
It uses the overlay's bitmap placement, control avoidance and master opacity.
HDR with custom luminance stays on the ordinary overlay, as do secondary cues
and live auxiliary players.

Local tvOS builds can also compose the primary ASS directly into the decoded
picture before it is enqueued. Run `tools/prepare-frame-ass-engine.sh` before
generating/building; it accepts an optional local Git clone as its source.
The tvOS app build rechecks the prepared checkout against the pinned revision
and patch; a mismatch stops the build rather than packaging a different engine. Unprepared
builds keep the remote dependency and existing rendering paths.

On the ordinary ASS overlay, a rewind can leave later packets cached while the
reader is still filling the opening lyrics. New overlapping packets behind the
decode cursor reopen that part of the window without another seek. Reading
the same packet again does not restart decoding.

When resuming inside dense karaoke, the decoder can have several batches of
lyrics already due. It starts the next batch without waiting for the half-second
timer until it has caught up. Decoding stays serial and off the main thread;
future lyrics keep their normal pacing and authored timestamps.

Admission uses the same embedded tracks, registered sidecars and profile
preferences as playback. An unselected server rendition does not veto an
embedded ASS track; if the sidecar wins, it stays on the overlay.
The current envelope is seekable SDR
Matroska H.264 through 1080p30 with mono/stereo AAC, FLAC, Opus, Vorbis or MP3
on all audio tracks. With exact 2× line-art upscaling, authored regions are
composited onto the upscaler's output at the original frame timestamp. The
upscaler and its quality policy are unchanged. If it disables itself, a session
that still needs software output for ASS continues without reloading. Other upscale plans, external
output, disc/live/rendition playback and spatial audio do not opt in.
The fullscreen controller yields to the normal overlay for
custom placement or opacity, secondary tracks, controls avoidance, zoom and
nonzero timing offsets. Uncertified packet coverage is not a blank subtitle:
the overlay remains responsible for that sample. Other platforms are unchanged.
On an admitted cold resume in the first 90 seconds, the existing subtitle
read-ahead reader starts from the origin to certify overlapping events and
their clears. The adapter waits up to four seconds for coverage while completing
the load. The engine can already be playing: registration alone does not mean
that a presented frame owns the subtitle. This does not move the video playhead
or advance subtitles.

Far landings can also use a complete mkvmerge cue index for the embedded track
chosen at admission, even before the player publishes its active track. If the
track metadata extends beyond the first HTTP range, the reader fetches the
missing bytes within the same transfer budget. It checks the track header,
declared frame count, distinct block locations and cue durations; it reads the
referenced block when a duration is omitted.
Index reads use spare request slots only and skip serial or rate-limited
origins. Once the file version is known, the reader may retry one range per
index if the response headers time out. Both attempts count toward the same
byte budget and deadline. A frame is eligible only when every indexed overlap
is present in the packet store, including multiple layers with identical
timestamps. An incomplete index or
missing packet leaves the existing fallback intact.

`FrameASSArtworkTests` can exercise ordinary route and track selection on local
media by passing `PLOZZ_ASS_PLAYBACK_FILES` as a JSON array of paths accessible
to the test process. It checks that playback advances while the submitted
frames own the subtitle; it does not measure displayed subtitle timing.

Rendering uses source time minus the subtitle offset. Paused frames redraw only for changed
cue data; backward seeks rebuild the retained event set. Track changes, Off,
native presentation and teardown fence late output. The existing overlay retains
video-rect mapping, HDR brightness and control avoidance.

For oversized Matroska ASS headers, non-rendering `Comment:` entries in the
`[Events]` section are discarded before applying the 4 MiB renderer budget.
Styles, dialogue and font sections still count toward that budget.

`ASSSubtitleRendererTests` checks authored sign starts and ends at millisecond
boundaries. A deterministic test feeds the real pacer, render-lead estimator
and libass a virtual clock with 50 or 100 ms per render at 23.976 and 60 Hz.
Each completed bitmap must match the cue at its delivery time; a previous
bitmap may remain visible between completions. This models steady render
cost, not a particular device, async driver scheduling or screen composition.
Its opt-in `testLocalASSDriverBoundaryTiming` probe
(`PLOZZ_ASS_TIMING_PROBE=1`) warms the rasterizer, then measures callback delivery
for short original vector cues at simulated 23.976, 24 and 60 Hz tick cadences.
It reports every boundary and rejects missing transitions; it is not a
wall-clock latency gate. These measurements exclude video decoding, SwiftUI
overlay composition, physical display latency and cold font initialization.
Passing parser/rasterizer tests alone does not establish frame-accurate A/V sync;
small reported offsets require the affected media and a rendered comparison.
The app-hosted `NativeSubtitlePresentationTests.testLocalASSVideoBoundaryTiming`
probe (`PLOZZ_ASS_VIDEO_TIMING_PROBE=1`) uses `Fixtures/ass-sync.mkv`: an original
640x360, 24 fps black video with a green reference square and a separate white
ASS vector square, both active for the first half of seconds 2 through 9.
It logs overlay delivery against the engine clock. A screen recording must
compare the two squares' actual painted transitions separately; the callback
log is not proof of compositor timing or physical Apple TV/iPhone behavior.

Authored ASS frames keep clearly separated upper and lower artwork in separate
bitmap regions. The upper region stays fixed; only a lower region that intersects
visible controls can lift. Its clearance envelope absorbs small animated
glyph/shadow changes so the whole effect keeps moving together instead of being
re-aligned every frame. Movement must fit below the protected upper artwork and
above the controls; otherwise the original placement is retained.
Center/crossing/full-screen compositions remain one fixed authored image. This
uses the existing libass mask bounds in one render pass, never title-specific
rules or pixel scanning. Ordinary PGS/DVD bitmap avoidance is unchanged.

The pinned libass 0.17.5 source target enables ARM NEON acceleration and uses
checksum-pinned font dependencies without adding another FFmpeg or MPV. Glyph
masks blend directly into premultiplied RGBA, avoiding one CoreGraphics mask
allocation and clip per layer. On ARM64 the compositor blends eight mask pixels
at a time and skips transparent groups without touching the destination. The
scalar tail uses the same rounding; cue timestamps and pacing are unchanged.
Raster output is capped at 1080p;
render caches and retained events are bounded. Turning off source position or
colour uses the ordinary styled-text fallback, which discards vector drawing
commands rather than displaying coordinates. System-style matching also retains
the normal text renderer so explicit device caption preferences win. Embedded
fonts are session-local libass data; they are never installed into the system.
Secondary ASS and separately
downloaded ASS files retain the existing text path; native PiP uses its plain
subtitle rendition rather than promising authored ASS effects outside the app.

The full-screen startup indicator covers an absent picture only. Actual frame
readiness retires it even if a rewind occurs before the original resume position
is reached; a parked displayed frame also needs no startup cover. Seek and
buffering delays use the scrub-bar indicator, not a center overlay over video.

`NativeSubtitleCueOutput` receives complete caption presentation states from
AVFoundation, including empty states that clear the display. They are scheduled
at the supplied **item presentation time**, never callback arrival time or a
timestamp guessed from the source file. Successive states close the preceding
intervals, including overlapping lines. Changing the selected rendition replaces
the output to fence old callbacks; selecting the already active rendition keeps
its output and cue timeline intact instead of briefly clearing paused captions
and relying on the decoder to send them again. An initially selected rendition
still enables extraction, and Off always clears it.
Seeks flush its state; teardown detaches it. Replacement removes
the previous registration before adding the next: even a transient overlap can
prevent paused track switches from delivering cues on tvOS 26.2. The registration
order is covered independently of the runtime, alongside real paused HLS switching.
Track changes from an active embedded tx3g rendition first clear that selection
and yield its teardown, then replace the output and select the requested rendition.
Replacing an output while its tx3g rendition is selected can leave tvOS 27's
decoder delivering no captions. This workaround uses AVFoundation's actual
subtitle subtype, not provider codec labels. HLS changes replace the output and
switch directly; an intermediate Off can lose paused cues on tvOS 26.2.
Neither path seeks or resumes playback. Renderer ownership handoffs retain their
deselect/register/reselect order to clear the old native line.
Real embedded MP4 and paused HLS switches
cover both tvOS 26.2 and 27, including repeated Off/reselection at a paused time.
Explicit Off still clears the selection and cue timeline.
In-app drawing is suppressed at the native output, with an explicit selected-rendition handoff
for external presentation. The handoff restores the current item's last selected
rendition if AVFoundation temporarily clears it; an explicit Off or track change
discards that fallback. The Plozzigen remote-HLS bypass uses the same bridge
for tracks it identifies as natively rendered; its decoded tracks keep their
existing cue pipeline.

`VideoEngine.subtitlePresentationTime` is separate from scrub/resume time:
Plozzigen-decoded cues use the engine's source-picture clock, whereas native
presentation events retain AVFoundation's item clock. Both VOD and Live TV use
this contract, including scheduled-library wrappers.
Visible live captions have a display-link clock independent of the 250ms
transport/status monitor, so routing native events through the overlay does not
introduce a quarter-second presentation delay.

Presentation callbacks do not supply seekable subtitle history, and advance
delivery is best-effort. They therefore **do not newly advertise manual subtitle
offsets or dual native-track decoding**. Complete sidecar timelines and
Plozzigen-decoded tracks retain those controls. An existing sidecar offset
must not silently delay a native event stream. This preserves native timing
while gaining the shared visual renderer instead of offering controls that fail
after a seek.

Visible control pieces are measured separately from the full-screen scrim,
hidden Info/Cast transport rows, and parked cards. Their rectangles remain separate, so
a left-aligned Info pill does not lift a centered caption above empty space.
Only intersecting captions lift above those bounds: dialogue and dual
lanes move together, while bitmap and authored-position cues are checked at
their own positions. Ordinary track menus retain the normal title clearance
while the title fades, preventing subtitles from dropping into its empty space.
The normal transport reserves its full title-to-tabs band, including gaps between
controls: a short title must not let centered captions stay beneath the timeline.
Info/Cast and full appearance editing release that reserved clearance.
On iPhone, iPad and Mac, the visible center transport reserves only its actual
buttons, leaving the space between them and the bottom controls available.
Captions move only enough to clear intersecting controls, not automatically
above the center row. Top controls are measured separately.
A mobile caption moves only when the complete text/dual-lane block
or movable artwork fits above every obstruction; otherwise its original
position is retained, without a partial lift. TV placement is unchanged.
**Auto-Move Away from Controls** in subtitle appearance enables this adjustment by
default. Turning it off preserves the chosen text, dual-lane and movable bitmap
positions while controls are shown. It does not change font/style matching to
the device, authored fixed artwork, or the user's saved offsets. The preference
uses the existing profile style, including independent Live TV overrides, and
is available in Settings and the in-player editors on both platforms.
Hiding the controls restores normal placement; style
editing, previews, and saved position values are unchanged. The normal dialogue
percentage remains screen-relative. Captions already encoded into video pixels
cannot be repositioned.

During letterboxed HDR playback on Apple TV, ordinary bottom-of-screen dialogue
uses a fixed transparent drawing surface when the line fits below the picture.
It requests a redraw of the old and new text bounds; UIKit can expand that area.
A gap clears the old text without shaping or drawing glyphs. The renderer does
not paint black bars or redraw a held line on clock ticks.

Mobile on-demand subtitle settings include the existing subtitle-delay control
directly, rather than a separate Playback Sync menu entry. Engines that support
audio delay retain that adjustment in the same settings. Availability, ranges,
and the existing engine/overlay timing setters are unchanged. If no other
playback options remain, their empty menu trigger is hidden.

Coverage: `NativeSubtitleCueOutputTests`, `SubtitleOverlayGeometryTests`,
`SubtitleLineRenderingTests`, and the shared tvOS/iOS app-hosted
`NativeSubtitlePresentationTests` / `SubtitleControlAvoidanceHostedTests`.

### Customizing without playback

Settings > Playback > Subtitle style > Customize subtitle style opens the actual
player appearance editor beside a live preview. The Live TV style entry opens the
same page with the independent Live TV binding. TV reuses `SubtitleStylePanel`;
the player and Settings share its `panelWidth` rather than separate layout widths.
Mobile's existing forms live in `MobileSubtitleStyleEditor`, shared by Settings
and the player through `SubtitleStyleEditingContext`. There is no reduced second
set of settings or separate preference store.
Each mobile subtitle destination (file formatting, shadow/outline, background,
and dual subtitles) owns the shared native settings switch style. This keeps
enabled switches green under the Settings and player's monochrome accents
without changing neighboring pickers, sliders, navigation, or menu checkmarks.

The preview renders real `SubtitleCue` data through `SubtitleOverlayView`. On TV,
it lays out a 1920x1080 playback canvas and scales the entire result into the
16:9 preview, including glyph size, outlines, padding, and positioning. Its
background reuses the music player's liquid mesh with restrained two-color
palettes cycling through blue, pale neutral, and dark surfaces, with no theme
scrim. The page, menu, and focus colors still follow the app theme; only the
preview is theme-independent. Animation is confined to that background,
stops off-screen/inactive, and uses a static light/dark comparison for Reduce
Motion. Optional samples demonstrate authored file formatting.

All edits use the normal profile persistence path immediately. System-style
mode retains its usual ownership of font/color/effects. The second-subtitle
toggle controls a sample, not playback track selection, and preserves its style
when the sample is hidden. Selecting real tracks and adjusting synchronization
remain playback operations rather than appearance preferences.

Text size uses the shared `SubtitleStyle.fontScaleRange` and `fontScaleStep`:
20% through 400%, in 1% increments. The TV editor's existing repeat ramp advances
1, 2, 4, then at most 8 percentage points per event, resetting after an idle gap,
direction change, or row change. Mobile uses the same range and step.
Changing HDR Brightness enables HDR preview automatically. The saved brightness
is never changed merely to demonstrate an effect.

On TV, a separate compact Preview section sits below the editor. Focusing it
reveals background, file-formatting, and HDR-preview controls; moving between
those controls keeps it expanded. It collapses only after focus leaves the
section. The picture itself is non-focusable, so Left/Right stay dedicated to
adjusting editor values and Down reaches preview controls. Select on the Preview
header opens an actual full-screen canvas at playback scale; Back returns focus
to that header without losing the chosen appearance or preview options.
The full-screen Settings editor keeps Back above its stationary page title and
the large picture stationary. Only the bounded left tool pane scrolls; the
redundant Appearance heading is omitted. Expanding Preview smoothly reduces the
pane's height, using the shared Settings motion and respecting Reduce Motion.

### Genuine HDR preview

`HDR preview` plays the bundled, original `Resources/SubtitleHDRPreview.mp4`:
silent 1080p60 HEVC Main 10, BT.2020/ST 2084 (PQ), with HDR10 mastering and content
light metadata. Its slow blue ribbon carries a flowing, approximately 1000-nit white highlight,
not SDR pixels carrying an HDR label. Generate or verify it locally with
`python3 tools/generate-subtitle-hdr-preview.py [--verify-only]`; verification
checks the encoded format and decodes pixel values through the PQ EOTF.
The sixteen-second loop sweeps a luminous ribbon through dark and blue regions.
It retains useful HDR glare without filling the scene with circular white blobs.

`SubtitleHDRPreview` owns one muted AVQueuePlayer/loop and one video surface
across inline/full-screen transitions. It does not configure an audio session
or keep the screen awake. Pause retains the displayed frame; backgrounding,
disabling HDR, and leaving the page release playback. On tvOS it requests the
asset's AVFoundation display criteria only for an unowned window and clears only
its own request. Another player's display ownership or load failure is surfaced,
not overwritten or disguised as a working HDR scene.

The UI's **HDR10 test scene** label describes the content, not a measured HDMI
signal. tvOS honors display criteria only when system settings permit it. Actual
HDR output requires an HDR-capable display and Match Dynamic Range or an HDR
system video format; otherwise AVPlayer can tone-map the scene. Neither source
metadata nor EDR headroom is treated as proof of HDMI HDR output.

## Mobile streaming quality

iPhone/iPad movie and episode playback opts into `StreamingQualityProviding`.
The shared `PlaybackSettings.streaming` value is profile-scoped: local network
and remote Wi-Fi/Ethernet default to Maximum; cellular defaults to 720p / 2 Mbps.
The mobile shell waits for the first network-path result before starting managed
playback. Cellular and unclassified paths use the cellular policy; Wi-Fi and
Ethernet retain their local/remote classification even when marked expensive.
Connection changes reapply the relevant saved default. The player Quality sheet
changes only the current video's rendition, not the saved preferences.
When Force transcoding was selected, a failed converted stream or an explicit
conversion refusal adds a hint to turn it off in Streaming quality. The actual
error remains visible. Original/offline playback and unrelated preparation
failures do not show the hint, nor does automatic compatibility recovery alone.
The hint does not change settings or assert that forcing conversion caused the failure.
Each picker also offers Custom: an independent resolution ceiling and integer
total bitrate in Kbps. Plex/Jellyfin/Emby support 240p–2160p and reserve 128 Kbps
for audio. Silo's native API supports 480p/720p/1080p/4K and H.264 conversion;
its stereo AAC budget is 192 Kbps. A 1080p / 2,000 Kbps selection therefore
leaves 1,872 Kbps for video on the former adapters and 1,808 Kbps on Silo.
Unsupported Silo choices are disabled, and an unsupported saved limit is
reported instead of silently becoming Maximum. See ProviderSilo's README for
native recipe validation and server limits.
Custom edits are drafts until Apply, and Cancel leaves the previous choice intact.
Presets retain their legacy serialized names; custom values persist their own
dimensions/budget per profile and network category. Invalid custom values remain
explicitly invalid and are rejected before provider I/O, never treated as Maximum.
The same value travels through codec retries, seeks, and version changes.

The transport keeps subtitles directly accessible and groups quality, version,
audio, speed, and sync in one playback-options menu. The existing Info card owns
media details, restart/episode actions, and Playback Info (diagnostics); there is
no duplicate Now Playing sheet. Audio controls appear only for alternate tracks
or Dialog Enhance, on both mobile and tvOS. Info keeps its existing technical
badges without a redundant audio/source-audio text row beneath them.
The shared Info card owns both its dark color scheme and dark badge palette:
the native player host can inherit a Light browsing palette even though the
playback surface remains dark. This local pairing keeps badges readable on TV
and mobile without overriding the profile's Light, Dark, Black, or System theme
on browsing surfaces, or changing reduced-effects/accessibility preferences.
Provider-generated format/default labels use the shared friendly codec naming;
the current selection is a checkmark, not the container's Default suffix. Subtitles remain
one separate button, without a duplicate menu entry. A native button snapshots
the menu on opening; playback-clock updates never replace its presented rows.
Its presentation lifecycle suspends control auto-hide until dismissal, including
time spent in the audio submenu. Audio labels share the localized track-label
builder with the SwiftUI controls. Version choices
stay on the active account, reuse detail-page edition/file routing, and carry the
current position, pause intent, speed, quality, and matching tracks to the new
player. The per-profile version preference also applies to later playback.
On Apple TV, Up reaches the transport controls; the stacked-rectangles Version
button appears when the active server offers multiple files or editions.
Its panel focuses and checks the playing version. Selection uses the same
account/file routing and playback continuation as mobile, swapping players
inside the existing cover. An explicit choice never silently fails over to
another source. Resolved file lists refresh the playing source without
discarding other editions in a combined title.
Pre-play, detail, context-menu and in-player version pickers share
`MediaVersion.PickerPresentation` and `CoreUI.MediaVersionChoiceButton`.
Edition/quality/size and release text precede the compact wrapping badge footer,
including video format, audio format and reported audio languages. Bitrate and
runtime remain text when supplied. These describe the source file, not the
engine's negotiated output; missing facts are not guessed. A reported English
track does not establish that the file is English-only.
Every native startup resume waits for readiness and verifies both seek completion
and the actual landing. A rejected seek fails before playback starts at zero,
allowing the existing alternate-engine fallback to keep the requested position
instead of waiting for the first-frame watchdog and adopting the wrong clock.
A paused handoff clears loading only when the engine has a displayable frame at
the resumed position; it does not force playback merely to advance the clock.
tvOS episode handoffs use the same range preparation for automatic advance, Next,
Previous, and episode-picker selections. A matching in-flight/ready prefetch is
reused; other selections from Plozzigen HDR playback resolve and probe before
the outgoing engine stops. Silo is excluded from both speculative prefetch and
pre-teardown HDR preparation: its inactive sessions can end before a signed
URL expires. The incoming player negotiates a fresh session at playback time.
Matching known display classes, including SDR, retain Aether's display
criteria; unknown ranges or native-engine transitions still reset normally.
Cancelled handoffs release unadopted sessions and clear retained display criteria.
The source-range decision does not establish HDMI output; physical-TV verification
must check both initial Dolby Vision and forward/backward episode transitions.
Mobile retains its existing handoff path without adding a network probe to
offline playback; it does not drive the tvOS HDMI display-mode switch.
For a server conversion, Info's existing badge row describes the active rendition
and is labelled Transcoded alongside the badges: exact encoded dimensions, video codec, known range,
and actual audio format/channels. No original-file badges are substituted while
the stream is unknown. Quality shows the selected limit separately from Current
stream. Diagnostics likewise separates CURRENT VIDEO/AUDIO from ORIGINAL FILE;
declared stream bitrate and network throughput have distinct rows.
The shared diagnostics sampler reads enabled AVPlayer tracks and their format
descriptions even when diagnostics is closed, with system metrics disabled in
that lightweight mode. Only changed stream facts update Info/Quality. Reads are
fenced to the item and sampling generation; retries and version changes clear
the prior snapshot. PQ establishes HDR10, not HDR10+; missing color metadata
does not establish SDR, and AAC stereo never inherits the source's surround or
Atmos flags. These are media facts, not a claim about display/HDMI output.
Loading shows no temporary Quality button; recovery lives with the central error,
not beside Close. Multiple-version failures expose Version and Quality together.

Preparation follows real negotiation, stream opening, and first-video stages.
Its loading UI contains only a spinner, short status (such as "Transcoding…"),
and selected quality for a bounded quality preset. Maximum uses the original
loading indicator rather than the streaming-quality status panel.
The mobile full-screen player holds the shared hero trailer paused for its whole
presentation, including loading, errors, and version changes. Late trailer
resolution, readiness callbacks, and background scrolling cannot restart it.
The hold is released only after the outgoing player's media I/O has stopped;
other playback owners and surface pause intent still take precedence.
Live conversion buffers segments as the viewer watches; there is no invented
whole-title transcode percentage or claim that a timeout means HEVC is disabled.
Server decision codes, HTTP failures, native player errors, and startup timeouts
remain distinct. Only allowlisted error domains and numeric codes enter the UI
and playback journal; raw server messages and authenticated URLs do not.
Transport failures and explicit authorization errors are not treated as codec incompatibility.
If a remote Plex original movie or episode file returns HTTP 500 before its first
frame, the player can ask the same server for one authorized HLS rendition of
the selected version, without changing the saved quality. This does not retry
access denials, rate limits, or a failed server rendition.
Ordinary original-quality playback retains the same structured failure evidence
as quality-limited playback on both platforms. Plozzigen uses the pinned engine's
typed `errorInfo`, never message parsing. Confirmed expired/missing streams, rate
limits, certificate failures, and exhausted device storage do not trigger engine
swaps or server conversion. A native `URL -1008` without an HTTP error, provider
refusal, stronger typed engine failure, or underlying transport/file-system failure
is not confirmation that media is missing. It retains its unavailable diagnostic
while allowing the existing bounded compatibility recovery, including after an
alternate-engine attempt; the once-only engine, transcode, and codec limits remain
unchanged. Retry negotiates again while retaining the selected file,
quality, playback position, and account. Full-screen TV/mobile and Live TV
interruptions use CoreUI's shared `PlaybackFailureView`: a short factual summary,
Details, Retry and Back/Close actions. Quality and version controls remain in the
regular player, not on the error screen; no recovery action promises success.
Failure reports are captured before engine teardown and cleared for a new attempt.
The private diagnostic attachment retains the provider, actual failure stage, engine, typed engine reason,
bounded underlying error chain, HTTP status and known provider rejection codes.
Readiness timeouts are not network timeouts, and HTTP 410 alone is not proof of
idle-session expiry. Unknown causes stay unknown. Raw descriptions, URLs and
credentials never enter a shareable report. Live TV retains its existing report
format; retry exhaustion does not overwrite the original failure with advice.
Plex bounded streams first validate the server's universal-transcoder decision
with the same session and settings as the start request. HEVC uses fragmented
MP4 HLS. Decision parsing reads only status codes and the output format; it must
not decode unrelated library-item fields, whose wire types can differ here.
Automatic recovery uses the observed/negotiated codec: a failed H.264
conversion can request HEVC on a capable device; HEVC can fall back to H.264.
There is one compatibility retry, not a loop through the same codec.
Ordinary movie/episode playback, including TV callers without a quality selection,
uses that same retry when a supported provider supplies server HLS and the stream
fails compatibility checks or reaches the app's startup deadline without a
stronger transport/refusal error. Initial negotiation stays unchanged. Only
recovery enters managed conversion at Original quality, preserving the account,
selected file, position, tracks, pause and speed. It stops the outgoing session
before requesting a forced replacement; it never fetches an original file to
bypass the server's conversion decision. Conversion can change HDR and audio.
An unknown delivered codec gets the existing H.264 recovery, not an assumption
that the original file's HEVC badge describes the failed rendition.
The Plex H.264 fallback requests fragmented MP4 HLS at the unchanged budget.
Confirmed missing or ended resources require a fresh user retry, not a codec change; retry
never falls back to the uncapped original. Decision status and numeric codes are retained without
copying raw server descriptions into the player.

On iPhone/iPad diagnostics use a separate large, scrollable sheet, with stacked
label/value rows and adaptive columns in wide layouts. Failure details scroll
with the metrics. It shares the existing sampler and formatting with the
unchanged tvOS HUD. Original-file video/audio facts remain labelled as source
facts when the delivered stream is transcoded.

Plex, Jellyfin, and Emby adapters negotiate each request independently. Original
files can direct-play only when their known bitrate and dimensions fit all
selected bounds; unknown facts require conversion. Server HLS requests constrain
video plus a 128 Kbps audio budget and maximum dimensions. These are encoder
targets, not a metered-byte guarantee: variable bitrate, buffering, protocol
overhead, and artwork mean hourly estimates are approximate.

Automatic offers both HEVC and H.264 to the server. Prefer HEVC makes an HEVC-only
conversion request first on capable devices; a refused codec/decision or failed
rendition can retry H.264 once at the same quality. An HEVC-only request rejected
as an invalid/unsupported request (HTTP 400/415/422) gets that same bounded retry.
Plex also gets one H.264-only retry if its decision endpoint returns HTTP 400
for Automatic's combined codec offer, but not if Automatic already offered only H.264.
Authentication, permission, rate-limit, network and HTTP 5xx failures do not.
The selected preference is retained during fallback; the player's quality sheet
shows the observed stream codec when available, never the original file's codec
or the requested preference as proof of output. Direct play remains preferred
when the original fits the limit; the codec preference does not force conversion.
HEVC output
depends on server version, encoder support, permissions, and configuration;
Jellyfin/Emby mobile profiles explicitly advertise 10-bit HEVC capability and
8-bit H.264. Their rendition requests carry those limits through to the encoder;
10-bit sources requested as HEVC also select Main 10. A profile name alone is
not proof of 10-bit output, and these requests do not claim HDR is preserved or
that the server performed tone mapping.
Plex hardware transcoding generally requires Plex Pass. Force transcoding is
an advanced option, not a server hardware-encoder selector. Transcoding may
change HDR/audio formats. A failed bounded rendition never retries the original
file or an on-device remux; errors leave the Quality control available.
For bounded Jellyfin/Emby conversion, only bitmap subtitles request server burn-in.
Text tracks remain available through the existing subtitle overlay; a stale
server-generated `SubtitleMethod=Encode` is replaced by explicit `External`
delivery for text/off renditions. Both singular and Emby's plural track selectors
are disabled, and manifest-subtitle requests are removed from that video URL.
Omitting the delivery method alone can still trigger Emby's default burn-in.
An ordinary server fallback can instead return ASS already burned into the video.
The final rendition's explicit `Encode` method and subtitle index are carried in
`PlaybackRequest.burnedInSubtitleTrackID`. That primary remains selected in the
menu but owns no client overlay or native legible track, avoiding duplicate text
and ASS drawing commands. Off or another primary rebuilds the server rendition
at the current position, preserving pause, speed, version, audio, and secondary
selection. Burn-in cannot be moved or restyled by the client; timing controls stay
disabled. Rewriting to an offline original clears this rendition-only fact.
The in-player Style entry is hidden for a burned-in primary unless an editable
second track is selected. tvOS still exposes Dual Subtitles directly so a second
track can be enabled; mobile retains its Second Track section. Global appearance
settings and styling for locally rendered ASS remain available.
An engine load that returns after a terminal startup failure cannot publish ready.
Managed native resume waits for actual item readiness rather than seeking an
unknown HLS item after five seconds. The existing startup watchdog bounds that
wait; cancellation releases the exact old item's pending seek immediately.
Same-item user seeks replace the pending resume target without failing the load,
and stale seek completions cannot finish a newer target. A failed/cancelled load
cannot report playback started while its failure callback is still queued.
Terminal managed-stream failures stop the decoder so audio cannot continue
behind the error screen and immediately release the owned server rendition.
An AVFoundation media-services reset (`-11819`) rebuilds the same engine once,
without changing codecs, renegotiating the source, or releasing its server
rendition. Recovery keeps the actual playhead (or pending seek), pause, speed and
track choices. Stop, a newer load, duplicate callbacks and a second reset cannot
resurrect or repeatedly rebuild playback. Until the replacement presents video,
another failure is terminal rather than a codec/transcode cascade; a recovered
session retains its normal compatibility handling. Audio-session setup failures retain
their OSStatus domain/code and the specific audio-session error message.
Native media-selection reads run off the UI actor with two reader lanes per
library and a half-second waiter deadline. Timeout is not an empty selection,
and blocked native workers keep their lane until they actually return.
Retry/dismiss joins that same cleanup instead of issuing duplicate stop requests.
Retry copy names the codec requested, not an encoder we cannot prove ran; the
negotiated codec is shown separately and all attempts are journaled.
For managed conversion, native playback inspects an HLS master once and opens
its exact media playlist when there is only one self-contained rendition on the
same origin. This avoids master codec/range declarations rejecting otherwise
decodable samples. It does not rewrite color metadata, change the conversion
parameters, select another version, or restart the server session. Adaptive
masters, external audio/subtitle renditions, session keys, and variable-based
URIs retain their original manifest. Inspection has a five-second deadline,
same-origin-only redirects, cancellation/load fencing, and secret-safe logging.
Original playback, TV callers without mobile streaming options, and Live TV
retain their existing path.
Tone-mapping advice requires the returned stream's actual H.264 codec and PQ/HLG
transfer metadata, combined with a decoder-format failure. Neither the original
file's HDR badge nor a numeric error alone establishes this condition. Emby advice
notes the documented Premiere requirement for HDR tone mapping; it does not
claim to have read the server's license or global settings. Compatible HEVC HDR,
properly tone-mapped H.264, and transport failures retain their own handling.
If the decoder rejects an HDR conversion before publishing its format, the
message offers conditional tone-mapping advice, not a claim that it is disabled.
An SDR alternative is offered only when a known SDR file exists on the current
account, and switching always requires selection. Original quality requires
confirmation that it removes the data limit. Neither happens automatically.
The existing transient-status component shows "Playing in SDR" once playback
starts, for an explicitly chosen SDR alternative or a confirmed HDR-to-SDR
server conversion; unknown output format and failed/loading streams never toast.

Rendition changes stop old media I/O, retain the chosen source/version, current
position and pause intent, reapply track selections, and retire the old server
session. Prefetched episodes must match the current quality policy before
adoption. A downloaded local file bypasses this policy. Plain network shares
do not implement the conversion protocol and have no player quality control.
Existing Apple TV callers and Live TV never opt in.
Real-server playback automation is documented in
[`docs/provider-playback-tests.md`](../../docs/provider-playback-tests.md).
Its synthetic harness checks and real-server results are separate; neither a
missing provider/configuration nor a skipped XCTest is a successful live run.

`CoreModels.VideoPlaylistPlaybackContext` owns the sparse, account-scoped
playlist and shared page loads. FeaturePlayback re-exports the type for
existing clients. The native Mac shell uses it without linking the UIKit player.

The player's Playlist tab uses standalone, full-height media cards spaced like
Cast. Episodes uses one continuous row across seasons in an Info-style panel,
without season tabs or a width-limited season rail. Each numbered episode shows
its season/episode code at the bottom leading edge of the rounded still, over the
shared artwork scrim rather than a capsule. Only the current season loads on
entry; adjacent seasons load as browsing reaches the row's edges. Empty seasons
are skipped, and a failed adjacent load exposes a retry at that edge. Adjacent
loads belong to the row and follow visible edges, not the lifecycle of lazy
cards; once started they finish even if that edge scrolls offscreen. Cancelling
a view task drains the request without showing an error. A replacement
panel joins that request and restarts it if cancelled, rather than leaving a
loading skeleton with no work running. Transport cancellation on a still-active
panel exposes Retry like other request failures. Initial and adjacent loads
coalesce independently, and player teardown cancels all of them. Switching the
retained sequence panel from Playlist to Episodes starts its load without
requiring the view to remount. On tvOS, a reusable native
collection owns directional focus and realizes cells throughout held Left/Right
input. Stable episode IDs and layout offset adjustments preserve the focused cell
and its exact viewport position when earlier seasons or retry rows arrive,
including during native focus transitions and in RTL. Native scroll targets use
complete card slots constrained to fully reveal the focused cell. A scrollable row
opens on whole cards plus a quarter of the next still; the end reveals the final
card fully. Entry targets the current/last-focused episode. Loading uses the same
artwork dimensions and spacing, including
right-to-left layout. Episode spacing uses the standard column gap without adding
panel padding between cards (28pt between tvOS slots, 52pt between resting stills).
Mobile SwiftUI
rows defer leading insertions until scrolling settles.
tvOS resets artwork content when the row changes enabled state and when focus
leaves the collection for a tab, without replacing cells or their viewport.
The empty content configuration must complete a layout pass before reinstalling;
otherwise UIKit keeps the old content view and its ancestor-focus projection.
Horizontal episode moves retain their artwork views. Disabled cells immediately clear their
native focus projection, caption offset and marquee, even before UIKit finishes
moving focus out of the closing drawer. Episode activation does not leave a
persistent collection selection. Episode browsing auto-hides after 15 seconds
without navigation; each focus move restarts that window. Other cards retain
their existing timeout.
The playback focus surface and controls hosts are siblings under a nonfocusable
root. TVUIKit also projects artwork when an ancestor is focused, so returning
focus to a parent containing the drawer would highlight every parked episode,
regardless of the cells' own focus state. Up from every bottom tab, including
Episodes and Playlist, uses the same seek-surface exit as Info and Cast. Back
exits every bottom card through the same drawer-close and playback-focus handoff.
Initial loading
uses nonfocusable artwork/caption skeletons with the loaded cards' dimensions,
not a spinner or visible loading message. TVUIKit projects only the artwork;
captions stay outside that projection and neighboring tiles keep their layout. Episode titles occupy one line,
giving the reclaimed height to larger 16:9 stills, with matching top and bottom
insets. Long tvOS titles use the same native marquee as Home posters: only the
focused title scrolls, it resets on blur/reuse, and Reduce Motion disables it.
Focused episode captions move down by half the Home caption travel (8 points at
standard metrics) without changing the row layout.
Overflowing native captions fade at both edges, with inset resting endpoints
that keep the beginning and end readable. These episode insets are explicit;
ordinary poster captions retain their edge-aligned resting position and
directional overflow fade.
Touch layouts truncate long titles. The shared scrim and episode
text are rendered into that image at display scale so TVUIKit retains them on
focus; this work is cached across focus changes. Panel glass is a separate
background, not a compositor around the native row, so it cannot hide the
focused artwork. The panel clips scrolling content and focus projection at its
rounded boundary.
Portrait layouts use vertical episode rows. Playlist entries retain server
order and load only as they become visible.

The episode browser resolves the playing episode through its owning provider
before loading parents: a retargeted opening card can still carry another
server's series and season IDs. The resolved identity must match the playing
episode; missing or failed server metadata remains a retryable error.
Both player layouts use `EpisodeArtworkSource`, matching the detail row's
server/online preference, episode-specific fallback and prepared-image identity.
Requests are isolated by episode, account, spoiler mode and artwork policy,
even when several episodes share the same library fallback image.
The active player's profile-scoped spoiler settings mask unwatched titles
before captions or accessibility see them. Placeholder mode never loads the
hidden episode still; blur mode blurs only the artwork, not its numbered badge.

## Siri Remote input

On Apple TV, paused video stops advertising Pause to Now Playing while Play
and Toggle remain available when playback is allowed. A zero playback rate
during buffering or seeking is not a viewer pause. Some TVs still send Pause
for both button presses. A second remote Pause resumes a viewer-paused video
only when it is ready in the foreground, outside seeks, scrubbing and panels.
Explicit Pause shortcuts remain idempotent.

If tvOS delivers neither Play nor a UIKit press, the focused video player can
resume a viewer pause from the Siri Remote's GameController button X. The
player ignores this fallback during scrubbing and in panels, and counts
overlapping deliveries from all three routes as one press.

`ScrubGestureInterpreter` routes upward and downward swipes through the same
actions as the corresponding directional presses: Up reaches the track controls
(or a pending Skip/Up Next affordance), and Down opens Info. A new scrub
during playback always requires 90 points of
horizontal travel, at least 1.5 times the vertical travel, and 50 ms from first
contact. If the swipe crosses early, it must travel another 18 points beyond the furthest early sample in that
direction. Waiting alone never starts a seek. The first preview includes all
movement beyond the original 18-point dead zone.
An interrupted horizontal pan discards its preview. On the first swipe from
playing, lifting within 18 horizontal points of the origin also cancels. A
flick ending before 100 ms must still meet the entry distance and direction
in the original direction. This is a check at lift, not a wait: slowing down
to place the playhead commits immediately outside the origin zone.
Paused scrubs and follow-up flicks start at 18 points and skip these lift filters.
This applies to on-demand and live timelines. Opening Info on the on-demand
surface requires 90 points down and at least 1.5 times as
much vertical as horizontal travel, even while paused. Up
still requires 54 points of vertical-dominant travel. Directional clicks are
unchanged. A right swipe's first delivered sample can still lean
downward, and locking there opened Info and let the rest of the swipe move focus to Cast.

First-generation touchpad edge clicks arrive as UIKit **Select** presses, not
Left/Right. `RemoteTouchInput` reads the old remote's absolute GameController
position while leaving UIKit in charge of input and menu focus. The tvOS app
declares both remote profiles and separate micro gamepads in `project.yml`;
newer directional remotes keep their native press behavior.

Video starts with the transport hidden, including in single-channel Live TV.
Loading and buffering do not reveal it. The device's **Auto-hide delay**
applies on resume and, if enabled, on pause.
Zero hides immediately when eligible. Opening or using the controls gives
the viewer at least four seconds after the last interaction, or the configured
delay if longer. On Apple TV, a nonzero delay allows up to one second of grace
after a load starts presenting. Info and Episodes keep their reading time.
Multiview uses its own timer.

When the transport auto-hides, the player absorbs one Back press in the
next half-second so a press meant to hide the controls doesn't exit playback.
Pressing Back again exits normally; manually hiding the controls does not
start the guard.

On-demand tvOS playback distinguishes short directional clicks from a 0.4-second
hold. Short clicks use the profile's jump intervals. **Playback → Seeking → Jump
without showing controls** is on by default. With controls hidden, a jump shows
only the regular player timeline and its usual jump indicator. Both start
fading 0.55 seconds after the last jump. The title, track
buttons, and tabs stay hidden throughout the fade in and out. Turning the setting
off reveals the full controls on a jump. Visible controls, scrubbing, and Skip Intro
are unchanged. Holding Left/Right (or a first-generation touchpad edge) starts
continuous preview scanning. Releasing
does not stop it. Further same-direction clicks increase the scan level through
8, 24, 48, 96, 192, 384, 768 and 1536 content-seconds per second. Opposite clicks
reduce the level, then reverse at level 1 without discarding the preview position.
The timeline shows a directional circle beside the timestamp, with levels 2–8
outside it; rewind feedback sits on the left and forward feedback on the right.

Scanning moves only the existing scrub timeline and thumbnail preview, not the
engine's playback rate or seek queue. Select commits once and preserves the
pre-scrub play/pause intent; Play/Pause commits and resumes. Back cancels without
seeking. At either endpoint the preview stops and waits for confirmation or a
direction change. A deliberate horizontal swipe takes over from scanning using
the normal swipe-commit behavior. Cancelled holds, app inactivity, focus handoff,
and player teardown stop the scan task. Live TV and mobile gestures are unchanged.

`RemoteClickInterpreter` resolves left/right edges to the configured skip
intervals and keeps center clicks as Select. UIKit press timestamps use uptime,
while GameController snapshots use Unix time, so event matching converts clocks
before rejecting stale samples. Do not require `buttonA.isPressed`: rapid clicks
can already be released when UIKit delivers their press.

A clicked touch cannot also pan into a menu or scrub when the finger lifts.
Suppression lasts for that contact only; the next touch can swipe immediately.
These rules are covered by `RemoteClickInterpreterTests` and
`ScrubGestureInterpreterTests`.

Scrub movement is consumed at pan begin, change, and normal lift. UIKit can
coalesce a short swipe into begin/end without a changed event, especially at a
content-matched 24 Hz. The axis threshold excludes only its fixed dead-zone
distance, never the entire first delivered translation. A follow-up pan suspends
the pending flick commit immediately; a tiny follow-up that never locks an axis
reschedules that commit on lift rather than leaving playback in preview mode.
`PlayerScrubInputTests` exercises these UIKit callback phases, including movement
while an earlier engine seek remains pending. Display cadence and backend seek
latency are measured separately; changing the HDMI refresh mode is not this fix.

Per-sample time-label reads live in `PlayerTimelineTimes`, not in the full
controls body, so moving the timeline does not rebuild unrelated menus and
controls. Preserve the existing reveal/fade, playhead, and thumbnail animations
when optimizing this path; removing visual polish is not a performance fix.

`PlayerScrubTrackSurface` uses a light 22%-white translucent performance fill
shared by TV, touch, and live timelines. On tvOS, explicitly reducing transparency
uses the corresponding opaque gray for both the track and controls. This is a flat,
non-adaptive tint with no blur or refraction. Other performance-mode panels keep
their existing dark surfaces; timeline-specific lightening does not change the
global fallback material. Buffered and played fills still layer above the track.
Liquid Glass has a 10%-white capsule behind the glass itself to keep a nearly
transparent unbuffered track visible. This backing is part of the track surface
inside the skip-marker mask, not a background behind its gaps. The flat
performance fill remains 22% white.

The TV and touch seek bars share `PlayerSkipMarkerTrack`: solid, rounded
sections separated at the start and end of each available skippable range.
There are no internal cutouts, patterns, or user-selectable marker styles.
The base 4pt gaps are centered on the original time boundaries. Each half-gap is
capped at a quarter of either neighboring section's width so a tiny range is
not consumed or enlarged. Outer timeline ends remain unchanged.
Only the two outer ends retain full rounding. Internal cuts have vertical sides
with small 3pt corner curves, constrained by either neighboring section's width.
The same small internal radius applies at rest,
during scrubbing, and when TV focus expands the bar from 12pt to 20pt.
Live programme tracks use the same geometry.
TV and touch skip-marker timelines both require 20pt of solid section width
between retained cuts. First, skip windows too narrow to display are omitted
from the visual layout. Spacing is then measured again between the remaining
boundaries, so a short nearby window cannot erase a long credits section.
Both cuts around any still-undersized unmarked interval are omitted together;
cuts too close to the timeline ends are also hidden. Crowded endings avoid
slivers; readable cuts keep their exact timestamps. This threshold is
fixed while focus or touch expands the bar, and does not depend on progress.
Only the visual cuts are suppressed: stored ranges, skip buttons, post-credits
gaps, and autoplay decisions are unchanged. Live programme boundaries retain
their separate layout policy.
The mask applies to the base, buffered, and played fills and glass backing
together, never the white playhead. Each section retains the bar's exact
material and opacity; only its rounded ends and full-height gaps reveal the
picture. Overlapping/touching ranges merge before masking, so duplicated
metadata does not create extra boundaries inside one contiguous skip range.
Ranges are clamped to a finite positive duration; malformed timing is logged and
ignored. No marker changes focus, gestures, skip modes, or the existing buttons.
The display uses already-loaded server/community metadata, without additional
fetches or a separate clock observer; dismissed skip buttons do not erase the
timeline annotation. Live programme progress is not a VOD skip-marker timeline.

Debug tvOS builds can open `PlayerSkipMarkerPreview` with the explicit
`PLOZZ_SKIP_MARKER_PREVIEW=1` process environment. It shows only two real
`ScrubBar` rows: Liquid Glass and the translucent flat performance fill, both
using the production segmented markers. No alternative pattern/style selector
is retained. Remote controls change example playhead/buffer positions,
normal/focused bar heights, and picture brightness. Section boundaries are
static, independent of playback position. The mask adds no blur, refraction,
timer, or separately colored overlay.
Menu/Done returns to the normal app. The preview uses isolated local models,
and never saves profile preferences. A scenario control cycles through a
60-minute episode with a 30-second intro, a 24-minute episode with a 90-second
intro, a three-hour movie with two-minute credits, a 90-minute recording with
four ad breaks, and a 45-minute episode with an eight-second recap. Marker
widths always use the exact duration ratio, without a minimum-width enlargement.
Example playhead/buffer positions do not seek the separate background video.

The Info card's artwork is a focus-independent child view. Moving between
actions or revealing/parking the card must not reconstruct its image loader
or synchronously reload artwork policy. URL/geometry changes still update it,
and metadata-provider policy notifications invalidate the child explicitly.
The horizontal Cast row realizes only nearby faces on its first visit instead
of constructing all twenty glass cards. Its fixed-height lazy row remains
mounted underneath person details, preserving the scroll offset and native
return-focus target after a deep drill; no artwork prewarming is required.
Cast and Chapters track horizontal focus inside the open row, without rebuilding
the tab bar for every move. Info actions read their own focus and expand without
animating their width on legacy TVs. The subtitle track menu realizes rows lazily
when it opens at the top, but mounts a deeper selection before handing it focus.
System-caption font resolution belongs to the font editor, not track-list focus.
Panel glass is rendered on a separate background layer, not around the changing
content subtree. The independent TV controls, Skip and Up Next hosts receive the
shell's hardware tier and effective Reduce Transparency setting. On Apple TV HD and first-generation
Apple TV 4K, the player uses flat surfaces, shadow-free media cards and a shorter
Info reveal. Resting tabs, panels, media cards and buttons share the unbuffered
timeline's fill, with limited video bleed on bright frames.
Reduce Transparency takes precedence. Other supported devices retain native glass;
source format and bitrate do not select the material. TV media cards keep the focus
ring and lift without a second shadow over the glass. The Cast row sizes its
visible cells from the first layout rather than waiting for the detail mask's measurements.

tvOS transport badges use CoreUI's `PlayerControlButton`. Live TV multiview
actions retain visible title-and-icon labels with the same `playerGlassButton`
modifier, including native menus without replacing their behavior. Transport
icons keep accessible titles. Do not set a blanket foreground on their containing screen:
native glass owns label contrast, focus and material when available.

The real app enters the synthetic comparison through its normal profile route;
Settings exposes **Player marker examples** only in Debug builds after Developer
Mode is unlocked, never in ordinary Settings or a Kids Profile. Notification
requests recheck the developer gate; turning Developer Mode off closes the
preview. Release builds have no entry point. Explicit Debug-only launch flags
remain available to the test harness. Library footage additionally requires the complete profile/Plex
authorization gates. `MarkerPreviewLibrarySource` selects an episode from an enabled library
on an active source; mapped Plex Home users require their resolved server
identity. It rechecks profile, credentials, and library visibility across each
request, releasing stale preparations. The existing Plozzigen engine plays
the library video muted with display matching suppressed, without normal
player progress, watched-state, or scrobble reporting. Closing, changing the
profile, hiding the video, or leaving the foreground stops it and drains its
owned transport/session. Startup is bounded and failures expose Retry.
No clip is generated, downloaded to the repository, or uploaded elsewhere.
Standalone test fixtures use the static picture and make no media requests.

Velocity smoothing uses elapsed touch-event time rather than a fixed weight per
callback, preserving the same response at 24 Hz and 60 Hz without changing
Match Content settings.

For live input diagnostics, launch with `SCRUB_DIAG=1` and capture stdout.
`PLZSCRUB remote-` lines include touch boundaries, press types, sampled positions,
resolved click actions, pan decisions, and focus transitions. The probe is
disabled by default and logs no media URLs or credentials.

## Transport layout — read before moving anything in `PlayerControls`

The controls look like a simple stack, but four rules hold it together. Each was
paid for with a real regression; breaking one produces a symptom that looks like it
comes from somewhere else entirely.

**1. Measure the box your view is actually laid out in.** A `GeometryReader` in the
controls layer's `.background` reports a DIFFERENT box (960 tall, ending at y=1020)
from the one the `ZStack`'s children receive (ending at y=1080). Positioning a child
using the background's numbers puts it exactly one safe-area inset (60pt) out of
place. `ControlsBottomKey` is therefore measured by a **sibling probe inside the
ZStack**, so both edges of the arithmetic come from one geometry. If you re-anchor
the menus, keep measuring from a view in the same layout box — and verify the
rendered frame rather than reasoning about it, because these boxes do not differ in
any way you can see.

**2. The bottom cluster is a fixed stage moved by ONE transform.** The card's
layout slot is permanent; its contents mount on the first opening and stay mounted
when parked. "Closed" is the whole cluster translated down so the card clears the
screen (`infoCardLift`). The first card must follow the slot's *in-flight* position,
not appear immediately at its final position while the tab row passes through it.
Verify the first Down from hidden controls after opening a video, a second Down
in the same session, and the first Down after closing and reopening the player.
The consequence: **any change to the cluster's height or margins moves the card**, and
because it parks flush against the screen edge, a stray few points shows up as the
card peeking into view. If the card peeks, something changed the cluster's layout —
don't look at the card.

**3. `bottomMargin`, `infoCardGap` and `infoCardCatchUp` are one equation.** Parking
the cluster puts the card's top at `bottomMargin − infoCardGap` above the screen edge,
so a gap tighter than the margin would leave the card showing; `infoCardCatchUp` makes
up the difference by letting the card travel that much further. Change one, recheck
all three. Padding *below* or *inside* the card cancels out and is free.

**4. One animation modifier at cluster level.** `.animation(value:)` retimes ANY
change in flight, however unrelated the value it watches. A `titleVisible` fade sitting
at cluster level grabbed the reveal a frame in and handed a 0.42s spring to a 0.28s
curve — visible as a lurch. Every other fade is scoped to the view it belongs to.

Focus has its own rule, from the same family as the tvOS note in
`AGENTS.local.md`: **gate what is focusable; never chase focus after it lands.** The
engine does not defer to a `@FocusState` value already in place, so the Info tab is
kept out of the focus order unless its card is open, and an entry narrows the order to
the single control the pressed direction targets.

## Live channel transport

Guide replay uses the selected programme's finite IPTV resource, not the live
channel or its local rewind buffer. It starts at zero, uses the decoder's elapsed
time and duration, and returns to the guide at natural EOF without recording
library watch history or retrying the broadcast. Opening an archive preserves
its request headers. The decoder must confirm seeking is available before replay
offers scrubbing or skipping; a forward-only recording can still show its
duration and elapsed time. When an HTTP recording ignores a small byte range,
the decoder reads recognized MP4 or transport-stream data sequentially, using the
finite interval actually requested from the provider (not the full scheduled
slot). Seekable recordings and HLS keep their own timelines. The player never
shifts the provider's archive URL to emulate seeking.

`LiveChannelTransport.swift` is the expanded live player's chrome, assembled from
the VOD transport's parts rather than drawn separately: the title block and
track controls (Subtitles · Audio · More, with Zoom and Multiview under More).
The separate Jump to live action precedes them when time-shifted. The player uses
`PlayerScrubTrackSurface` for the timeline, `PlayerTabButtonStyle`
tabs, the shared `PlayerOptionsPanel` for track/style menus, and
`PlayerOverVideoCardStyle` cards. The card parks by one cluster offset exactly as
rules 2–3 above describe, with the same constants on tvOS. Track menus live in
their own layer, placed from the badges' measured GLOBAL top, never as an overlay
on the badges (an overlay is sized from the badges' box and ended up over the
timeline).

Live has no arbitrary seek, so the timeline measures the airing programme (faint
fill = aired, bright fill = on screen, trailing it while paused or behind live).
It is the focus hub: Select plays/pauses, Up reaches the badges, Down lands on the
last-used card tab and opens its card. With the card closed only that one tab is
focusable (VOD's `entryFocusTarget`, made structural); open, Left/Right walks
Info · On Now · Guide and focus alone switches the card. Do not put
`onMoveCommand` on the timeline: it swallowed the Down press.

On Now retains the player's original card geometry: the player panel radius and
content inset, with artwork corners derived from their difference (minimum 8pt).
Browsing-card density and mobile artwork-radius changes do not reshape these
cards. Programme art, fallback logo plates and progress masks use the same inner
corner. Boxed source logos keep their own corners inside Live TV playback,
including its embedded guide; standalone guide and library styling is unchanged.

Channels change only on the remote's Channel Up / Down buttons (`.pageUp` /
`.pageDown`, see `LiveChannelRemotePresses`), never on Left/Right.

When the tvOS controls hide, the video takes remote input. Select, a light
clickpad tap, a swipe or an arrow reveals the timeline without activating a
button. Play/Pause, Back and the channel buttons keep their normal actions.
Up from the timeline enters the first available toolbar action. Down from any
toolbar action returns to the timeline even if native directional movement
fails. Open menus keep their own focus.

Guide opens `LiveTVPlayerGuideOverlay`, the player's own lineup over the playing
picture. It is modelled on the Multiview picker but is not the browse guide:
nothing retunes while browsing, it opens on the playing channel, and Menu returns
focus to the timeline. The Info card's Playback Info toggle shows the VOD
player's diagnostics overlay (`PlaybackDiagnosticsOverlay`), sampled from the
live engine while it is up.

Go Live ignores ordinary HLS segment latency: it appears after a deliberate
pause leaves playback behind, or after at least 30 seconds of unrequested drift.
A refresh near the live edge must not erase pause intent while still paused.
Both channel-load paths reset that intent. TV Playback Info stays top-left;
mobile uses the shared diagnostic sheet.

Live style edits use the same profile-scoped `SubtitleStyleStore.liveTV`
override as Settings, with changes propagated to already-created settings models
and retained panes. The interim `com.plozz.liveSubtitleStyle` value is migrated
once, without replacing a newer canonical override. There is no separate native
subtitle preference: system matching belongs to the shared style. Dual-track
selection is a host capability, not another tracked property on the controls
model; live menus do not offer it. A subtitle download divider appears only when
the download row itself is available.

## Where to look first

- `VideoEngine.swift` — the protocol every engine implements.
- `PlayerViewModel.swift` — the orchestration & resume contract.
- `EngineFactory.swift` — how the alternate on-device engine (Plozzigen)
  is plugged in without this module depending on it.
- `SubtitleStyleRules.swift` — `SubtitleStyle` → AVPlayer text rules.
