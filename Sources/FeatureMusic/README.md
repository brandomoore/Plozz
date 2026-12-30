# FeatureMusic

The mini-player and Now Playing share one `AudioPlaybackController`.
Keep its queue independent of video playback. The iOS presentation uses
the same engine; see the [Mozz notice](iOS/Mozz-NOTICE.txt).

## Queue transitions

The same song may occur more than once. Use `playlistEntryID` to distinguish
playlist entries and queue occurrence identity to track insertions. Keep
the provider's media ID for playback and reporting.

Capture the outgoing provider, position and duration before changing tracks.
A delayed stop belongs to the old account. Plex can skip scrobbling when
duration is zero or missing. Keep provider reports ordered per account and
scrobbles in their own shared order.

An end notification belongs to a player item, not the selected queue index.
If the outgoing item ends while its replacement loads, report the stop
without advancing past the requested selection.

## AirPlay 2 / HomePod audio-drop recovery

Emptying the player queue or advancing to an unbuffered item can drop
AirPlay audio. Apple TV can forward to HomePod without an explicit AirPlay
route. Keep buffered handoffs on tvOS and mobile AirPlay, not local mobile
output. See [AirPlay recovery](../../docs/airplay-audio-recovery.md).

## FLAC and spatial music

Multichannel content can play through stereo output. Leave rendering to
the system rather than forcing a lossy server conversion for that route.
The badge describes the detected stream, not the original file or what
the receiver outputs. E-AC-3 alone does not establish Atmos. Require an
explicit Atmos channel layout. Clear the detected format on track changes.

Regenerate the hosted playback fixtures from the repository root:

```sh
cd Tests/SubtitlePresentationSupport/Fixtures
ffmpeg -f lavfi -i 'anullsrc=r=48000:cl=5.1' -t 2 -c:a eac3 -b:a 96k -f mp4 music-eac3-51.m4a
ffmpeg -f lavfi -i 'sine=frequency=440:sample_rate=44100:duration=8' -ac 2 -c:a flac -sample_fmt s16 -map_metadata -1 music-flac-16-44100.flac
ffmpeg -f lavfi -i 'sine=frequency=660:sample_rate=96000:duration=8' -ac 2 -c:a flac -sample_fmt s32 -bits_per_raw_sample 24 -map_metadata -1 music-flac-24-96000.flac
ffmpeg -f lavfi -i 'aevalsrc=0.03125*sin(2*PI*100*t)|0.03125*sin(2*PI*120*t)|0.03125*sin(2*PI*125*t)|0.03125*sin(2*PI*50*t)|0.03125*sin(2*PI*150*t)|0.03125*sin(2*PI*160*t):s=96000:d=8:c=5.1' -af 'volume=enable=gt(t\,0.1):volume=0' -c:a flac -sample_fmt s32 -bits_per_raw_sample 24 -map_metadata -1 music-flac-51-24-96000.flac
```
