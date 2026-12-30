# Silent HomePod after a seek or skip

Listen at the speaker. `AVPlayer` can report `.playing` with no audible output,
stall, interruption or route change. System sounds can still work.

## Music

On tvOS, treat the route as buffered even when Apple TV doesn't identify
HomePod as AirPlay. On iPhone and iPad, use buffered skips and resumes only
for an AirPlay output.

- For a playing seek, manual buffered skip or buffered resume, pause before
  cycling the audio session off and on. Preroll before restarting. Activating
  an already active session doesn't rebuild a silent stream. Don't interrupt
  a prepared, natural track transition with this cycle.
- A queued progressive item can have data but remain `.unknown` until it
  becomes current. Check `isPlaybackLikelyToKeepUp` or `isPlaybackBufferFull`
  while queued. Replace a failed item with a newly resolved stream instead
  of advancing onto it. Check readiness again when current.
- Bound preroll: a stalled player may never call back. After waiting, check
  that the same item still owns playback. A late completion must not undo
  Pause, a different selection or a switch to video.

## Video

Don't cycle the session on ordinary video resume or in response to route
configuration changes. A buffered seek can leave the clock still while the
route refills. Repeated pause/play commands restart synchronization. Wait
while the engine drives recovery or the player reports playing or waiting.

## Capture the music log

Set `DEVICE` and `BUNDLE` to the device and installed app IDs and `RUN` to a
private directory. Copy before relaunch: the logger discards files over
512 KiB at startup. tvOS uses Caches, not Documents.

```sh
xcrun devicectl device copy from --device "$DEVICE" --domain-type appDataContainer \
  --domain-identifier "$BUNDLE" --source Library/Caches/audio-diagnostics.log \
  --destination "$RUN/audio-diagnostics.log" --timeout 30
awk '/════════ launch/{buf=""} {buf=buf $0 "\n"} END{printf "%s",buf}' "$RUN/audio-diagnostics.log"
```

Match `seek recovery` or `reactivated` to the audible gap. A failed item or
`.noItemToPlay` points to a stream or queue failure, not just silent output.
