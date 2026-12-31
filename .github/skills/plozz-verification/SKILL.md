---
name: plozz-verification
description: Use before changing, debugging or verifying viewer-facing Plozz behavior, including UI, playback and interaction performance.
---

# Verify Plozz

Find the [user goal](../../../docs/features/README.md). Before editing, pick
the entry point, expected result and a contrasting case. Would the check fail
before the fix? For example, Play must start the right copy while artwork
loads; a hidden copy must not enable Play. Seeing the button isn't enough.

## Choose drivers

Use the [smallest check](../../../docs/testing-policy.md#which-check) that
can expose the failure on each affected surface, including unmapped routes.
Account for viewer and provider differences.
For visual changes, find the [shared component](../../../Sources/CoreUI/README.md#choosing-a-component)
before styling. Compare with its existing use in contrasting themes; for
surfaces, check gradients and Reduce Transparency.

| Surface | Runner | Interaction |
| --- | --- | --- |
| [iPhone](mobile.md#iphone) | `ios` | Compact touch layout, keyboard and sheets |
| [iPhone Duo](mobile.md#iphone-duo) | `ios` | Active panel and adaptive layout |
| [iPad](mobile.md#ipad) | `ios` | Regular and narrow layouts, popovers and keyboard |
| [Apple TV](tv.md) | `tvos` | Remote, focus and Back |
| [Mac](mac.md) | `macos` | Window, pointer, keyboard and menus |

## Launch and drive

For repeated UI checks, start a [warm probe](../../../docs/agent-device-debugging.md#warm-ui-sessions)
when its fixture supports the task. Build once, group related actions and
read back each result. Use [streaming](../../../docs/agent-device-debugging.md#fast-commands)
for a longer interaction. Don't reuse a session across changed binaries or
when a cold start is the point of the check.

Follow the driver's setup for the chosen path, then the feature's steps.
Before input and after surprises, confirm the revision, target, viewer,
source and starting control. A running process isn't readiness. Never drive
a shared instance concurrently. Mute playback.

Drive the real control. Check the first visible response and the final outcome.
For transitions, reverse course mid-motion and check focus, selection and scroll
position. For [response timing](../../../docs/performance-debugging.md#interaction-response),
compare the same action before and after. A fixture proves only its asserted path.
For [live checks](../../../docs/live-checks.md), use dedicated accounts
and read writes back at the destination. Never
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
