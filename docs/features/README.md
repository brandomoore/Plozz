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
| [Search](search.md) | Find a movie by studio and return to the same query |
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

Follow the page's route in the app. For automation, use the
[platform controls and commands](../agent-device-debugging.md#warm-ui-sessions)
and [test runners](../testing-policy.md). Mute playback. Check the action,
the visible result and any external change at its destination.

Keep [evidence](../screenshots.md#feature-review) with the run. Record the
feature, platform, entry point, data source and observed result. Mark blocked
or untested paths explicitly. A simulated check doesn't prove live delivery,
and one platform's result doesn't verify another.
