# Plozz foundations (temporary plan)

Make Plozz easier to understand, harder to implement incorrectly and easier
to verify. Prefer observable evidence over assurances. Keep the process simple.

**Phase 1 check-in:** Review [the product index](features/README.md) and
the three pilot maps before expanding. A studio lookup passed while the
Search page still missed most of the feature. Judge scope against the
product, not the number of passing cases. Compare the [platform checks](../.github/skills/plozz-verification/SKILL.md#choose-drivers)
for each map; none covers the whole journey. Examples and unlinked areas
remain unmapped. Defer new platforms until the final review.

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

Compare [Continue Watching](features/continue-watching.md), [Search](features/search.md)
and [Subtitles](features/subtitles.md) against Lauren Tan's [feature map approach](https://youtu.be/O_zcc6Xl12g?t=613).
Use the [maintenance skill](../.github/skills/maintain-plozz-verification/SKILL.md)
for the source review, live checks and upstream references.

**Cleanup:** At the final review, keep the living feature map, useful checks
and verified guidance in their normal homes. Delete this plan and any links to it.
