# Live TV simulator fixture

Use this standalone project when a package host lacks a window scene or
native remote input. Keep the tvOS host and unit bundle on the same `AppShell`
package root. Overlapping roots can shadow Apple's `CoreUI` in XCTest.

From the repository root, choose an available tvOS, iPhone or iPad simulator
running version 26 or later. Set `SIM` to its UDID. This fixture doesn't sign
for physical devices. Use XcodeGen only for the fixture's own spec.

```bash
xcrun simctl list devices available
export GIT_CONFIG_PARAMETERS="'safe.bareRepository=all'"

live_fixture() {
  tools/with-apple-build-lease.sh plozz/live-tv-fixture -- bash -ec '
    dir=Tests/FeatureLiveTVRemoteTests
    project=$dir/LiveTVSearchFixture.xcodeproj
    xcodegen generate --spec "$dir/project.yml" --project "$dir"
    pins=$project/project.xcworkspace/xcshareddata/swiftpm
    mkdir -p "$pins"
    cp Package.resolved "$pins/"
    source tools/lib/swift-package-storage.sh
    configure_plozz_package_resolution "$PWD/.build/package-workspaces/$1"
    xcodebuild -project "$project" -scheme "$1" \
      -destination "platform=$2 Simulator,id=$3" \
      -derivedDataPath ".build/$1" -resultBundlePath ".build/$1-$$.xcresult" \
      "${PACKAGE_RESOLUTION_ARGS[@]}" -parallel-testing-enabled NO \
      -collect-test-diagnostics never "${@:4}" test
  ' bash "$@"
}
```

For tvOS, select the scene-backed cases and remote input:

```bash
live_fixture LiveTVSearchFixture tvOS "${SIM:?}" \
  -only-testing:SearchFocusTests/LiveTVGuideFocusTests \
  -only-testing:SearchFocusTests/LiveTVSearchBoundaryTests \
  -only-testing:SearchFocusTests/LiveChannelFullscreenPresentationTests \
  -only-testing:SearchRemoteTests
```

For touch navigation through Sources and Live TV Settings:

```bash
live_fixture LiveTVMobileSourcesFixture iOS "${SIM:?}"
```

Run one at a time. Keep the result bundle and shut down only simulators you
started. Synthetic playback doesn't verify a real tuner or HDMI mode switch.
