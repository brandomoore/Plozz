# Plozz foundations (temporary plan)

**Next check-in:** Confirm the phases before starting the Continue Watching
pilot. No implementation has started. Defer new platforms until the final review.

## Working agreement

Pilot one representative example, review it with the maintainer, then automate
repeatable work in small batches. Verify behavior throughout. At each check-in,
update the status above with the next decision and link to evidence and gaps.
Wait for agreement before scaling a pilot or advancing to the next phase.
Adapt the tools as needed; these are principles, not permanent agent rules.

## Phases

1. **Map.** Describe what users can do, how to reach it, what proves it works,
   and which shared behavior it relies on. Mark unknowns rather than inferring
   support from code or tests alone.
2. **Simplify.** Check comments, documentation and workarounds against current
   behavior. Remove misleading guidance and preserve non-obvious reasons.
3. **Consolidate.** Give shared decisions one owner. Keep platform presentation
   and provider capabilities distinct. Prefer existing modules and enforceable
   boundaries over new packages or prose.
4. **Verify.** Connect the map to repeatable user journeys, regression tests
   and visual evidence. Model complex transitions where useful. Distinguish
   observed results from untested combinations.
5. **Sustain.** Make it easy to rerun affected journeys and detect stale map
   entries. Keep only checks that help maintainers catch meaningful drift.

## First pilot: Continue Watching

Trace the user journey from Home, details and the player. Identify who decides
which items appear, where playback resumes and what removal means. Compare
platforms, profiles, media providers and trackers, including conflicting or
missing progress. Separate intended differences from unexplained ones. Review
one map entry and its evidence before mapping the rest of Plozz.

Reference: Lauren Tan's [feature map approach](https://youtu.be/O_zcc6Xl12g?t=613)
and pstack's [creation](https://github.com/cursor/plugins/tree/main/pstack/skills/create-verification-skill)
and [maintenance](https://github.com/cursor/plugins/tree/main/pstack/skills/maintain-verification-skill)
skills.

**Cleanup:** At the final review, keep the living feature map, useful checks
and verified guidance in their normal homes. Delete this plan and any links to it.
