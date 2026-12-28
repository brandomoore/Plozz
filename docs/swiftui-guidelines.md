# Swift and SwiftUI guidelines

This document is the repository-specific version of the usual Swift/SwiftUI
agent guidance. The source of truth for the supported OS versions and toolchain
is `Package.swift`, `project.yml`, and CI.

## Repository layout

```text
App/Plozz/              tvOS app shell
App/PlozziOS/           iOS app shell
Sources/CoreModels/     pure domain models, policies, protocols
Sources/CoreNetworking/ HTTP, endpoints, secret-safe logging
Sources/CoreUI/         shared presentation and environment keys
Sources/Provider*/      provider clients and MediaProvider conformers
Sources/Feature*Core/   feature state models, coordinators, pure logic
Sources/Feature*/       SwiftUI views for that feature
Sources/AppRuntime/     process-scoped services and lifecycle
Sources/AppShell/       tvOS composition root
Sources/AppShelliOS/    iOS composition root
Tests/<Module>Tests/    module tests
Tests/TestSupport*/     shared fixtures, harnesses, network doubles
docs/ tools/
```

- Shared behavior belongs in `CoreModels`, a `Feature*Core`, or `AppRuntime`.
  App shells stay thin.
- One primary model per new file. Tightly related value types that form a single
  vocabulary may share it; do not split unrelated legacy files just for style.
- Views belong in `Feature*`; view models, coordinators, and policies belong in
  `Feature*Core`.
- Tests mirror the module, and shared fixtures live in `TestSupport*`.
- `project.yml` and `Package.swift` are authoritative. Never commit the
  generated Xcode project.

## Swift

- Use `@Observable` for new shared state. New UI-facing observable models must be
  `@MainActor` unless they are intentionally background services or actors.
- Use `@State` for ownership, `@Bindable` for bindings, and `@Environment` for
  passing shared dependencies.
- Prefer Observation over new `ObservableObject`/`@Published` models. Retain
  framework-required Combine/ObservableObject bridges at the adapter boundary.
- Prefer async/await and structured concurrency. Own and cancel unstructured
  tasks; retain GCD only where an API or measured native ordering requires it.
  Use `Task.sleep(for:)`, and respect cancellation.
- Avoid force unwraps and force `try` except at documented unrecoverable
  boundaries.
- Use modern Foundation where it fits: `FormatStyle` for user-facing dates and
  numbers, `URL.documentsDirectory`, `appending(path:)`, and
  `localizedStandardContains` for user-entered filtering.
- Follow `docs/localization.md` for user-facing formatting, including localized
  plural/placeholder conventions. Technical encodings and diagnostics may use
  `String(format:)`.
- Do not introduce third-party frameworks without asking first.
- Never commit secrets.

## SwiftUI

- Prefer modern SwiftUI APIs within the supported availability gates; preserve
  established native navigation/focus wrappers instead of replacing them for style.
- Use the two-parameter `onChange` variant.
- Use `Button` instead of `onTapGesture` unless tap location/count is required.
- Use `scrollIndicators(.hidden)` and modern ScrollView positioning APIs where
  they fit.
- Do not use `UIScreen.main.bounds` or add new hard-coded font sizes, padding, or
  stack spacing. Use the shared theme and metrics.
- Keep interface text and digits in the standard system face. Use native
  semantic text styles or `PlozzTypography` rather than choosing a typeface
  in a view. Subtitles and their picker samples use the viewer's chosen face.
- Prefer dedicated `View` structs for complex or reusable subviews. Small,
  single-use private computed fragments are acceptable.
- Avoid new `AnyView` unless a documented type-erasure/module boundary requires
  it.
- Use `ImageRenderer` for SwiftUI output and UIKit renderers for UIKit surfaces;
  select the renderer that preserves the actual platform rendering contract.
- Avoid `GeometryReader` when a newer layout primitive works. Do not refactor
  existing uses gratuitously.
