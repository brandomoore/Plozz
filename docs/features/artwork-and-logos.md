# Artwork & Logos

**Goal:** Prefer library or online artwork for a particular view without
changing other views. The [shared logo resolver](../../Sources/SharedRendering/LogoResolver.swift)
tries the preferred source first, then the alternative if available.

**Route:** Settings → Appearance → Artwork → Customize by view →
**Continue Watching rows**. Choose the source here; choose **Artwork + logo** in
[Continue Watching](continue-watching.md) to see the logo over the backdrop.

**Check:** Use a title with distinguishable library and online logos. Switch
the row's source and check the logo on Home and in the player panel. Confirm
the detail page still follows its own preference. With the preferred logo
missing or blank, check that the other source supplies the correct title's
logo. For episodes, look for the series logo.

**iPhone fixture** (settings menus only, not rendered logos):
`SettingsInteractionTests/testArtworkMenusShowOnlySupportedChoicesAndPreserveOtherRows`
