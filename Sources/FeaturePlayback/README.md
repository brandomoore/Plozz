# FeaturePlayback

## Responsibility

FeaturePlayback owns the tvOS and iOS/iPadOS player, including handoffs,
transport controls and progress reporting. The app shell injects the
on-device decoder through `EngineFactory`. Keep controls on `VideoEngine`;
the native player must work without linking AetherEngine.
See [engine routing](../../docs/playback-engines.md) and the
[video player feature map](../../docs/features/video-player.md).

Song identification shares `SongRecognitionKit` with the Mac player. With
the profile setting enabled, feed ShazamKit decoded audio, never microphone
input. Confirm a new match against source-time progress, not wall time.
Clear the match on seek and replace the tap when a reload ends its stream.
Apple catalog matching requires ShazamKit under App Services for each App ID,
including the Mac app. A local catalog cannot verify that authorization.

## Playback recovery

Keep file selection separate from stream recovery. For Plex, Jellyfin and Emby,
`AutomaticPlaybackRecovery` can try another file for the same account and
item during initial negotiation. On Jellyfin and Emby a tiny placeholder can look like a successful
direct-play response. Release rejected sessions without reporting progress.
Do not switch files on an explicit selection, a network error or a quality
change.

A codec retry must preserve the selected file and quality limits. Force a
new encode rather than copying the failed bitstream. After a media-services
reset, keep the server rendition and block codec fallback until the
replacement presents video.

Plex transcode keepalives must continue while paused or buffering. They are
not watch progress. Cancel and await any in-flight ping before releasing the
rendition. A rendition switch ends the outgoing server session, not the
viewer's tracker session.

AVPlayer can reject a converted HLS master even when it can decode the media.
Bypass the master only for one self-contained, same-origin rendition. Emby's
HEVC muxer can also emit an empty `sdtp` box that AVFoundation rejects before
decode. Limit repair to an empty sample table in a same-origin, unencrypted
VOD playlist with one initialization map. Leave media segments untouched.
If inspection fails, let AVPlayer try the provider stream.

## Progress and teardown

Capture the request, position and duration before waiting on an earlier
report. Otherwise an engine swap can attribute the event to the next session.
Coalesce unsent heartbeats, not lifecycle events. Send one final stop after
earlier events. A failed response does not prove the server missed the write.

Use measured playback duration for tracker samples, not catalog runtime.
Suppressing watch progress must not skip session cleanup.

Snapshot the resume point and silence playback before awaiting network work.
The player owns teardown, not the cancellable task presenting the next title.
Drain transport explicitly: a second SMB open can race an outstanding close.
Detach the native layer and clear the AVPlayer item even if another view
retains the player. Do not deactivate the app-wide audio session on stop.

## Suspension and handoff

On iOS a full-screen UIKit host can leave SwiftUI's scene phase stale. Observe
the player's own window scene. On tvOS, Home or sleep can suspend playback
without `onDisappear`. Checkpoint before suspension, including when paused.

A decoder can restart at zero or preserve its clock after releasing the
pipeline. Restore only the matching engine and playback session. A viewer
seek supersedes the saved position. Apply the latest play/pause intent last:
restoring speed or tracks can restart AVPlayer. Do not rewind playback that
continued in Picture in Picture or as background audio.

During a video surface handoff, an offscreen replacement host must not take
the output from a visible host. Wait until the destination has a window.
The outgoing host may remove the surface only if it still owns it.

## On-demand read-ahead

The device's video buffer setting targets Aether's temporary session cache,
not the transport reader's byte window or AVPlayer's HLS buffer. Sample it
at load time. Local files and requests that suppress ordinary watch reporting
use Automatic. Explicit targets request the engine's available storage
budget, not a reservation or a startup delay. Cached bytes are not contiguous
playable seconds.

The Live TV buffer is a separate delay behind live. A raw transport stream
can take real time to build that cushion. Include the selected delay in the
startup timeout. For an explicit delay, use the engine's live-edge verdict
when available so the cushion does not count as a rewind.

## Live rewind scrubbing

Only the expanded single-channel stream requests local history. A guide
preview can prepare the route without retaining the full window. Promote or
demote the running stream when it supports the change. Multiview does not
request local history, even for the audible pane.

For HLS, prefer provider history when the playlist already offers 30 minutes
after holdback. Short, clear rolling transport-stream playlists can use local
retention. Keep encrypted, fragmented MP4 and separate-audio playlists on
the native path. Turning off local rewind does not disable provider seeking.

The local limits of 30 minutes and 2 GiB are ceilings. Use the actual
seekable range and leave room for eviction at its oldest edge. HLS holdback
puts the picture behind the newest segment. Start a short rewind from the
picture, not the playlist edge. A guide replay is a finite asset: duration
alone does not establish that the decoder can seek.

Native HLS thumbnails can follow playlist references to a CDN. Resolve
relative references against the final serving URL. Keep credentials on the
original origin and reject HTTPS downgrades at every redirect.

## OpenSubtitles during playback

