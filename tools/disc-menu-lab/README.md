# Disc menu lab

Run one command at a time from the repository root on Apple Silicon macOS.
Use Python 3.12+, Xcode, Meson, Ninja, pkg-config and FFmpeg with libx264
and AC3. For the host build, make fontconfig, FreeType, libudfread and
libxml2 available to pkg-config. The lab downloads pinned dependencies
under `.build/disc-menu-lab/`. Use the evidence directory printed for this run.

These standalone apps aren't distribution artifacts. For the Plozz app,
see [disc navigation](../../docs/playback-engines.md#original-disc-navigation).

## Run the authored Java menu

Use only the generated disc and Xlet. Keep networking disabled and the
SecurityManager checks intact. Java permissions don't protect native parsers
from untrusted discs.

```sh
lab=tools/disc-menu-lab/lab.py
python3 "$lab" navigate
python3 "$lab" tvos-bdj
python3 "$lab" tvos-bdj-device-build
```

`navigate` runs HotSpot with `-Xint` on the Mac. It doesn't demonstrate a
runtime without executable memory. `tvos-bdj` runs OpenJDK Zero on a new
tvOS simulator. `tvos-bdj-device-build` makes an unsigned device app without
installing or launching it.

For a narrower check, replace the command name:

| Command | Where it stops |
| --- | --- |
| `bootstrap` | Host downloads, extraction and Java version check |
| `host` | Host libbluray build |
| `tvos-build` | Device Zero VM build |
| `tvos-runtime` | Staged device runtime |
| `tvos-smoke`, `ios-smoke` | Runtime probe on a new Apple TV or iPad simulator |

The simulator waits up to 120 seconds for `runtime-result.json`. Check its
run identity and `simulator-cleanup.json`. Never reset shared services to
recover a failed run.

An early menu flush can show only the background. For `tvos-bdj`, compare
`menu-first.png`, `menu-second.png`, `simulator-menu.png` and `bdj-result.json`.
Check painted choices, text and the selected red and blue streams. The final
screen is a capture, not a live menu. Decoding one frame per selection doesn't
prove continuous playback or physical remote input.

## Live HDMV prototype

Use an authorized, unencrypted HDMV folder, not a Java disc. Before building,
check that [the player pin](player/Package.swift) matches
[Plozz's lock](../../Package.resolved). `player_build.py` refuses a mismatch.
Build the matching libbluray and FreeType products with `tvos-bdj-device-build`
for hardware or `tvos-bdj` for `--simulator`.

Supply `DiscRelay` with an upstream directory URL ending in `/`, in-memory
headers and a map of at most 4,096 `BDMV/` paths to sizes. Include
`BDMV/index.bdmv`. Exclude `JAR/` and `BDJO/`. Keep the index and movie
object files within 2 MiB each.

Save `configuration(host)` privately as `CONFIG`. It contains `baseURL`,
temporary `authorization` and `files` with `path` and `size`. Keep share
credentials off the device. The app embeds this file; don't publish either.

```sh
python3 tools/disc-menu-lab/live_build.py --configuration "$CONFIG" --region A
```

Select the intended player region (`A`, `B` or `C`). The build doesn't sign
or install. It reuses `app.plozz.lab.ZeroSmoke`, so installing it replaces
the smoke app. Use only a trusted development LAN. Keep the HTTP relay
reachable during the run and close it afterward. Defaults are two hours
and 8 GiB. Retrying can't restore an expired or exhausted relay.

Let first play run. Use directions and Select in the menu, Back for the
top menu or retry after failure, and Play/Pause for playback. Menu audio and
subtitle choices aren't connected. `--lab-auto` is a launch argument for
one three-choice sequence. Manual input cancels it. Backgrounding stops playback.

Check `Library/Caches/live-result.json` for the matching run, playlist,
title-relative position, clock samples and changing video frames. A playing
event alone doesn't show that the selected movie appeared.