- Add `#Preview` where the target is previewable and the view renders in
  isolation. tvOS-only or fixture-dependent views may document the hosted
  fixture instead.
- Move view logic into view models or coordinators. Views register, render, and
  call typed actions.

### Settings copy and placement

Start with the label and current value. **Use Cellular** needs no subtitle.
Add text only if it helps someone choose, act, or understand a consequence.
Place it by what it explains, not by the number of rows:

| If the text explains… | Put it… |
| --- | --- |
| Which value is selected, or how individual choices differ | In the row for the current value, or beside each choice when people need to compare them. Don't repeat the same information in a footer. |
| A standalone preference or several related controls | Below the mobile `SettingsSectionGroup`, in its footer. **Video upscaling** explains Automatic only while it's selected; **Downloads → Speed** explains the background limit only when a cap is set. |
| One control among unrelated rows | With that control, using `SettingsDescribedControl` if it needs a second line. Keep a disabled row's recovery instruction there, not below other settings. On Apple TV, keep help with its setting in the detail pane or form. |
| A material consequence or a request for consent | Where someone can read it **before** deciding. Keep the disc-menu watch-progress warning with **Disc playback** and the diagnostics disclosure before the share buttons. |

On tvOS, a toggle that names the whole setting is its own label. Use
`.labeledControl()` rather than repeating it as a section heading. For example,
**Remember series version choices** needs one toggle, not a second “Remember per series” label.
Keep disclosure labels padding-free when `SettingsFormButtonStyle` supplies the row
insets; their text should align with the toggle above, focused or not.