Wait for the first frame before automatic acquisition. Track discovery can
initially report no embedded tracks. Recheck the active request and missing
language before spending a download. Prefer a suitable server result; require
a matching release for automatic direct downloads.

Scope cached files and automatic ticket reservations to the profile, server
user, account and edition. Reserve before posting: a lost ticket response or
failed file fetch can still consume quota. Never retry an uncertain ticket
automatically. Fetch the returned SRT without forwarding API credentials.

## Native captions

AVFoundation sends complete caption states, including empty clears. Use
item presentation time, not callback arrival or the scrubber position.
`subtitlePresentationTime` also handles decoded tracks on the source clock.
File-based subtitle timelines use elapsed playback time instead. A single
frame can need both clocks when an embedded track and an SRT play together.

Plozz applies the offset in the overlay. Tell Aether only how far **earlier**
the viewer wants subtitles. Its default 60-second advance can read an
interleaved movie twice. At zero or later offsets, the playback reader
already supplies the packets; bitmap seek recovery remains available.

For on-demand playback, Plozzigen uses the source PTS of the current video
picture when available. ASS, decoded bitmaps and single, unpositioned
dialogue lines use the picture's paired deadline on AVPlayer or the software
renderer. Use the same cue lookup time for scheduling and overlay updates:
packet and picture timestamps can round differently at the same boundary.
For millisecond software video, keep the original timestamp for
cue selection but follow the renderer's even frame spacing for presentation.
Limit scheduling to known pictures when the queue runs short.
When a late or revised ASS packet overlaps prepared pictures, replay from
the current picture. Screen-relative dialogue keeps its queued pixels
when letterbox detection changes, but moves when controls require it.
A transparent sample layer shares the video timebase. On Apple TV, rapid
caption changes over normal-speed, uncropped SDR loopback video can also
present AVPlayer's decoded frames on that clock. No second player or source
read is needed. HDR, external playback, zoom, seeks and missing pictures
keep the native video surface. Keep libass storage
dimensions separate from the displayed pixel size. Verify with the
[frame probe](../../docs/physical-device-checks.md#frame-by-frame-subtitles).

For plain on-demand dialogue, hold the outgoing line across a gap shorter
than one source frame. At a sub-frame overlap between isolated, matching
plain lines, switch at the incoming start instead of briefly stacking both.
This follows [mpv's timing approach](https://github.com/mpv-player/mpv/blob/master/sub/sd_ass.c)
with a narrower limit. Keep authored ASS, styled overlaps, short effects,
positioned text, bitmap and native clears on their original timestamps.
Run the [first-generation 4K gate](../../docs/physical-device-checks.md#apple-tv-4k-subtitle-gate)
before drawing conclusions from simulator timing.

For private simulator checks, pass `TEST_RUNNER_PLOZZ_MARKED_ASS` (local
zero-based 23.976 fps marked MKV) and `TEST_RUNNER_PLOZZ_MARKED_TIMES`
(comma-separated source picture PTS in seconds) to
`NativeSubtitlePresentationTests/testLocalMarkedASSAtPictureBoundaries`.
It saves the paused subtitle planes, not composite playback timing.
`VideoZoomPresentationTests/testLocalMatroskaApertureAcrossZoomAndReload`
uses `TEST_RUNNER_PLOZZ_CROP_MKV` for a square-pixel file with crop flags.

Keep the output when reselecting the active track. On a switch, remove the
old output before registering its replacement. Overlapping registrations
can lose paused cues. For an active embedded `tx3g` track, deselect and yield
first or tvOS 27 can keep the removed output. Switch HLS tracks directly:
an intermediate Off can lose paused cues.

A native selection read can block. If both readers are busy, wait for a free
reader within the original deadline. A timeout means unknown, not Off, and
does not free the reader until the native call returns. Clear text style
rules with `[]`, not `nil`; MediaToolbox can receive a null array during a
live caption handoff.

## tvOS input and layout

MediaRemote, UIKit and GameController can deliver the same Play/Pause press.
Deduplicate across all three or the second toggle undoes the first.

First-generation Siri Remote edge clicks arrive as Select. Match UIKit
uptime to the GameController sample's Unix timestamp. The button may already
be up. Suppress the rest of that contact only. UIKit can deliver a whole
flick as begin and end, with no change callback. Consume movement at both
ends of a completed gesture. For input traces, launch with `SCRUB_DIAG=1`
and read `PLZSCRUB` lines on stdout.

tvOS can override an existing focus value when controls appear. Make only
the intended entry target focusable until focus settles.

Measure the bottom edge from a sibling inside the controls stack. The outer
background can differ by a safe-area inset. Reserve the card's layout slot
even when closed and move the cluster together. If the bottom margin exceeds
the card gap, the parked card must travel the difference to clear the screen.
Keep title fades on the title so they cannot retime the card reveal.

Keep the explicit tvOS AVKit link in `Package.swift`. Static linking can
drop the `UIWindow` category that provides `avDisplayManager`, causing an
unrecognized selector at runtime.
