# Plozz foundations (temporary plan)

Make Plozz easier to understand, harder to implement incorrectly and easier
to verify. Prefer observable evidence over assurances. Keep the process simple.

**Phase 1 check-in:** Review the [map review procedure](features/README.md#review-a-map-entry)
before expanding. A fresh reader found Continue Watching, a code-only review
exposed omissions and a blind reviewer caught all three planted errors.
The [Home menu](../.github/skills/plozz-verification/continue-watching.md#home-card-menus)
check passed after an XCTest connection failure and a fresh simulator retry.
A new reader checked one [Search](features/search.md) path: studio lookup
through detail and back, not discovery, music or cross-server merging.
With the shorter guide, a fresh reader reached [Watchlist](features/watchlist.md)
feedback in roughly 115 documentation lines. The [Subtitles](features/subtitles.md)
check exposed a stale test: it assumed a direct button without loading tracks.
The corrected iPhone check passed across five capability combinations.
These checks don't prove remote delivery, rendered timing or other platforms.
Defer new platforms until the final review.

## Working agreement

Pilot one representative example, review it with the maintainer, then automate
repeatable work in small batches. Verify behavior throughout. At each check-in,
update the status above with the next decision and link to evidence and gaps.
Wait for agreement before scaling a pilot or advancing to the next phase.
Adapt the tools as needed; these are principles, not permanent agent rules.

## Phases

1. **Map.** Start with user goals. Record prerequisites, entry points, repeatable
   steps or commands, expected outcomes and shared dependencies. Run a real
   journey now. Separate intended behavior, observations and untested paths.
2. **Simplify.** Check comments, documentation and workarounds against intent
   and evidence. Preserve non-obvious reasons. Flag possible regressions rather
   than rewriting expectations to match the app.
3. **Strengthen.** Give shared decisions one owner while respecting platform
   presentation and provider capabilities. Prevent recurring mistakes through
   existing APIs, types or automated checks before adding instructions.
4. **Verify.** Expand coverage across entry points and failure cases. Capture
   the action, visible result and relevant side effects. Show that a known
   failure trips the check. Model complex transitions where useful.
5. **Sustain.** Update affected entries alongside behavior changes. Automate
   targeted reruns and periodically exercise the map against the running app.
   Keep checks that catch meaningful drift.

## Phase 1 pilot

Start with [Continue Watching](features/continue-watching.md) and its shared
[Watch History](features/watch-history.md) rules. Use Search,
Live TV, Profiles, Subtitles and Watchlist to check whether the same short
format works for different journeys. Map current behavior, not proposed rewrites.

For each entry, check related settings and other screens that use the feature
before choosing a representative test. A single test is not the feature scope.

Trace Continue Watching from Home, details and the player. Identify who decides
which items appear, where playback resumes and what removal means. Compare
platforms, profiles, media providers and trackers, including conflicting or
missing progress. For example, resume a paused item, stop at a new position,
then check the row and the expected server or tracker update on a test account.
Report which paths ran, which were blocked and what remains untested.

Use Lauren Tan's [feature map approach](https://youtu.be/O_zcc6Xl12g?t=613)
and pstack skills for [creating verification journeys][create],
[preventing repeat mistakes][structure] and [maintaining the map][maintain].
Use Plozz's existing [device tools](agent-device-debugging.md) and
[test runners](testing-policy.md) in place of Cursor-specific steps.

**Cleanup:** At the final review, keep the living feature map, useful checks
and verified guidance in their normal homes. Delete this plan and any links to it.

[create]: https://github.com/cursor/plugins/blob/af458a9b16b38f5777f6961c27cd628910380dfa/pstack/skills/create-verification-skill/SKILL.md
[structure]: https://github.com/cursor/plugins/blob/af458a9b16b38f5777f6961c27cd628910380dfa/pstack/skills/principle-encode-lessons-in-structure/SKILL.md
[maintain]: https://github.com/cursor/plugins/blob/af458a9b16b38f5777f6961c27cd628910380dfa/pstack/skills/maintain-verification-skill/SKILL.md
