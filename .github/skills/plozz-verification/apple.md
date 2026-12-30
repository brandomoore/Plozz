# Apple test setup

Use the [build prerequisites](../../CONTRIBUTING.md#building--running).
At the checkout root in a new Bash shell, check `git rev-parse HEAD` and
`xcodebuild -version`. Set `DEVELOPER_DIR` first if needed. Serialize builds.
Regenerate a stale project with `tools/generate-project.sh`.

## Owned simulator

For mobile and TV only. Set `model` and `runtime` from the driver. Check
`xcrun simctl list runtimes -j` for that runtime's `supportedDeviceTypes`;
the global device list can include incompatible models.

```bash
set -eu
sim=$(xcrun simctl create Plozz-Verify "com.apple.CoreSimulator.SimDeviceType.${model:?}" "com.apple.CoreSimulator.SimRuntime.${runtime:?}")
trap 'xcrun simctl shutdown "$sim" || echo "Check simulator state" >&2; xcrun simctl delete "$sim"' EXIT
export PLOZZ_SIM_ID="$sim"
python3 tools/run-bounded.py 120 boot -- xcrun simctl bootstatus "$sim" -b
xcrun simctl list devices booted | grep -F "$sim"
```

Continue with the driver in this shell. Exit it after the last recipe.
If XCTest hangs **before connecting**, look for `failed to bless service hub`
in the log. The active Xcode is probably a beta older than another installed
version. The repo's runners launch tests with the newest release Xcode; set
`DEVELOPER_DIR` to it for a direct `xcodebuild` run. A connection failure says
nothing about the feature.

## Evidence

For `tools/xcbuild.sh`, require the selected case to start, not just a
successful build. Inspect each method, destination, result and relevant
attachments in the printed `Test evidence:` bundle. Set `RESULT` to that path:

```bash
xcrun xcresulttool get test-results tests --path "${RESULT:?}"
```

Follow the [pass criteria](../../../docs/testing-policy.md#what-counts-as-a-pass).
For [warm probes](../../../docs/agent-device-debugging.md#warm-ui-sessions)
check `source.json` and numbered replies in `.build/ui-probes/run-…/`.
Stop owned sessions before simulator cleanup. Retain both kinds of evidence.
