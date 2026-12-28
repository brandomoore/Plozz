# Native Live TV regression fixture

This independent XcodeGen project supplies the `UIWindowScene` and native remote
input that a package-only test host cannot provide. It is deliberately separate
from `Package.swift` and the shipping app's `project.yml`. All fixture sources and
the project specification are checked in here; no private project, generated
source, or pre-existing `.build` content is required.

## Run

Requirements: Xcode with a tvOS 26-or-newer simulator, XcodeGen, and the repository's
normal Apple-build prerequisites. The current fixture was verified on tvOS 27.
Select the appropriate Xcode with `DEVELOPER_DIR` if it differs from `xcode-select`.
The tvOS host and unit-test bundle share one `AppShell` package root, matching
the main focus host and avoiding a `CoreUI.framework` collision in XCTest's loader.

From the repository root:

```bash
# Choose an available tvOS simulator; do not use a physical device.
xcrun simctl list devices available
export TVOS_SIMULATOR_ID='REPLACE_WITH_TVOS_SIMULATOR_UDID'

# Needed for Swift package resolution on hosts enforcing explicit bare repos.
export GIT_CONFIG_PARAMETERS="'safe.bareRepository=all'"

xcodegen generate \
  --spec Tests/FeatureLiveTVRemoteTests/project.yml \
  --project Tests/FeatureLiveTVRemoteTests

tools/with-apple-build-lease.sh plozz-native-fixture -- \
  xcodebuild \
  -project Tests/FeatureLiveTVRemoteTests/LiveTVSearchFixture.xcodeproj \
  -scheme LiveTVSearchFixture \
  -destination "platform=tvOS Simulator,id=$TVOS_SIMULATOR_ID" \
  -derivedDataPath .build/live-tv-shared-root-derived-data \
  -resultBundlePath ".build/live-tv-native-results-$(date +%Y%m%d-%H%M%S).xcresult" \
  -parallel-testing-enabled NO \
  -collect-test-diagnostics never \
  -only-testing:SearchFocusTests/LiveTVGuideFocusTests \
  -only-testing:SearchFocusTests/LiveTVSearchBoundaryTests \
  -only-testing:SearchFocusTests/LiveChannelFullscreenPresentationTests \
  -only-testing:SearchRemoteTests \
  test
```

Use a new result-bundle path for each run. Existing DerivedData can be reused; do
not clear shared caches. The generated `.xcodeproj` is ignored by Git. This command
does not regenerate the shipping app project or install the app on an Apple TV.

### Mobile Sources navigation

The `LiveTVMobileSourcesFixture` scheme hosts the same Sources content on iOS.
After generating the fixture project above, select an iOS 26-or-newer iPhone or
iPad simulator and run:

```bash
export IOS_SIMULATOR_ID='REPLACE_WITH_IOS_SIMULATOR_UDID'
export GIT_CONFIG_PARAMETERS="'safe.bareRepository=all'"
tools/with-apple-build-lease.sh plozz-mobile-sources-fixture -- bash -c '
  set -e
  source tools/lib/swift-package-storage.sh
  configure_plozz_package_resolution "$PWD/.build/package-workspaces/mobile-source-navigation"
  xcodebuild \
    -project Tests/FeatureLiveTVRemoteTests/LiveTVSearchFixture.xcodeproj \
    -scheme LiveTVMobileSourcesFixture \
    -destination "platform=iOS Simulator,id=$IOS_SIMULATOR_ID" \
    -derivedDataPath .build/mobile-source-navigation \
    -resultBundlePath ".build/mobile-source-results-$(date +%Y%m%d-%H%M%S).xcresult" \
    "${PACKAGE_RESOLUTION_ARGS[@]}" \
    -parallel-testing-enabled NO \
    -collect-test-diagnostics never \
    test
'
```

The touch tests cover both the typed Sources entry and Live TV Settings. Saved
sources appear as compact rows, with editing, scans, guide settings and diagnostics
on the selected source's page. Every action must push only its intended page and
Back must return one level. Subpage titles must use the same compact, centered
native navigation-bar geometry on iPhone and iPad. Read-only navigation requires zero writes/requests;
confirmed removal writes once and returns to the source list. Empty playlist
forms have Close rather than Done and reveal guide fields only after Add guide.
Onboarding checks whole-row actions, phone-sized bounds, large text and RTL/light
appearance, with screenshot attachments for visual review.

