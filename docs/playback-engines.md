# Playback engines

For direct Matroska playback on iOS and tvOS, read the first video track's
pixel crop from the opening 64 KiB. Shares reuse the initial playback read.
HTTP uses one bounded range in parallel with opening; missing metadata,
an unsupported range or a timeout leaves ordinary playback alone. The native
SDR remux keeps its clean aperture. When HDR omits that aperture, crop the
output layer rather than rewriting the video. Keep any remaining black-bar
detection and zoom relative to the visible picture.

## Routing Logic

On Apple TV, iPhone and iPad, [EngineSelection](../Sources/FeaturePlayback/EngineSelection.swift)
chooses who loads an on-demand request, not how to decode it. First match wins:

| Resolved request | Owner | Reason |
| --- | --- | --- |
| Network file or disc requiring the share resolver | Plozzigen | Native cannot open a scoped reader. Don't synthesize a fallback URL. |
| Transcoded manifest with `streamingOptions` set and HEVC negotiated | Native | Its AVAsset resource loader can remove empty `sdtp` boxes from fMP4 initialization data. Aether's URL load cannot attach that loader. |
| Separate audio URL | Native | A trailer needs an AVComposition. Aether accepts one source. |
| Local `.movpkg` directory or missing `.movpkg` path | Native | AVFoundation owns downloaded HLS packages. An existing regular file with that suffix is a progressive download, not a package. |
| Everything else | Plozzigen if available, otherwise Native | Includes server-selected renditions and ordinary downloads. |

Plozzigen wraps AetherEngine. Aether can use AVPlayer directly, remux locally
for AVPlayer or decode in software. Seeing AVPlayer does not identify the owner.
`.hybrid` uses the Plozzigen factory; it is not a third engine.

Keep provider negotiation separate from routing. Plex and Jellyfin/Emby use
`PlozzigenMediaFormats` to decide what to send. Don't add a second container,
subtitle or Dolby Vision profile filter to the router.

Load the selected `playbackSource` or `streamURL`, not
`localRemuxSource.originalSource`. Substituting the original bypasses the
server's quality and track choices. A transcode can renumber or drop tracks.
Renegotiate source audio choices with the provider instead of passing source
IDs to the rendition's demuxer.

Live TV uses Plozzigen with separate live options. Don't force `nativeRemoteHLS`
on demand: that skips Aether's detection of finite HEVC-in-TS playlists.
The [Mac player](../Sources/EnginePlozzigenMac/MacPlayer.swift) loads URLs and
share readers through Aether directly, outside this router.

### Failure recovery

For an eligible compatibility failure, the [handoff policy](../Sources/FeaturePlayback/EngineHandoffCoordinator.swift)
tries the alternate engine at most once, then can request one server transcode.
Neither step applies to an existing transcode. Never swap a separate-audio
composition to Aether: the picture could play silently.

Share playback can retry once with a fresh Plozzigen engine, not a native
URL or a server transcode. A media services reset has a separate one-time
retry on the same engine kind. Ignore callbacks from a replaced engine.

## Engine limits

Native relies on AVFoundation. It cannot decode embedded PGS itself or
adjust audio delay. The native-only Jellyfin/Emby profile requests burn-in
for bitmap and styled subtitles. Plozzigen can render embedded subtitles,
but its direct remote HLS route offers neither dual subtitle decoding nor
audio delay. Delay needs seekable audio and, on local remux, a reloadable session.

### Dolby Vision

For on-demand Profile 7, **FEL Curves** converts confirmed MEL and FEL to
Profile 8.1, approximating FEL brightness without reconstructing picture
detail. Unknown layers stay HDR10 in this mode. **Standard** uses the engine's
ordinary 8.1 conversion without folding. **HDR10** uses the Profile 7 base
layer only. No mode enables full dual-layer composition.

HDR10+ conversion is a separate device opt-in. AetherEngine checks the display
and HEVC PQ source before generating Profile 8.1 scene brightness metadata.
It does not translate HDR10+ tone curves. Native HDR10+ display support cannot
be inferred from HDR10 playback. Leave conversion off for native HDR10+.
Live streams, separate audio, disc menus and previews skip these overrides.
HDMI bitstream requests also skip HDR10+ conversion.

### Spatial audio

Neither engine converts TrueHD or DTS:X objects to height channels. The
lossless audio preference changes how Aether bridges decoded channels, not whether it
renders objects. A compatible E-AC-3 JOC stream can carry spatial audio;
the source label does not establish what the output route played.

