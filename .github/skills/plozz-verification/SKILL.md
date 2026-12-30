---
name: plozz-verification
description: Verify a Plozz user journey on each affected platform when changing, debugging or checking user-facing behavior.
---

# Verify Plozz

Find the [user goal](../../../docs/features/README.md). Before choosing a
test, name the entry point, expected result and a case that should behave
differently. Would the check fail if the reported problem were still there?
If not, drive the missing step or report the gap.

## Choose drivers

Check the affected routes, viewers, providers and platforms in this checkout.
Run a shared recipe separately on each affected surface, including iPhone
and iPad. An unmapped route still needs verification.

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

Lead with what the viewer could or couldn't do, not test totals. For each
claim, identify the entry point and sub-feature ID where mapped, action,
expected vs observed result and evidence (revision, platform/OS, source
and artifact). Name untested paths and conflicting retries. Distinguish
blocked setup, stale guidance and suspected product bugs.
For changes to a user journey or an audit use [maintain-plozz-verification](../maintain-plozz-verification/SKILL.md).
