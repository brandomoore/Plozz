# CoreUI

## Responsibility

CoreUI owns shared SwiftUI controls, native focus and presentation adapters,
and artwork loading. Keep provider clients, routing decisions and preference
writes in the caller. For example, inject `mediaItemActionHandler` and
`mediaItemNavigator` rather than building a menu for each server.

`SharedRendering` owns the portable palette and rail sizing math. Use
`PlozzMetrics` for platform geometry and `PlozzTypography` for shared text
styles and scale composition. On tvOS, `plozzHeroBaseTextScale` already
includes Dynamic Type. Don't multiply it in again when sizing hero text.

## Choosing a component

Start from a similar screen on the target platform. Reuse the component
that owns the surface, not just its current fill color.

| Job | Use |
| --- | --- |
| Render a `LoadState` with retry | `ContentStateView` |
| Reserve space for pending content | `PlozzReservedPlaceholder`; `SkeletonCardView` for a loading card |
| Show a failure | `InlineErrorMessage` in context, `RecoveryScreen` for a page of recovery actions |
| Style a native button | `.plozzActionButton()` or `.plozzInlineActionButton()`; `ActionProgressIcon` keeps the icon's space while busy |
| Make a full-width mobile action | `.plozzPageActionLabel()` on the label and `.plozzPageActionButton()` on the button |
| Add a scrolling mobile header | `PlozziOSPageHeader` with `.plozziOSPageAction()` on each button or menu. The header supplies horizontal insets and action spacing. |
| Paint a page or present a dialog | `AppBackground` for a page; standard `plozzSheet` already owns its backdrop |
| Group choices, including picker rows | `SettingsSectionGroup` for Settings; `.settingsGroupSurface(cornerRadius: MobileSettingsMetrics.groupCornerRadius)` for a custom mobile group, as in [Downloads](../AppShelliOS/PlozziOSDownloadsView.swift) |
| Frame media or a native Mac card | `.plozzFramedMediaCard` for framed artwork; [MacCardSurface](../AppShellMac/MacAppearancePreferences.swift) for Mac cards |
| Show a media rail | `MediaRowView` for standard cards; `MediaRowScroll` for custom content with focus clearance |
| Lay out a mobile Home rail | `PlozziOSHomeRailLayout`, `PlozziOSMediaSection` and `PlozziOSMediaRailScroll` |
| Browse a whole Home row | `BrowseRowHeading` on touch, `MediaRowBrowseCard` on tvOS |
| Sort or filter results | `BrowseQueryControls` with `BrowseSortMenu` and `BrowseFilterMenu` |
| Show a poster or landscape card | `PosterCardView`; use `artworkOnly` inside a larger control |
| Offer actions on a media item | `.mediaItemContextMenu(for:)` or `MediaItemEllipsisMenu` |
| Compose a hero | `HeroBackdropLayer`, `HeroLogoArtwork` and `HeroActionRow` |
| Combine ratings and format badges | `DetailHeaderMetadataRow`; `MediaBadgeRow` for badges alone |
| Offer playback | `PlayResumeButtonLabel` for the button; `resumePrompt` for Resume or Start Over |
| Choose a media version | `MediaVersionPicker` for the picker, `MediaVersionChoiceRows` for an embedded iOS list, `MediaVersionChoiceButton` for one option |
| Build a mobile Settings page | `SettingsPageList` or `SettingsPageScroll` with `SettingsSectionGroup` |
| Add a field or explain a control | `SettingsInputRow` for the field; `SettingsDescribedControl` keeps help with its control above the separator |
| Pick a Settings value | `.settingsMenuPicker()` on a `Picker`, `SettingsControlMenu` for a custom mobile menu, `SettingsStepper` for ordered stops |
| Toggle a setting | `Toggle` with `SettingsSwitchToggleStyle`; `FocusGatedSwitch` when tvOS focus must be gated |
| Reorder without hiding items | `LiftableReorderList` with `allowsHiding: false` |
| Label a discovered server | `ServerDiscoveryRow` inside a button. Omit the disclosure chevron for in-place selection. |
| Show a sign-in code or collect a PIN | `ConnectionCodeView` for display, `PINEntryScaffold` for input |

