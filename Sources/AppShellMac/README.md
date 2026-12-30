# Native Mac app

`AppShellMac` owns the macOS window, navigation, menus and media presentation.
It uses shared feature cores and `TrackerRuntime`, not the iOS or tvOS view
stacks. `EnginePlozzigenMac` hosts the AppKit player.

## Build and preview

For macOS 15 or later, run `tools/generate-project.sh` and select **PlozzMac**
on **My Mac**. Keep Debug builds in Xcode. SwiftPM's Debug runpaths can load
another build's playback engine instead of the bundled copy.

For a standalone Apple silicon Preview, run `tools/build-mac-preview.sh`.
Use `tools/deploy-mac-preview.sh` instead to build, replace and restart
`~/Applications/Plozz Mac Preview.app`. Add `--regen` after changing the
project's file inventory.

## Viewer and installation boundaries

- The login Keychain can match the same service and account across app
  sandboxes. Scope local secrets to the bundle and installation. Never fall
  back to unscoped entries, even for a matching profile ID.
- Keep the sync cursor and sealed ledgers with that installation. Reusing
  another installation's cursor can skip unchanged sign-ins. When the
  Keychain scope changes with automatic sync enabled, restore before publishing.
- The app and widget must share `$(DEVELOPMENT_TEAM).$(PLOZZ_MAC_APP_ID)`,
  not the mobile App Group. This separates Preview and Store snapshots.
  Recheck the current viewer and source when acting on a widget link.
- Bind tracker callbacks to one unlocked session. Switching away and back
  to the same profile must not revive work from the old window.
- Apply synced preferences without replacing the player. If access changes,
  retire the old providers before presenting a new PIN prompt. Explicitly
  release secondary libraries: toolbar items can retain a closed window's
  root and keep its catalogs open.
- A Plex Home viewer with a confirmed empty share can use their cloud
  watchlist. The Discover token is not a server grant. Do not restore cached
  Home rows or enable downloads from that server. A failed grant lookup
  is not an empty share.

## Mac-specific constraints

- With the sidebar collapsed, Back belongs in the page, not the toolbar.
  The floating sidebar slides over it and blocks clicks until it clears.
- During video, Live TV and cinema previews, keep the browser mounted but
  offscreen. Disabling it doesn't suppress AppKit tooltips. Music keeps it visible.
- AppKit can reenter the titlebar accessory's `hitTest` while looking for
  sidebar controls underneath. Pass through on the second visit rather
  than forwarding to the window again.
- Prefer H.264 for Emby transcoding. The Mac URL player cannot apply the
  HEVC initialization repair that Emby needs. Leave saved preferences intact.
- External player URLs can carry server tokens. Keep them out of logs and
  saved templates. Opening the URL does not confirm playback or watch progress.
- For glass or hardware video, capture the composited fixture window on an
  active display. `cacheDisplay` can omit both layers. Make the window key
  before judging active controls.

## Hosted checks

Build the hosted scheme, not the default offscreen scheme:

```sh
tools/xcbuild.sh macos -scheme PlozzMac build-for-testing
```

Copy the generated `.xctestrun` beside the original so relative paths still
resolve. Set test-host variables in `PlozzMacTests.EnvironmentVariables`
in the copy. Use a new private result bundle for each invocation.

### Live Mac playback

Use dedicated accounts that allow playback history updates. Have the
one-run broker launcher set `PLOZZ_MAC_TEST_BROKER` to its HTTP endpoint
on `127.0.0.1`. Without it the checks skip. Keep credentials out of the
manifest, scheme and logs.

Provide `jellyfin`, `emby` and `plex` routes both directly and under
`combined/`. Return `baseURL` and `username` with a password for Jellyfin
or Emby, or `userID` and `token` for Plex.

Each server needs a movie longer than two minutes in the first
12 results of its first movie library. Include MP4 and MKV movies longer
than two minutes within the first 120 results of the first three movie
libraries. The combined row must have more than 12 distinct items.

Set `LIVE_RUN` to the manifest copy and `RESULT` to a fresh `.xcresult` path.

```sh
set -eo pipefail
tools/with-apple-build-lease.sh plozz/mac-live -- \
  xcodebuild test-without-building -xctestrun "$LIVE_RUN" \
  -destination 'platform=macOS' -resultBundlePath "$RESULT" \
  -parallel-testing-enabled NO -collect-test-diagnostics never \
  -only-testing:PlozzMacTests/MacPlaybackTests/testLiveJellyfin \
  -only-testing:PlozzMacTests/MacPlaybackTests/testLiveEmby \
  -only-testing:PlozzMacTests/MacPlaybackTests/testLivePlex \
  -only-testing:PlozzMacTests/MacPlaybackTests/testLiveCombinedHomeSearchAndSecondaryPlayback \
  2>&1 | awk '/^MAC_LIVE /'
xcrun xcresulttool get test-results summary --path "$RESULT" |
  jq -e '.result == "Passed" and .passedTests == 4 and .failedTests == 0 and .skippedTests == 0'
```

For the following single checks, replace the four selectors with one
`-only-testing:PlozzMacTests/MacPlaybackTests/METHOD` and require one pass.

- For indexed search, use `testLiveCombinedIndexedShareSearch` and set
  `PLOZZ_MAC_INDEXED_SEARCH=1`. Point `webdav` at a read-only folder at
  least two path components deep with exactly one movie. Limit the tree to
  12 directories and 30 entries per directory. The three `combined/` servers
  must contain that movie and allow searches by its title. This verifies
  source IDs without opening a window or playing the movie.
- For selected sources, use `testLiveScopedSources`. Set
  `PLOZZ_MAC_TEST_SOURCES` to comma-separated names such as `plex,webdav` and
  `PLOZZ_MAC_TEST_FORMAT` to `mp4` or `mkv`. Use `combined/` for the three
  media servers above. Serve [read-only shares](../../docs/provider-playback-tests.md#private-broker-contract),
  `subsonic` and `silo` directly. Subsonic needs a base URL and test login.
  Silo needs `baseURL`, `deviceID`, `username`, an adult `profile` without
  a PIN and fresh `tokens`. Revoke the test session after the run.

### Download recovery across processes

Use the same single-method invocation with a fresh manifest copy and no
broker. Set `PLOZZ_MAC_DOWNLOAD_RUN` to a fresh UUID. Run
`testPrepareActiveAndPausedDownloadsForProcessExit` alone. Let the host
exit, then run `testRecoverDownloadsAfterProcessExitAndPlayOffline` or
`testOfflineRestartDefersInterruptedDownloadsUntilOnline` with the same UUID.
Repeat from the producer with a new UUID for the other startup mode.
