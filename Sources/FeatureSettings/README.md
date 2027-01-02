# FeatureSettings

## Responsibility

FeatureSettings owns the Apple TV workspace and editors shared with iPhone
and iPad. The mobile and Mac shells own their Settings navigation. Edit the
existing settings models. Leave credential changes to the account and
tracker services.

See the [Settings journey](../../docs/features/settings.md),
[copy and placement](../../docs/swiftui-guidelines.md#settings-copy-and-placement)
and [TV workspace checks](../../.github/skills/plozz-verification/tv.md#settings).

Experimental [Sonos indicators](../../docs/features/settings.md#sonos) are
local to the Apple TV. Opening **Speaker** browses `_sonos._tcp` for
verified TV inputs. Manual entry works without Bonjour. Connecting a
speaker does not enable either indicator.

### Libraries

Resolve the authorized server user before showing cached library names.
`LibraryInventoryStore` caches discovery, not the profile's library choices
or proof of access. Plex Home can reissue a token on activation. Reuse names
only for the same verified viewer and persisted login revision.

Refresh even on a cache hit. The cache holds at most 512 libraries per
identity, 128 identities and 2 MiB on disk. A successful empty result replaces
old names. An offline failure can keep them with Retry; an access denial
must remove them. An older response must not undo a newer denial.

Observe discovery in the detail pages. Rebuilding the TV category list
during a tab change can release a view the focus engine is still capturing.

## Invariants

### Profile access

Check access when rendering a destination, including search results and
cross-links. Hiding a category is not authorization. A parental unlock is
valid only for this Settings visit, profile and PIN verifier. It does not
grant access to adult-only routes. Reset the TV stack and search when the
profile, Kids status or household PIN changes.

Keep source editors tied to profile and account IDs. Recheck membership
and management permission before acting on a retained page. For sync
erasure, dismiss the review if the profile, iCloud account or authorization
changes. On TV the app root presents that review, not a nested Settings page.

### Navigation and editing

On TV, keep the current navigation style mounted until Settings closes.
Changing shells mid-edit would discard the page stack. The native sidebar
uses a full-screen cover for subpages. Restore the originating row's focus
after dismissal, not when the path first becomes empty. A focus request
is not proof that native focus arrived.

Closing the tvOS keyboard can leave focus on the field. Back also skips
`onSubmit`. For autosaving Home and navigation names, observe the end of
native editing on that field only.

On mobile, the Settings shortcut presents over the current tab. Reject the
tab change in the UIKit delegate. Waiting for the SwiftUI selection binding
can let UIKit change the scrolled page's insets.

### Home and card editors

Pass the active `homeContentSnapshot` through Settings presentations.
Custom row previews that rely on Home must reject a snapshot if access
has expired or library visibility no longer matches.

For artwork and card labels, an explicit override stays custom even when
it matches a preset. Reapplying the same preset clears overrides. Use
`applyPreset` rather than replacing the label model: the separate episode
description preference must survive. Continue Watching has one label
override across Home and library Recommended. Without it, each page uses
its own default.

Plain text titles are independent of artwork presets. Home and detail
trailers share a volume but keep separate mute settings. Preserve full
gain when migrating existing trailer preferences.

## Settings search

Keep queries in memory and out of logs and network requests. Reuse the
localized index only while the locale, platform, Kids restrictions and
available features match. Discard results for a superseded query or scope.

Put `settingsSearchAnchor` on the visible control, not an unopened menu
option. Use `fallbackFor` on a prerequisite when it hides the target. For
lazy sections, register the contained targets with `settingsSearchGroup`
so scrolling can create the row before revealing it. Native TV menus
register focus targets during layout, after SwiftUI starts the task.
Pass `focusAction` if the control owns its own focus binding.

`tools/check.sh` includes `tools/check-settings-search.sh`. Review new
preferences separately from navigation and confirmation actions. Button
coverage uses the title when available, not its surrounding layout.
Don't regenerate `tools/settings-search-coverage.json` to silence a failure.
The guard cannot verify native focus or scrolling.

## Tracker consent

Service registration does not expose a Settings destination. Use
`SettingsSearchPage.trackerPages` for availability. PublicMetaDB list tools
and the Last.fm history browser are not account-page destinations.

Device-flow links and QR codes carry the displayed user code, never the
polling credential. Use `TrackerPairingLink` when the service does not
provide a complete URL. Trakt drops `code` during sign-in and needs
`user_code`; WeTrakr requires `code`. Simkl uses `/pin/<code>`.

Token refresh preserves the connection identity. A fresh sign-in, even to
the same account, must not inherit permission to import history. Let the
service revoke the profile's sync grant before replacing or removing
credentials. If revocation fails, do not report a successful disconnect.

For [2-way sync](../../docs/features/trackers-and-ratings.md), the switch
itself authorizes the first import when there is one eligible share. Name
that share before the user opts in. With multiple shares, start only after
the chooser confirms the selection. Dismissing it alone is not consent.

## Tracker icons

`TrackerMark` loads `Tracker-<SettingsSearchPage.rawValue>.png` from
[TrackerSettingsUI resources](../TrackerSettingsUI/Resources). Bundle
the original, untinted marks even for services disabled in a given build.

Sources: [Trakt](https://avatars.githubusercontent.com/u/5060045?v=4),
[Simkl](https://simkl.com/apple-touch-icon.png),
[WeTrakr](https://wetrakr.com/icons/icon-192.png),
[AniList](https://anilist.co/img/icons/android-chrome-192x192.png),
[MyAnimeList](https://myanimelist.net/img/common/pwa/mal-icon-192x192.png),
[Last.fm](https://www.last.fm/static/images/lastfm_avatar_applemusic.b06eb8ad89be.png),
[MDBList](https://mdblist.com/static/android-chrome-512x512.png)
and [PublicMetaDB](https://publicmetadb.com/favicon.svg).
