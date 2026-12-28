# MediaDownloads

The profile-scoped download registry owns saved media, resumable transfer state,
and pinned metadata. `RegistryOfflinePlaybackResolver` resolves completed local
files for playback without contacting the source server.

`DownloadRuntime` composes this provider-neutral layer with server preparation,
managed HTTP and HLS transfers, audio packaging and text subtitle retrieval for
iOS/iPadOS and macOS. Both use `DownloadLibrary` for movie, show and season
grouping, and `PlaybackSelectionKit.EpisodeDownloadSelection` for file choices.
`DownloadRuntime` also supplies the quality presets, their localized menu
labels, and the count-aware confirmation for removing selected downloads.
See [Mac behavior](../AppShellMac/README.md) for desktop access and recovery.

## Downloaded-only browsing

### Rollout and rollback

`RuntimeFeatureFlag.offlineMode` is enabled in
`Sources/CoreModels/RuntimeFeatureFlags.swift`'s `productionDefault`, shared by
Debug and Release. To disable the feature in a subsequent build, remove
`.offlineMode` from that enabled set. This is a build-controlled flag, not a
remote kill switch.

A disabled build ignores a saved Offline Mode preference before constructing
providers or starting network work, hides the picker/settings entry points and
status notice, and excludes Offline Mode from settings search. It also disables
device-local Plex sign-in fallback on both platforms. Downloads, credentials,
local progress, and the saved preference are retained; existing Downloads
playback and ordinary online/LAN routing remain available. Reenabling the flag
restores the saved preference.

The initial rollout still has known gaps: offline library filter controls are
not exposed, reconstructed series lack full parent metadata, and a downloaded
series can disappear from Watchlist after profile/mode transitions. The
Discover/Live TV placeholder chrome and Search introduction also need follow-up.
These are not a completed verification of the full offline experience.

### Behavior

On iOS/iPadOS, explicit Offline Mode replaces the normal providers with
`OfflineMediaProvider`; it does not replace the app with a Downloads-only screen.
Home, libraries, search, watchlist, detail, and playback keep their ordinary
presentation and use the local provider contract. Online-only destinations are
unavailable until the mode is turned off. This preference belongs to the device,
not the synced profile.

Only completed files that still exist and belong to the authorized profile and
server user enter the catalog. Series and season containers are reconstructed
from their downloaded episodes; absent episodes and non-downloaded versions are
not advertised. Artwork and subtitle references must be local. No online provider
is used as a fallback, even when the local catalog is empty.

Each download keeps landscape artwork, a separate movie/series poster, and a
transparent title logo when available. Home, Watchlist, search, and detail reuse
those local files; episodes retain their landscape image while portrait cards
use the owning show's poster.
Any authorized downloaded episode or version can supply a missing show poster or logo.
Existing downloads repair missing or damaged images when Plozz is active, online,
and the download network policy permits it. Offline Mode never fetches artwork;
previously unsaved artwork needs an allowed online opportunity before going offline.
Artwork repair and quality replacement preserve downloaded media and all image
roles across registry reloads.

`PinnedMediaSnapshot.sourceUserID` captures the source identity when downloading.
Older snapshots must first be revalidated against the currently authorized
provider online; they are not silently attributed to a different server user.
The source identity, profile, account selection, and mode generation are checked
again after asynchronous work. Metadata repair preserves pinned artwork and is
separate from download transfer state. This small, authenticated metadata lookup
can run on cellular even when media and artwork downloads are Wi-Fi-only.

With tracker-only history enabled, `OfflineMediaProvider` projects the viewer's
tracker progress without reading the pinned position as a fallback or overwriting it.
Otherwise playback progress updates the local snapshot. A stop at or above the shared
90% completion threshold marks the title watched and clears its resume point
for the originating account and server user. A pause or unknown duration
does not mark a title watched. Watch mutations remain in the
existing durable outbox and are delivered through its ordinary identity checks
after normal operation resumes; offline completion is not a server acknowledgement.
Entering the mode pauses transfers, cloud synchronization, scanning, and HTTP
work. An internet outage alone does not select this mode: a reachable LAN server
can still be browsed with a previously authenticated identity.

Offline Mode is available from the profile picker's More menu and from
Settings → Downloads. A missing network path displays a separate status without
enabling downloaded-only browsing; a connected path does not prove that the
internet or a particular server is reachable. The dismissible status uses the
same adaptive placement as guide progress, yielding to guide and action messages.
Tap **Offline Mode** to confirm turning it off. Cancel keeps the notice and mode;
the separate dismiss button hides only the notice until the mode or connectivity
episode changes. The network-loss notice has no mode action.

The active-transfer summary on the Downloads tab uses the same themed card
surface as Settings → Downloads, for both running and paused transfers.
Foreground HTTP downloads on Mac and speed-limited iOS transfers read ordered
blocks with bounded read-ahead. The shared rate limiter runs before each write.
Uncapped iOS downloads continue to use the system background session.

