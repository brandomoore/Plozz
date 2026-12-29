# Plozz feature map

Pick a user goal. Each page gives a route, an expected result and repeatable
iPhone checks. These are recipes, not a claim of platform parity.
Keep related settings with the goal they serve. When a rule affects several
features, explain it once and link to it from the other journeys.

| Feature | What the interaction test checks |
| --- | --- |
| [Continue Watching](continue-watching.md) | Movie cards open movie details; TV episodes open the series |
| [Watch History](watch-history.md) | Tracker-only mode hides and restores the cross-server sync preference |
| [Search](search.md) | Studio credit → movie → back to the same query |
| [Live TV](live-tv.md) | Find channels and programs, then restore the guide category |
| [Profiles](profiles.md) | Cancel a Plex PIN prompt without entering the profile |
| [Subtitles](subtitles.md) | Available sync controls retain their values on reopening |
| [Watchlist](watchlist.md) | The hero acknowledges a tap and reports a failed save |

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
reported `.xcresult` with the run, not in Git. For live checks use dedicated
test accounts, mute playback and verify external changes at the destination.
Record the device, source, observed result and any blocked or untested paths
separately. A fixture cannot prove server delivery or playback quality.
