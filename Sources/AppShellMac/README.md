# Native Mac app

`PlozzMac` is a development target for macOS 15 and later. It is separate from
the iPad app running on Apple silicon. Generate the project with
`tools/generate-project.sh`, select **PlozzMac** and run on **My Mac**. It has
its own sandbox and requires a fresh sign-in. It is not a distribution target.

`AppShellMac` owns the sidebar, navigation paths, media presentation and native
menus. It uses the shared sign-in models, account store, provider APIs and
authenticated HTTP resolver. `EnginePlozzigenMac` hosts the pinned engine's
AppKit surface. The iOS and tvOS `FeaturePlayback` presentation stack is not
linked into the Mac app.

| Area | Current scope |
| --- | --- |
| Sources | One active server and default profile. Jellyfin or Emby password, Jellyfin Quick Connect, Plex sign-in, Silo pairing, and Subsonic sign-in in Debug. |
| Browse | Home hero, Continue Watching, Recently Added, library grids, details, episodes, search, albums and individual songs. |
| Player | Local files or managed streams, resume and progress reporting, timeline, volume, embedded track selection and basic captions. |
| Desktop | Open File (Command-O), playback menu, resizable window, F or double-click for fullscreen, Space for pause/resume, arrows for ten-second skips. Escape leaves fullscreen before closing the player. |

Not at iPad parity: no household switching, combined libraries, universal
Watchlist, Live TV/IPTV, network shares, downloads, cloud sync, music queue,
Picture in Picture, disc menus, or full subtitle, playback and appearance
settings. Provider and format support must be checked independently; a
successful local playback test does not establish streaming compatibility.

Run the **PlozzMac** scheme's tests on My Mac. `MacLibraryTests` exercises
managed adapters against fixture responses without contacting a server.
`MacPlaybackTests` mounts the player in an AppKit window and sends key events,
waiting for actual fullscreen notifications. Its five-cycle workload uses the
silent 1080p fixture, zero volume, engine first-frame readiness, clock advance,
a ten-second seek and player release. These are in-process measurements,
not launch times, display latency, or an iPad comparison. Peak RSS includes the
entire test host. Use the same optimization level and hardware when comparing.