Download settings use short control labels. Background-speed and converted-quality
limitations remain beside the relevant choices, without an About Downloads section.
Download selection shows quality-specific track guidance and automatic text-subtitle
saving before confirmation; Original-only sources identify that restriction there,
not in global settings. Automatic downloads still honor Ask Each Time being off.
On Plex, opening a season or show download refreshes episode file versions by
exact rating key in batches of up to 50. Browsing alone makes no additional
requests. A missing episode or failed batch does not queue a partial selection.
The notification toggle is labeled **Season or Show Complete**. Active system download
Live Activities include **Cancel to pause** beside their progress, since the system's
Cancel action pauses rather than deletes downloads.

## Download navigation

`DownloadRuntime` shares completion notification payloads, profile admission
and one-shot destinations between Mac, iPhone and iPad. Enabled notices stay
in the outbox until the first permission decision. Each active catalog then
rechecks preferences and download identity before delivery. Scheduling failures
retain the original notification ID for retry. An item must still be
complete with its original creation date. A batch can still open its show or
season after the last episode is removed. Mac also binds the notification
to its account and server-user catalog. Failure alerts have no destination.

On iPhone and iPad, download row menus offer Go to Movie or Go to Show when the
saved record identifies a connected source. These actions open the source's
detail page without interrupting the transfer. The downloaded-show page keeps
its title in the scrolling content, below the navigation bar. Edit enables native
episode multiselect, Select All, and confirmed removal of the selected downloads.
The native Edit/Done button stays in the horizontal action group alongside
Select All and Remove, including on iPhone Duo; Back retains its native placement.
Done leaves downloads untouched and clears the selection. Episode menus remain
available in either mode, including Play for completed downloads, Go to Show, and
Remove Download. Tapping an episode while editing selects it instead of navigating.

## Download quality and tracks

Track inclusion is automatic, not a universal pair of settings. Original saves
the existing file unchanged, retaining its embedded audio and subtitle tracks.
New reduced Plex, Emby and Silo downloads retain all reported audio tracks
automatically. Playback applies the existing preferred-language policy to the
local tracks, without changing the server's saved soundtrack selection.

Plex prepares one H.264/AAC MP4 through its native download queue. Its offline
client profile enables `DirectPlayStreamSelection`; no individual audio selection
is sent and no extra video conversion or original-file transfer is needed.
Before completion, Plozz checks the actual languages, audio count, requested
resolution and end-of-file samples. Older single-audio requests retain their
existing behavior on retry; already saved files are not changed.

Emby converts video once to H.264
MP4 and each additional soundtrack separately to stereo AAC at 192 kbps. Native
AVFoundation packaging copies those compressed samples into one MP4 with mutually
exclusive audio choices; it does not encode the video again. This needs temporary
space for the downloaded inputs and the finished file.

Reduced Silo downloads require a native artifact whose audio inventory matches
the exact catalog file. Missing, incomplete or changed inventories fail rather
than silently dropping languages; the downloaded file's audio count is checked
along with its languages, resolution and end samples. Server-advertised quality presets still determine whether reduced downloads
are available. Original-only Silo servers are not treated as conversion-capable.

Jellyfin's tested audio-only endpoint ignores the requested index, so Jellyfin
retains its existing HLS behavior and may include only one audio track. Use
Original to retain every embedded track on Jellyfin. Network shares remain Original-only.
Existing reduced Emby downloads retain their original HLS behavior on retry.
Silent Emby videos also retain that transport rather than requiring an audio package.

`OfflineAudioDownload` persists credential-free source fingerprints, track plans
and completed-artifact receipts. A failed extra soundtrack does not re-download
completed video. Source changes fail closed, each artifact is checked for its
expected streams and complete duration, authorization is rechecked across
asynchronous work, and the final MP4 is published atomically. Per-track server
preparation references survive retries. Packaging preserves compressed content;
it is not a full-original download fallback.

### Restart and offline playback validation

`OfflineDownloadPlaybackHostedTests` is an opt-in, two-process iOS hosted check.
Generate its synthetic media without accessing a server or personal library:

```sh
python3 tools/generate-playback-fixture.py --offline-downloads \
  --output .build/offline-fixtures/media.mp4
```

The generator refuses existing outputs. It creates a 24-second H.264 MP4 with
English and French AAC tracks (distinct 440/880 Hz tones), plus the single-audio
video and audio-only input used by the Emby packaging path.

Build `PlozziOSPresentationTests` for an explicitly owned iOS simulator using the
normal build lease, private package workspace and Xcode's default simulator
signing. Do not pass `CODE_SIGNING_ALLOWED=NO`: the simulator can reject the
host's background session (`nsurlsessiond`, Cocoa error 4097) before the first
byte. This check needs no device provisioning. In a copy of that build's
`.xctestrun` manifest **beside the original** (its paths are relative), set the
`PlozziOSPresentationTests.EnvironmentVariables` entries:

- `PLOZZ_OFFLINE_VALIDATION_RUN`: a fresh UUID, shared by both phases.
- `PLOZZ_OFFLINE_VALIDATION_FIXTURES`: the absolute directory containing the three generated files.

