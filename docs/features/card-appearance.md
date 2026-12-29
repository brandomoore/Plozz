# Card Appearance

**Goal:** Choose which labels and playback indicators appear on cards without
changing watch history.

**Route:** Settings → Appearance → Cards. Open **Customize labels** and find
[Continue Watching](continue-watching.md). **Use default** inherits the label
setting; **On** or **Off** overrides it for that row.

**Check:** Turn labels off, then open Edit Home → Continue Watching. Confirm
Labels is Off there too. Switch from Poster to Artwork + logo; labels should
stay hidden. Turn them back on here and check the same choice in Cards.

**Progress:** On a paused title, choose **Progress only** in Continue Watching.
Turn **Show progress bars** off in Cards. Expect neither the detailed overlay
nor a bar. Turn bars back on and confirm the bar returns without changing
labels or the unwatched episode count setting.

**iPhone fixtures:**

- `SettingsInteractionTests/testContinueWatchingLabelsShareTheAppearanceOverride`
- `SettingsInteractionTests/testProgressBarsUseNativeIndependentToggleAndSurviveNavigation`