Keep engine eligibility tables in the [playback reference](playback-engines.md),
not in a picker. For a visual comparison, Apple's [iPad Multitasking & Gestures](https://support.apple.com/en-us/111788)
puts mode descriptions beside the choices and gesture instructions below the switches;
[Charging](https://support.apple.com/en-us/108055) shows a footer for a single switch.

### Hero continuity

Hero animation is about continuity, not decoration. Keep these rules shared
between Home and detail:

- **One wordmark reveal.** Do not let a text title appear first and then swap
  for a logo. Home crossfades its resolved wordmark without gating Play/Watchlist.
  A ready wordmark leads the mobile detail entrance. If it arrives later,
  fade in the logo itself without replaying the entrance.
  Reuse Home's displayed wordmark on detail entry when subject, profile and
  artwork policy still match; discovery ownership must not delay that handoff.
  On mobile, also reuse the same detail page's cached wordmark on a row reopen.
  Show a ready schedule badge with the title, or after a genuinely late logo
  finishes fading so the visible badge never moves to accommodate the logo.
- **Home slides stay opaque.** A carousel slide whose artwork is already loaded
  must not fade when the slide changes or while the page is pulled. An
  opacity animation tied to `backdropResolved` on every slide causes dimming and
  black flashes during pull.
- **Ready detail artwork stays immediate.** Native navigation, including the
  zoom from a poster or Home hero, is the mobile entrance. Text, controls and
  rows do not run a second entrance. Only missing artwork gets an arrival fade.
  See [detail and playback](feature-home/detail-and-playback.md)
  for backdrop, reflection and Reduce Motion behavior.
- **Reserve async action slots.** A trailer button (or any action resolved after
  first paint) must reserve its final size from the start, or Play shifts when
  it arrives.
- **Landscape seeds only.** Never seed the landscape detail hero with a portrait
  poster; scaling it to fill and later swapping in the backdrop reads as the
  hero resizing.
- **Scope navigation requests.** A request owned by one tab must be observed only by that tab's navigation
  stack. Other tabs must keep their pushed pages and scroll positions.

See [page loading scaffold](page-loading-scaffold.md#hero-stages) for the
loading/reveal side of the same surfaces.

## State and lifecycle

For cross-screen state coordination, follow [state management](state-management.md):

- a pure policy/profile for platform differences,
- a named coordinator/state machine for decisions,
- root injection and surface registration,
- a deterministic harness with a fake clock,
- tests for each platform profile.

Do not add ad-hoc foreground/background refresh logic to view bodies.

### Never hide a transient state behind a wall-clock delay

A loading affordance must be chosen from **known state**, not from "has it been
long enough". Delays are untestable (they depend on network and device speed),
they behave differently on the same build, and they turn a deterministic rule
into a threshold nobody can verify. Two concrete cases:

- The Home skeleton paints only when no snapshot exists to restore
  (`hasPersistedSnapshot == false`); it is not armed after N milliseconds.
- The detail episode rail paints its skeleton only when the viewer explicitly
  switched season (`hasExplicitSeasonSelection`) and those episodes are not in
  hand yet. A page's first load holds the rail's geometry and fills it in place.

Both of these previously shipped with `Task.sleep` graces (250 ms, 2 s, 6 s).
Each one produced a measured failure that a state rule does not: the skeleton
still appeared whenever the real fetch outran the delay. If a transient state
needs to be hidden, hide it while the *data* says it is provisional, not while a
timer says so.

### Reserve geometry with `PlozzReservedPlaceholder`

Loading placeholders do two different jobs, and conflating them causes reflow:
reserving the final space, and signalling that work is happening. Use
`PlozzReservedPlaceholder` (`CoreUI`) instead of writing the rule per view:

```swift
PlozzReservedPlaceholder(isPending: episodes == nil, revealsPlaceholder: seasonChanged) {
    EpisodeSkeletonRail()      // must be the real card height
} content: {
    EpisodeRail(episodes)
}
```

`isPending` decides whether the placeholder is **laid out** — so the page never
jumps when content lands. `revealsPlaceholder` decides only whether it is
**painted** — so a first load does not flash a skeleton the viewer never asked
for. Both are state, never time.

This came from the detail page: the episode rail painted its skeleton on every
open (a flash), and when that was suppressed the rail reserved no height at all
and the cards pushed the page down (a reflow). Reserving without revealing fixes
both. Use it for known content geometry, not optional recommendations whose existence
and count are unknown. Related titles render only actual entries, below cast.

## Tests

- Use named constants or shared fixtures for repeated test values, thresholds,
  surface IDs, item IDs, and expected actions.
- Keep shared fixtures in `TestSupport*`; do not copy them per target.
- Keep formatting assertions at the formatter's boundary, plus independent
  integration assertions where rendering the correct value is the contract.
- Do not derive an expected value from production code when the production
  behavior is what the test is verifying; use an independent named constant in
  that case.
- Unit tests cover decisions; hosted tests cover rendering, focus, lifecycle
  delivery, and SwiftUI task ownership that a pure harness cannot exercise.

## Comments

- Comments explain why, invariants, and tradeoffs.
- Do not duplicate current formatted output in comments. Name the owner instead,
  for example `MediaItem.seasonEpisodeLabel`.
- Keep literal examples in the owner's documentation or test.
- A shared format change should update the owner and its test, not dozens of
  unrelated comments/tests.

## Pull requests and tools

- Keep the diff focused. Do not update unrelated comments just to restate a new
  value.
- Use `tools/generate-project.sh`, and never commit `Plozz.xcodeproj`.
- Run the smallest covering checks with `tools/run-tests.sh` or
  `tools/test-fast.sh`; do not use `swift test` for this package.
- Run SwiftLint if it is configured for the checkout.
- Follow the issue-reference and TestFlight trailer rules in
  [CONTRIBUTING](../.github/CONTRIBUTING.md).

## Not imported from generic guidance

- A generic `Sources/Features/...` tree.
- SwiftData rules; this repository does not use SwiftData.
- “Every view file must include `#Preview`.”
- “Never use `String(format:)`.”
- “Never use UIKit.”
- “Never use computed properties for subviews.”
- Any change to deployment targets, package tools version, or language mode in
  feature work.
