---
name: plozz-verification
description: Run and prove a Plozz user journey on iPhone, iPad, Apple TV or Mac when changing, debugging or verifying user-facing behavior.
---

# Verify Plozz

Start with one [feature](../../../docs/features/README.md). Name the starting
state, action and observable failure. Check the decision in the current
checkout, not another branch, an old comment or a test name.

## Launch and readiness

For the map's iPhone commands, use [build prerequisites](../../CONTRIBUTING.md#building--running)
and a supported stable Xcode with iOS 27. Set `DEVELOPER_DIR` before launch
if needed. In a **new Bash shell** at the repo root, run this once, then
the chosen map command in that shell. Exit the shell to clean up.

```bash
set -eu
xcodebuild -version
xcrun simctl list runtimes
git rev-parse HEAD
sim=$(xcrun simctl create Plozz-Verify com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro com.apple.CoreSimulator.SimRuntime.iOS-27-0)
trap 'xcrun simctl shutdown "$sim" || echo "Check simulator state" >&2; xcrun simctl delete "$sim"' EXIT
export PLOZZ_SIM_ID="$sim"
python3 tools/run-bounded.py 120 boot -- xcrun simctl bootstatus "$sim" -b
xcrun simctl list devices booted | grep -F "$sim"
```

For other targets use the [platform runner](../../../docs/testing-policy.md#run-only-what-matters)
or [UI driver](../../../docs/agent-device-debugging.md#warm-ui-sessions).
Never drive a shared instance concurrently. Mute playback.

**Readiness:** Check target, build, viewer, source and starting control before
input and after surprises. A booted simulator isn't a connected test: confirm
the selected case started. For a pre-connection hang keep the log, check Xcode
and retry once on a fresh simulator. If still blocked, give no app verdict.

## Drive

Follow the mapped action through the UI, not an internal setter. Capture
input and resulting state. For [live checks](../../../docs/live-checks.md)
use dedicated accounts and read writes back at the destination. Never replay
an uncertain write. A hosted case proves only its asserted path.

## Evidence and cleanup

Check the selected cases in the [test result](../../../docs/testing-policy.md#what-counts-as-a-pass)
or `source.json` and numbered replies in `.build/ui-probes/run-…/`. Keep
[visual evidence](../../../docs/feature-review.md) private. Restore disposable
state, stop only owned resources and confirm evidence survives cleanup.

Report the sub-feature ID where mapped, revision, platform/OS, source,
action, expected vs observed results,
evidence location and untested paths. Separate setup failures, stale guidance
and suspected product bugs. Correct and rerun broken recipes, not expectations.
For changes to a user journey or an audit use [maintain-plozz-verification](../maintain-plozz-verification/SKILL.md).
