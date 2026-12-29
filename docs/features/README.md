# Plozz feature map

Pick a user goal. Each page gives a route, an expected result and repeatable
iPhone checks. These are recipes, not a claim of platform parity.
Keep related settings with the goal they serve. When a rule affects several
features, explain it once and link to it from the other journeys.

| Feature | What the interaction test checks |
| --- | --- |
| [Continue Watching](continue-watching.md) | Movie and episode details, artwork choices and independent row controls |
| [Card Appearance](card-appearance.md) | Shared label overrides and independent progress bars |
| [Artwork & Logos](artwork-and-logos.md) | Artwork menus offer supported choices and preserve other views |
| [Watch History](watch-history.md) | Tracker-only mode hides and restores the cross-server sync preference |
| [Search](search.md) | Studio credit → movie → back to the same query |
| [Live TV](live-tv.md) | Find channels and programs, then restore the guide category |
| [Profiles](profiles.md) | Cancel a Plex PIN prompt without entering the profile |
| [Subtitles](subtitles.md) | Available sync controls retain their values on reopening |
| [Watchlist](watchlist.md) | The hero acknowledges a tap and reports a failed save |

## Live test setup

Use the private test-account registry to select a dedicated profile, media
source and, when needed, a tracker authorized for the intended read or write.
Keep account details, credentials and private results out of Git. If a required
account is missing, report that path as blocked. Never substitute personal
history. See [tracker acceptance](../testing-policy.md#opt-in-tracker-acceptance).

## Run a check

From the repository root, set `PLOZZ_SIM_ID` to an available iPhone simulator
UUID you control. Copy the page's `Class/testMethod` into `check`:

```sh
check=SearchKeyboardInteractionTests/testStudioOpensCreditedMovieWithoutTitleMatchAndKeepsQueryOnReturn
tools/xcbuild.sh ios -scheme PlozziOSInteractionTests test \
  -only-testing:PlozziOSInteractionTests/"$check"
```

These [native touch tests](../testing-policy.md) use a presentation host.
Check that the named test ran, not just that the build succeeded. Keep the
reported `.xcresult` with the run, not in Git. For live checks mute playback
and verify external changes at the destination.
Record the device, source, observed result and any blocked or untested paths
separately. A fixture cannot prove server delivery or playback quality.
