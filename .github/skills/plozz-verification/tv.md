# Apple TV

```bash
model=Apple-TV-4K-3rd-generation-4K
runtime=tvOS-27-0
```

Run [Apple setup and simulator boot](apple.md). The remote tests launch
FocusHost by bundle ID. Build and install it from this checkout first;
the remote-only target doesn't supply it.

```bash
tools/xcbuild.sh tvos -scheme PlozzHomeFixtureTests build
xcrun simctl install "$PLOZZ_SIM_ID" .build/xcbuild/tvos-debug/Build/Products/Debug-appletvsimulator/PlozzFocusHost.app
xcrun simctl get_app_container "$PLOZZ_SIM_ID" com.thatcube.Plozz.FocusHost app
```

Run the map's `tvos` command. Confirm the starting control **has focus**,
not just that it exists. Check each directional move, Select versus hold,
and the focus destination after Back. For [warm probes](../../../docs/agent-device-debugging.md#warm-ui-sessions)
use `tv` and `focus NAME`; keep remote tests for holds and focus bounce.
Check [evidence](apple.md#evidence) and exit the shell. Simulator timing
doesn't measure physical remote latency.