Run these selectors separately with `xcodebuild test-without-building`, the same
manifest and simulator, `-parallel-testing-enabled NO`, and distinct result
bundles:

```text
PlozziOSPresentationTests/OfflineDownloadPlaybackHostedTests/testPrepareReducedDownloadsForProcessRestart
PlozziOSPresentationTests/OfflineDownloadPlaybackHostedTests/testPlayPersistedDownloadsOfflineAfterProcessRestart
```

The first phase runs real background HTTP transfers against a bounded loopback
fixture, manually pauses each video after at least 64 KiB but before its last
byte, resumes it, verifies no second full-video request, saves
text subtitles, and shuts down the server. It covers both a native multi-audio
MP4 and separately downloaded audio packaged locally. The second phase rejects
the producer's process ID, reopens the production durable catalog format, enables
Offline Mode, and uses `PlayerViewModel` with the native engine. It requires a
presented video frame, advancing playback, the preferred audio language, both
audio selections, both subtitle languages, forward/backward seeking, subtitle
gaps, and subtitles off. Playback resolution must not call the unavailable provider.
Successful runs remove only their own catalog/media directory.

This tests production persistence envelopes with a disk-backed test adapter,
not simulator Keychain entitlement behavior. It also does not replace live-server
protocol checks, UI navigation coverage, physical-device background-task admission,
or physical-device audiovisual checks. Without the explicit fixture environment,
these two methods skip rather than claiming restart coverage from one process.

External text subtitles are saved beside new downloads, for both Original and reduced
quality. Plex and Jellyfin/Emby discovery uses the exact downloaded media source, not
the first version of the title, and never starts another playback/transcode session.
Reduced Jellyfin/Emby downloads also save extractable embedded text tracks as local
sidecars, sequentially through the same bounded, authenticated subtitle loader.
Embedded extraction has a 120-second per-track budget for the server's first scan;
ordinary external sidecar timeouts remain unchanged.
Language, title, forced, and hearing-impaired labels remain available offline.
Original downloads keep their embedded tracks in the original file without extracting
duplicate sidecars. Existing reduced downloads can acquire these tracks with
**Update Subtitles**, without downloading or converting the video again.
Network shares save exact-stem sidecars from the video's folder or its Subs/Subtitles
folder. Silo retains its native download manifest, permissions, and asset endpoint.
SRT, WebVTT, ASS, and SSA delivery is supported; image subtitles and unavailable or
unreadable files are not advertised as saved. Jellyfin/Emby retain their existing
subtitle delivery format (SRT for SubRip, WebVTT for other text formats); WebVTT
conversion does not preserve all ASS/SSA styling. Embedded image subtitles remain
outside the sidecar-saving path.

A video is marked complete before optional subtitle saving starts, so cancelling
that work cannot hide it offline or restart the video transfer. An interrupted initial
save can be retried with **Update Subtitles**, including after restarting the app.
A subtitle failure does not invalidate a successfully downloaded video. Warnings
persist until the authorized profile is foregrounded and the existing in-app toast
is free; delivered warnings are acknowledged individually, without replacing an
active toast. **Retry Subtitles** in the movie/episode download
menu retries only sidecars. **Update Subtitles** also allows older downloads to acquire
sidecars without downloading the video again. There is no automatic legacy backfill.
These operations respect profile/server-user authorization, Offline Mode and download
network policy. The shared loader saves successful tracks even if another file fails.
Provider discovery or native Silo asset-batch failures retain the previous saved set,
as do incomplete refreshes. Language, title, forced and hearing-impaired
metadata persist with the local files, never token-bearing URLs. Removal and quality
replacement use the video's existing folder lifecycle. Downloads cap each subtitle at
16 MiB and the saved set (including retained files) at 64 MiB/64 tracks, and validate
playable text before publishing. Retrying repairs malformed indexes; cancelled or
backgrounded subtitle updates leave the completed video and its previous status intact.
Cancelling or expiring a Live Activity also cancels its tracked subtitle work without
changing completed videos back to paused. Normal activity completion keeps its
background execution grant until the tracked downloads' subtitle saving finishes,
including the last video and downloads added while completion is pending. This waits
for the actual work, not a fixed delay; subtitle failures remain nonfatal.

The request builder opts new reduced Plex, Emby and Silo downloads into all-audio
delivery; `ManagedHTTPDownloadSource` keeps its legacy decoding defaults.
Available text subtitles remain enabled. The retired global track flags are ignored
when decoding `DownloadNetworkPolicy`; they cannot invisibly block new Plex/Silo
downloads or disable subtitles. Existing per-download flags remain decodable and
are preserved when retrying, including explicit unsupported-track errors. Saved
files are not rewritten. There is no full-original fallback for reduced quality,
custom server requirement, or dependency upgrade. Progressive Emby packages use
the existing HTTP speed limit; Jellyfin and legacy Emby HLS still require Full Speed.
