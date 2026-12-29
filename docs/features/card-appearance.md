# Card Appearance

**Goal:** Set shared defaults for card labels and watch indicators. Individual
features own their card layouts, such as [Continue Watching cards](continue-watching.md#continue-watching-cards).

**Route:** Settings → Appearance → Cards → Customize labels. **Use default**
inherits the label setting; **On** or **Off** overrides it for a specific view.

**Check:** Change labels for Episodes. Open Movie & show details → Customize
labels and confirm the same choice. Check that Related and Extras retain
their own settings. Restore the original choice.

**Indicators:** Toggle **Show progress bars** and reopen Cards. The choice
should persist without changing **Show unwatched episode count**. Compare a
partially watched movie and a series with unwatched episodes.

**iPhone fixtures:**

- `SettingsInteractionTests/testScreenCardLabelControlsShareCentralOverrides`
- `SettingsInteractionTests/testProgressBarsUseNativeIndependentToggleAndSurviveNavigation`
