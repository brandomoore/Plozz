---
name: plozz-verification
description: Verify a Plozz user journey on each affected platform when changing, debugging or checking user-facing behavior.
---

# Verify Plozz

Start with the [user goal](../../../docs/features/README.md), not a test.
Name the starting state, action, expected result and a case that should
behave differently. Check the current checkout for all affected routes,
viewers, providers and platforms. An unmapped route still needs verification.

## Choose drivers

Use the feature's shared expectations and run the relevant recipes with
each affected driver. Shared code or a shared command isn't shared evidence.

| Surface | Runner | Interaction |
| --- | --- | --- |
| [iPhone](mobile.md#iphone) | `ios` | Compact touch layout, keyboard and sheets |
| [iPad](mobile.md#ipad) | `ios` | Regular and narrow layouts, popovers and keyboard |
| [Apple TV](tv.md) | `tvos` | Remote, focus and Back |
| [Mac](mac.md) | `macos` | Window, pointer, keyboard and menus |

## Launch and drive

Follow the driver's setup, then the feature's recipe in the same shell.
Before input and after surprises, confirm the revision, target, viewer,
source and starting control. A running process isn't readiness. Never drive
a shared instance concurrently. Mute playback.

Use the real interaction, not an internal setter. Capture the input and
visible result. A fixture proves only its asserted path. For [live checks](../../../docs/live-checks.md)
use dedicated accounts and read writes back at the destination. Never
replay an uncertain write. Use [physical checks](../../../docs/physical-device-checks.md)
when the outcome depends on hardware.

## Evidence and cleanup

Check the driver's evidence for every selected case. Missing or skipped
isn't passed. Keep [visual evidence](../../../docs/feature-review.md) private.
Restore disposable state, stop only owned resources on every exit and
confirm evidence survives cleanup.

Report the sub-feature ID where mapped, revision, platform/OS, source,
action, expected vs observed results, evidence location and untested paths
per surface. Preserve conflicting results across retries. Separate blocked
setup, stale guidance and suspected product bugs. Repair recipes, not expectations.
For changes to a user journey or an audit use [maintain-plozz-verification](../maintain-plozz-verification/SKILL.md).
