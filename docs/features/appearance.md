# Appearance

Make Plozz easier to read and browse. Set a shared look, then adjust
individual screens without changing everything else.

## Sub-features

- `appearance-theme` Choose a theme, gradient backgrounds and how to use Liquid Glass where supported.
- `appearance-icon` Choose the Plozz icon or the logo shown during Mac setup.
- `appearance-circadian` Warm and dim the whole app on a schedule or keep the tint on.
- `appearance-cards` Change card style and size, and how cards look when focused on Apple TV.
- `appearance-labels` Show or hide labels by default and override that choice for individual views.
- `appearance-indicators` Choose watch indicators, unwatched episode counts and progress bars independently of labels.
- `appearance-artwork` Choose which images to show in different views with [Metadata, Artwork & Logos](artwork-and-logos.md).
- `appearance-layout` Arrange Home rows, change the featured area and choose what appears on cards and detail pages.
- `appearance-spoilers` Hide revealing artwork or information about episodes you haven't seen.

## How to get to it (user POV)

During [profile setup](profiles.md#set-up-a-profile), preview a theme on
**Theme for this profile**. On iPhone, iPad and Mac you can also toggle
**Gradient Backgrounds** here. On Apple TV, the next step lets you choose
a [navigation style](navigation.md).

To change the look later, open **Settings → Appearance**.
Look under **Theme**, **Cards** or **Artwork**. On Mac these are sections
in the same pane. In **Cards**, look for **Display Size** and **Customize
labels** (**Card labels** on Mac).

**Plozz logo** changes the Home Screen icon on Apple TV, iPhone and iPad.
On Mac it changes the logo during setup, not the Finder icon.

To [edit Home](home.md#edit-home), use **Settings → Customize Home** on Apple TV or
**Settings → Edit Home** on iPhone, iPad and Mac. Some choices belong to
the feature, like [Continue Watching](continue-watching.md) playback details,
**Ratings & spoilers** or [subtitle styling](subtitles.md).

### Circadian Mode

**Settings → Appearance → Circadian Mode** warms and dims Plozz, from
Home and menus to the video itself. Choose **Auto** to follow sunset
and sunrise in a selected location, **Manual** to set your own hours or
**Always On**. Adjust warmth, dimming and how gradually the tint fades.

On Apple TV, iPhone and iPad, you can also adjust Circadian Mode from
the [video player](video-player.md#audio-and-picture). Changes apply to
this profile on this device, not just the current movie.

### Spoiler protection

In **Settings → Ratings & spoilers**, turn on **Protect unwatched episodes**
and choose **Blur Thumbnail** or **Placeholder Art**. Once you start an
episode, its artwork can return while its title and summary stay hidden
until you finish.

**Hide ratings until watched** is separate. On Apple TV, iPhone and iPad,
select blurred ratings on a title’s details to reveal them.

## Driving it with Plozz

Preconditions: Use a new test profile for setup. For card changes, pick
a populated Home row and a library grid. Note the current **Display Size**
and keep the window size and orientation fixed.

During setup, pick a visibly different theme. The page itself should
change, not just the selected swatch. Finish setup and check that Home
uses the same theme. On Apple TV, also check the navigation style you chose.

For **Circadian Mode**, compare Home with the setting off and **Always On**
at high warmth. Start a muted video. Change warmth in the player on
Apple TV, iPhone or iPad, or in Appearance on Mac. Check that both the
video and Home reflect the change. Restore your settings.

For spoilers, compare an unstarted episode with a finished one. Only
the first should have protected artwork. Change the ratings switch and
check that the artwork choice stays put.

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

With [iCloud Sync](sync-and-recovery.md) on, change just the unwatched
episode badge style. Check the same series on another open device, then
change it back there. Each device should keep its own **Display Size**.

With **Unwatched** indicators and [tracker-only history](watch-history.md),
compare an unstarted show with one where you've watched regular episodes.
Only the unstarted show should have a corner flag, even when the tracker
doesn't know the episode total. Watching just a special doesn't start the series.

On Apple TV, the [remote check](../../.github/skills/plozz-verification/tv.md)
below covers changing labels and restoring the preset, not card dimensions.

```bash
tools/xcbuild.sh tvos -scheme PlozzHomeFixtureTests test \
  -only-testing:PlozzHomeRemoteTests/ViewCustomizationRemoteTests/testLabelsToggleValuesAndReselectingDefaultRestoresMixedBehavior
```

## Gotchas

- Circadian Mode can be enabled without a visible tint outside scheduled hours.
- Check the active [profile](profiles.md), device and any per-view override
  before comparing screens. **Use default** inherits a choice; **Off** doesn't.
- System accessibility settings can reduce transparency or motion. The
  same preference need not produce identical effects on every device.
