---
name: plozz-verification
description: Verify a Plozz user journey on iPhone, iPad, Apple TV or Mac, or check whether a feature-map entry still matches the running app.
---

# Verify Plozz

Start with one [feature](../../../docs/features/README.md). Name the starting
state, action and observable failure. Check the decision in the current
checkout, not another branch, an old comment or a test name.

## Choose one path

- [Continue Watching](continue-watching.md): settings, Home menus or navigation.
- [Other journeys](../../../docs/testing-policy.md#run-only-what-matters):
  select a focused hosted test or [drive the UI](../../../docs/agent-device-debugging.md#warm-ui-sessions).
- [Live checks](../../../docs/live-checks.md): use dedicated accounts and
  verify writes at the destination. Never replay an uncertain write.

Run from the repository root. Mute playback and use an owned target.
Confirm the build, profile and starting control before input.
For hosted checks, inspect `xcodebuild -version` and `xcrun simctl list runtimes`.
Prefer a supported stable Xcode and set `DEVELOPER_DIR` before creating the
simulator. If XCTest hangs before connecting, keep the log, check the toolchain
and retry once on a fresh simulator. A blocked runner gives no app verdict.

## Evidence and cleanup

Check the selected cases in the [test result](../../../docs/testing-policy.md#what-counts-as-a-pass)
or `source.json` and numbered replies in `.build/ui-probes/run-…/`. Keep
[visual evidence](../../../docs/feature-review.md) private. Restore disposable
state, stop only owned resources and confirm evidence survives cleanup.

Report revision, platform/OS, source, steps, expected vs observed results,
evidence location and untested paths. Separate setup failures, stale guidance
and suspected product bugs. Correct and rerun broken recipes, not expectations.
For a [map review](../../../docs/features/README.md#review-a-map-entry),
identify any entry points the check bypassed.
