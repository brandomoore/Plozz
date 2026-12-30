# Apple TV

```bash
model=Apple-TV-4K-3rd-generation-4K
runtime=tvOS-27-0
```

Run [Apple setup and simulator boot](apple.md). For [warm probes](../../../docs/agent-device-debugging.md#warm-ui-sessions)
use `tv` and `focus NAME`; the probe prepares its own host. Use remote tests
for holds and focus bounce. Choose the host the selected test launches.

## FocusHost

For fixture tests that launch FocusHost by bundle ID, install it first:

```bash
tools/xcbuild.sh tvos -scheme PlozzHomeFixtureTests build
xcrun simctl install "$PLOZZ_SIM_ID" .build/xcbuild/tvos-debug/Build/Products/Debug-appletvsimulator/PlozzFocusHost.app
xcrun simctl get_app_container "$PLOZZ_SIM_ID" com.thatcube.Plozz.FocusHost app
```

Run the selected `PlozzHomeFixtureTests` check.

## Settings

[Settings workspace tests](../../../Sources/FeatureSettings/README.md#responsibility)
launch **Plozz**, not FocusHost. On the owned simulator, install the app
and opt in for this command only. These checks change the navigation style,
back out to the original row, then leave and reopen Settings.

```bash
tools/xcbuild.sh tvos -scheme Plozz build
xcrun simctl install "$PLOZZ_SIM_ID" .build/xcbuild/tvos-debug/Build/Products/Debug-appletvsimulator/Plozz.app
xcrun simctl get_app_container "$PLOZZ_SIM_ID" com.thatcube.Plozz app
TEST_RUNNER_PLOZZ_SETTINGS_REVIEW=1 tools/xcbuild.sh tvos -scheme PlozzHomeRemoteTests test \
  -only-testing:PlozzHomeRemoteTests/SettingsWorkspaceRemoteTests/testPinnedSettingsRootKeepsNavigationAndAppliesTopBarAfterExit \
  -only-testing:PlozzHomeRemoteTests/SettingsWorkspaceRemoteTests/testTopBarSettingsRootKeepsNavigationAndAppliesSidebarAfterExit \
  -only-testing:PlozzHomeRemoteTests/SettingsWorkspaceRemoteTests/testSidebarSettingsRootKeepsNavigationAndAppliesPinnedAfterExit
```

## Evidence

Confirm the starting control **has focus**,
not just that it exists. Check each directional move, Select versus hold,
and the focus destination after Back. Without the Settings opt-in, the
suite can report success with all three cases skipped.
Check [evidence](apple.md#evidence) and exit the shell. Simulator timing
doesn't measure physical remote latency.
