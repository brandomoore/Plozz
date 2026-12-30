# Swift and SwiftUI guidelines

Follow [module ownership](../.github/CONTRIBUTING.md#architecture). Give a
new model its own file unless related values form one vocabulary. Don't
change deployment targets, language mode or tools versions in feature work.
Ask before adding frameworks. `tools/ratchet-guard.py` keeps known shortcuts,
such as `AnyView`, fixed fonts and timed delays, from spreading.

## Swift

- Follow [state management](state-management.md) for observable models,
  tasks and lifecycle. Document any unrecoverable boundary that requires
  a force unwrap or `try!`.
- Prefer `URL.documentsDirectory`, `appending(path:)` and
  `localizedStandardContains` for user-entered filters. Use `FormatStyle`
  for dates and numbers and [localized resources](localization.md) for
  copy. Keep `String(format:)` for technical formats and diagnostics.
- Explain invariants and tradeoffs in comments. Refer to the formatter
  rather than quoting its output. Test exact wording at its owner or where
  rendering it is the contract. Use named expectations and shared fixtures
  in the `Tests/` support modules for repeated scenarios.

## Views

- Reuse [CoreUI](../Sources/CoreUI/README.md) controls, metrics and native
  focus and navigation adapters. Don't size from `UIScreen.main.bounds`
  or add fixed font sizes, padding or spacing. Use semantic system type or
  `PlozzTypography`, including for digits. Subtitles and their samples use
  the viewer's chosen face.
- For loading states use [reserved space](page-loading-scaffold.md#reserve-space)
  with `PlozzReservedPlaceholder`.
- Prefer `Button` unless tap count or location matters. Use two-parameter
  `onChange`, `scrollIndicators(.hidden)` and native scroll positioning
  where available. Prefer layout primitives over `GeometryReader`.
- Extract complex or reusable views into structs. Reserve `AnyView` for
  documented type-erasure boundaries. Add `#Preview` where the view renders
  alone or identify a hosted fixture. Use `ImageRenderer` for
  SwiftUI output and native renderers for UIKit surfaces.

## Settings copy and placement

Start with a label and value. **Use Cellular** needs no subtitle.

| What the viewer needs | Where to explain it |
| --- | --- |
| Compare choices | Beside each choice, or in the row if only the current value matters. Keep engine tables out of pickers. |
| Understand a standalone setting or related group | In the mobile `SettingsSectionGroup` footer, only while relevant. |
| Recover a disabled control among unrelated rows | With that control, using `SettingsDescribedControl` for a second line. On TV use the detail pane or form. |
| Decide whether to consent or accept a consequence | Before the action. Keep the watch-progress warning with **Disc playback** and the diagnostics disclosure above sharing controls. |

On tvOS use `.labeledControl()` when a toggle already names the setting.
Don't add padding to disclosure labels inside `SettingsFormButtonStyle`;
the style owns the insets even when focused.

## Hero continuity

Apply the [Home and tab invariants](../AGENTS.md#hero-and-navigation-continuity).
Don't flash a text title while resolving the logo. Reuse the displayed
wordmark on entry when subject, profile and artwork policy match, without
waiting for discovery. On mobile reuse the page's cached logo on reopen.
Keep the schedule badge with the settled title so a late logo can't move it.
