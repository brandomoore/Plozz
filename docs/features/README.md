# Plozz feature map

Pick a user goal. Each page describes how to reach it and what to observe.
Share one entry across iPhone, iPad, Apple TV and Mac. Note differences where
they change the route or expected result. These are recipes, not test results.
Keep related settings with the goal they serve. When a rule affects several
features, explain it once and link to it from the other journeys.

| Feature | User goal |
| --- | --- |
| [Continue Watching](continue-watching.md) | Resume or dismiss a title and customize the row |
| [Card Appearance](card-appearance.md) | Choose labels and watch indicators |
| [Artwork & Logos](artwork-and-logos.md) | Choose artwork sources and check logo fallback |
| [Watch History](watch-history.md) | Choose which history supplies progress and Next Up |
| [Search](search.md) | Find something to watch or listen to across servers, or browse Discover |
| [Live TV](live-tv.md) | Find channels and programs without losing the guide position |
| [Profiles](profiles.md) | Switch viewers without exposing a locked profile |
| [Subtitles](subtitles.md) | Select, adjust and turn off subtitles |
| [Watchlist](watchlist.md) | Save or remove a title and confirm list membership |

## Live test setup

Use the private test-account registry to select a dedicated profile, media
source and, when needed, a tracker authorized for the intended read or write.
Keep account details, credentials and private results out of Git. If a required
account is missing, report that path as blocked. Never substitute personal
history. See [tracker acceptance](../testing-policy.md#opt-in-tracker-acceptance).

## Run a check

Follow [plozz-verification](../../.github/skills/plozz-verification/SKILL.md)
for setup, evidence and cleanup. A simulated check doesn't prove live
delivery, and one platform's result doesn't verify another.

## Review a map entry

Describe the whole user goal before choosing a sample check. For example,
studio lookup is one way to use Search, not its purpose. Trace where people enter,
what decides the result, which settings change it and where the change
should persist. Note other surfaces and exceptions without duplicating
shared rules. Keep commands in the verification skill or linked procedures.

After pulling changes, compare the affected decisions with the map. Pick
two cases that should differ (for example, an empty feed and a failed fetch).
If the recipe would pass both with the same result, sharpen the check.

Before reusing the format, have a fresh reader find the journey unaided.
Compare their account with a separate code-only inventory. Run one path
and name what it **doesn't** prove. In a disposable copy, change a default,
a boundary or a setting's scope. Can a reviewer identify the mismatch from
source and explain the correction without seeing the original? If not,
fix the guidance and retry. A product failure is a finding, not a reason
to rewrite the expected behavior.
