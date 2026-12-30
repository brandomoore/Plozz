# Appearance

Make Plozz easier to read and browse. Set a shared look, then adjust
individual screens without changing everything else.

## Sub-features

- `appearance-theme` Choose a theme, gradient backgrounds and how to use Liquid Glass where supported.
- `appearance-cards` Change card style and size, and how cards look when focused on Apple TV.
- `appearance-labels` Show or hide labels by default and override that choice for individual views.
- `appearance-indicators` Choose watch indicators, unwatched episode counts and progress bars independently of labels.
- `appearance-artwork` Choose which images to show in different views with [Metadata, Artwork & Logos](artwork-and-logos.md).
- `appearance-layout` Arrange Home rows, change the featured area and choose what appears on cards and detail pages.
- `appearance-spoilers` Hide revealing artwork or information about episodes you haven't seen.

## How to get to it (user POV)

Open **Settings → Appearance** from your [navigation](navigation.md).
Look under **Theme**, **Cards** or **Artwork**. On Mac these are sections
in the same pane. In **Cards**, look for **Display Size** and **Customize
labels** (**Card labels** on Mac).

To change Home itself, use **Settings → Customize Home** on Apple TV or
**Settings → Edit Home** on iPhone, iPad and Mac. Some choices belong to
the feature, like [Continue Watching](continue-watching.md) playback details,
**Ratings & spoilers** or [subtitle styling](subtitles.md).

## Driving it with Plozz

Preconditions: Pick a populated Home row and a library grid. Note the
current **Display Size** and keep the window size and orientation fixed.

Choose a larger size in **Cards**. Return to the same row and grid. The
cards should be larger, with fewer columns where space requires it. Reopen
Settings and restore the original size. Compare the actual cards both ways,
not just the preview.

Change labels for **Episodes**. Check the episode cards on a show and
the same setting under **Movie & show details**. Related titles and Extras
should keep their own choices. Restore the original setting.

Toggle **Show progress bars**. Compare a partially watched movie and a
series with unwatched episodes. The bar should change without changing
the episode count. Reopen Cards to check the choice persisted, then restore it.

On Apple TV, the [remote check](../../.github/skills/plozz-verification/tv.md)
below covers changing labels and restoring the preset, not card dimensions.

```bash
tools/xcbuild.sh tvos -scheme PlozzHomeFixtureTests test \
  -only-testing:PlozzHomeRemoteTests/ViewCustomizationRemoteTests/testLabelsToggleValuesAndReselectingDefaultRestoresMixedBehavior
```

## Gotchas

- Check the active [profile](profiles.md), device and any per-view override
  before comparing screens. **Use default** inherits a choice; **Off** doesn't.
- System accessibility settings can reduce transparency or motion. The
  same preference need not produce identical effects on every device.