See the [SwiftUI guidelines](../../docs/swiftui-guidelines.md) for Settings
copy and hero continuity, and the [page loading scaffold](../../docs/page-loading-scaffold.md)
for loading order and reveals.

## Selection and navigation

- On iOS and iPadOS, `PosterCardView` supplies the label, not the tap.
  Wrap it in a button or link. Use `MediaArtworkZoomButton` for an action
  or `MediaArtworkZoomLink` for a destination. On tvOS, the card already
  owns focus and selection.
- A mobile `SettingsSectionGroup` occupies one `List` cell. A `NavigationLink`
  can steal taps from a sibling picker. Use `SettingsPageLink`, which uses
  a button and `navigationDestination` on mobile.
- Let the host choose `isCompact` for `PINEntryScaffold`. Near the Settings
  column's width limit, `ViewThatFits` can alternate layouts and freeze PIN entry.
- In a tvOS `SettingsPageStack`, mark the first content control with
  `.settingsPageEntryFocus()` rather than forcing focus on every appearance.
  Use `settingsPageBackConfirmation` for unsaved edits. It covers both
  header and remote Back. `SettingsPageDismiss` bypasses confirmation, so
  call it only after saving or confirming discard.
- For deferred tvOS adjustments, check `cancelled` in `onEditingEnded`.
  Focus loss, disappearance and app deactivation cancel a held adjustment.
  Don't save the pending value as if the viewer released the arrow.

## Artwork and rails

- Use `MediaArtworkSource` with the area's `ArtworkPresentationPolicy`
  and pass its references, policy and fallback to `FallbackAsyncImage`.
  Pass `source.itemIdentity` as `pinIdentity` even when the reference list is empty.
  Otherwise two posterless titles can share the first title's fallback.
- Pass `ArtworkReference` through intact. Network-share cache entries depend
  on the account and credential revision. For URL loads, `ArtworkSession.data(from:)`
  also handles authenticated artwork and local profile photos.
- Use `ArtworkImageCache` for decoding. Synchronous ImageIO work in detached
  tasks can exhaust the tvOS cooperative thread pool and stall even timeouts.
- For spoiler placeholders, use `protectedSeriesArtworkReferences`. Jellyfin
  can put the episode still in both `posterURL` and `backdropURL`. If text
  is hidden and the series title is missing, don't substitute the episode title.
- A network share can supply `resumePosition` before it knows the duration.
  Don't require a progress fraction to offer Resume.
- For custom horizontal pagination, use `loadingMoreOnScroll` rather than
  the last card's appearance. Pass `trailingPlaceholderWidth` so inserting
  skeletons doesn't restart the request that created them.

## tvOS hosting and focus

- When hosting SwiftUI grid content in UIKit, read `isEnabled` on the host
  and pass it to `copyHostedPresentation(from:isEnabled:)`. Reading it only
  inside the hosted transform can miss a focus change before first render.
- On A8 and A10X devices running tvOS 26, UIKit samples the first alpha mask
  when poster focus starts or refreshes. Keep the silhouette and final image
  assignments synchronous in `NativePosterImageView` or corners can lift square.
  Don't clip the lifted image to its resting frame.
- Use `.videoCardFocusSurface()` for live video. To move a workspace between
  inline and full screen without rebuilding it, put state and focus owners
  inside `RetainedFullscreenWorkspace` and inject app models there.
  Ignore disappearance during `isTransferring` only while playback is active
  and authorized. Before presenting a player, wait for `isHostingFullscreen`
  to clear. `isPresented` changes before UIKit finishes dismissing the workspace.