## Experimental HDMI audio passthrough

Only Plozzigen on Apple TV requests bitstream output. It defaults off.
It requires audible on-demand playback with a dedicated audio session.
Trailers, separate audio, IPTV, menus and alternate disc playlists are excluded.
TrueHD and high-bitrate DTS-HD use an eight-channel carrier. A successful
two-channel DTS-HD test does not validate that carrier.

Connect directly to a compatible HDMI receiver or soundbar. Start at low
volume and stop if you hear static. Confirm clear sound and the encoded
format on the receiver, not just successful playback or a PCM indicator.

The sample generator checks separately authored DTS-HD files; it does not
encode them. After changing the score, re-author those files from the matching
masters. With NumPy, FFmpeg and ffprobe installed, run
`python3 tools/generate-hdmi-samples.py --envelopes-only` to check the files
and refresh the speaker lighting without re-encoding.

## Media-share Blu-ray folders

`BDMV/index.bdmv` anchors access, not playback. Open only files in the disc
manifest. Keep one playback admission across clips and independent seek
readers. Clips can restart their timestamps. For a saved position, open the
folder paused, wait for the title timeline, then seek. Only a landed seek
confirms the resumed picture; the first-frame flag can still refer to clip one.

### Original disc navigation

Interactive HDMV menus require a Blu-ray folder and the UIKit player. Mac
plays video only. A menu or explicit playlist can play an extra instead of
the main feature. Don't apply the feature's resume point, report its watch
progress or retry through ordinary engine fallback on those timelines.
See [disc playback](features/disc-playback.md) for the viewer checks.

#### Native-only distribution and experimental local builds

Native here means HDMV, not the Native video engine. Default and distribution
builds exclude Java menus. For local Debug only, set `PLOZZ_EXPERIMENTAL_BDJ=1`
in the environment for both Swift package resolution and runtime embedding.
The manifest selects different sources. Keep experimental build products
separate; the release compiler and embed step reject this configuration.

## Media-share disc images

An ISO is one random-access network file, not a menu directory. Leave its
container hint unset so Aether can probe the image. Plozz does not decrypt
discs. Keep WebDAV range validation in the transport and never forward share
credentials to an external delivery host.

When changing read-ahead, check scattered disc probes as well as sequential
reads. Use the [hosted WebDAV checks](../Tests/SubtitlePresentationSupport/WebDAVDiscPlaybackHostedTests.swift)
to verify displayed frames, seeking and a fresh load at a resume position.

## Updating AetherEngine

The linked version string does not identify fork patches. Use the revision in
[Package.swift](../Package.swift) and the root [Package.resolved](../Package.resolved).

1. Validate the fork changes and publish them to `brandomoore/AetherEngine`
   `main` before pinning. Use the full, fetchable commit SHA, not a branch or
   upstream tag. Preserve the `DolbyVisionFelCurves` and `BitstreamMediaClock`
   traits. Aether owns the transitive FFmpegBuild and LibDovi versions.
2. Resolve the new manifest revision with `swift package resolve` in a checkout
   **without** `.build/normal-ass/AetherEngine/.plozz-frame-ass`. That marker
   substitutes a local package. Check that the root lock names the same remote
   SHA and review all transitive changes. Run `tools/generate-project.sh` to
   copy the root lock into Xcode's workspace, not the other way around.
3. Update [NOTICE.md](../NOTICE.md) and the [in-app credits](../Sources/CoreModels/PlozzAttributions.swift)
   for the fork and any changed dependencies. Check dynamic linkage, bundled
   notices and FFmpeg license flags before shipping.
4. Check the normal remote pin before testing the local patch. From the repo root:

   ```sh
   python3 tools/tests/test_ci_pipeline.py AttributionTests
   tools/run-tests.sh EnginePlozzigenTests FeaturePlaybackTests
   ```

   The package runner uses a tvOS simulator. Verify affected iOS and Mac
   builds separately. Check actual HDR and HDMI output on hardware.
5. Update `pin` in `tools/prepare-frame-ass-engine.sh` and rebase
   `Vendor/Patches/aether-frame-ass.patch` against that SHA. In a separate
   clean checkout run `tools/prepare-frame-ass-engine.sh` to apply and verify
   the optional tvOS patch. `--verify-only` skips an unprepared checkout.
   Preserve local edits; the helper refuses to replace a stale checkout.