## Coverage and isolation

The main `PlozzHomeFixtureTests` scheme also includes the Multiview fixture and
`PlozzHomeRemoteTests/LiveTVMultiviewRemoteTests`. Generate it with
`tools/generate-project.sh`. Its production-root motion regression samples the
actual retained engine view's intermediate bounds across native fullscreen
dismissal, rather than treating an animated overlay as evidence of video motion.
`PlozzFocusTests/LiveTVMultiviewMotionHostedTests` separately covers interpolated
renderer bounds, interrupted layout changes, picture clipping and Reduce Motion.
Remote caption tests inspect rendered text in native-glass and reduced-glass
screenshots: only the focused channel is labeled, the label times out and returns
on refocus, and video bounds, focus and audio remain unchanged. Exit coverage uses
Back rather than an explicit TV Close button, including setup, cancellation and
confirmed return to the guide.
The synthetic engine reports SDR picture dimensions and disables HDMI-transition
fades: it has no display-mode switch to settle, and a black veil is not video evidence.

- Actual `PrototypeBrowser` inside native `PrototypeNativeSearch`: keyboard entry,
  every row in a 30-channel guide, reverse traversal, keyboard reentry, right-to-left
  programme rows, and Back from empty and filtered searches.
- Playback and multiview controls: actual remote focus, dark labels inside the
  bright focused fill, transport-matched height, visible multiview action titles,
  accessible transport titles, and working native Layout menus in glass and reduced-transparency
  modes. The fixture uses the guide's native color-scheme environment and a
  zoom-capable engine with audio/subtitle choices.
- Existing package Search focus, dismissal, retained-state, and row-boundary tests
  run in a scene-backed unit-test host.
- Existing native fullscreen tests verify output-surface identity, pending startup,
  retuning, and return-to-guide without their package-host scene skips. Their source
  file is referenced directly, not copied; the selectors above exclude unrelated
  player tests from this focused run.
- Source onboarding uses an isolated `ProfilesModel`, an empty in-memory source
  store, and an HTTP(S)-blocking `URLProtocol`. Smokes open the playlist form and
  return, inspect the no-server state, and navigate a
  typed Sources destination into its child editor and back. They assert zero
  configured sources, writes, and HTTP(S) requests, and no free-channel offers.
  A typed Settings entry also pushes the actual Live TV split page before opening
  the playlist editor and returning through both pages. Form coverage measures
  native field/action bounds, adds and removes guides with the remote, and checks
  that invalid input stays on the form without persistence or network requests.
  Rendered-text checks verify that native source actions remain readable both
  focused and unfocused in Dark and Light appearances without requiring the
  retired custom style's solid fill.
- Setup-panel coverage checks the heading beside three vertically reachable actions,
  the heading above them at narrow/accessibility sizes, and mirrored columns in RTL.
  Screenshot attachments preserve each layout for visual review.
- Automatic-channel fixtures exercise the enable-first management route,
  preparing/empty/failure states, opt-out and optional custom-channel creation.
  They use isolated state and never generate channels from the user's libraries.
  Progress fixtures show a named library, real-shaped page/total counts, elapsed
  and waiting states, and verify that cancellation remains reachable.
- The actual Live TV Settings split view embeds source management directly.
  Smokes enter its playlist editor without a Manage sources intermediary, toggle
  a saved fixture source, and edit it directly. All stores remain isolated; the
  toggle writes only to the in-memory fixture and causes no network requests.
- Pinned navigation uses the production shell with 30 synthetic libraries and a
  selected Settings destination below the fold. Remote tests assert actual focus
  on entry, return to page controls, collapse, explicit opening and reentry after
  reordering, plus repeated entry and return around the native Search keyboard.
  They do not substitute focus-state assignments for remote input.
  The shared fixture also accepts `--navigation-short` for a two-library rail.
  `PinnedRailBoundaryTests` in the main project's `PlozzHomeFixtureTests` scheme
  exercises repeated/held Up and Down at both ends of short and long rails,
  then verifies normal Right exit. Generate that project with
  `tools/generate-project.sh` and select
  `-only-testing:PlozzHomeRemoteTests/PinnedRailBoundaryTests`.

UI tests terminate their fixture application after each test. They do not access
real accounts, servers, playlists, production preferences, or playback streams.
