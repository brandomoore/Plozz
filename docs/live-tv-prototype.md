# Live TV

A native Live TV destination for Apple TV, iPhone and iPad, available in Debug
and Release builds. It combines configured IPTV playlists, authorized server
channels and scheduled library channels, using Plozz's existing AetherEngine
(`PlozzigenVideoEngine`) integration.
It lives
inside Plozz's actual navigation instead of replacing the application root.
Release builds include the same navigation, standalone onboarding, source
management, guide/search, Multiview, playback and profile-scoped iCloud sync. Existing
profile authorization, parental approval, account, source and persistence gates
remain in force.

Successful playlist setup (including free channels), adding an IPTV account,
or explicitly adding a media server's Live TV source shows Live TV in the active
profile's navigation. Other destinations, their order, and other profiles are
unchanged. Ordinary account reconnection does not undo a later manual Hide.
Playlist sign-in imports the channel catalog, then starts a separately owned
guide preparation task for the active account/profile. Setup shows the guide
state instead of dismissing an empty library chooser. Continuing setup or
watching a channel does not cancel that task. Progress stays in the same bottom
toast across setup, Live TV and Sources, independently of channel availability.
A quick sign-in alone never
confirms that a guide downloaded or matched channels.

Explicit preparation reports download bytes, guide scanning, listing processing,
saving and channel checks. Percentages describe only the current stage: download
totals are omitted for unknown lengths or HTTP-decoded bodies, and listing totals
come from the completed metadata pass. Progress is throttled and shared with
foreground consumers joining an existing import, not a second download.
The dismissible toast stays 16 points above the visible native bottom navigation
or Settings search controls on mobile, or the bottom safe area when neither is
present. Side-mounted navigation instead constrains its horizontal content area.
Position changes animate unless Reduce Motion is enabled. It does not
add an inline progress block or resize the guide. It briefly shows
the outcome. Dismissal hides only that request's notification; loading continues
and its final result remains in Sources. Unrelated transient messages
take priority. Ordinary background refreshes stay quiet.
Guide rows do not repeat source refresh failures as subtitles or accessibility
values. Failures remain available in Sources. Nearby channel/time windows still
load in the background.
On Apple TV, a standard guide row is one unchanged 26-point text line plus
20 points above and below (about 72 points total), rather than 128 points.
Row gaps remain 16 points, and rows still grow with
Dynamic Type. Long channel names can wrap; moving focus never adds a status line.
The logo-to-timeline gutter matches the programme gutter. A channel without
listings retains a full-width focus highlight, with progress measured from the
timeline edge rather than from the native button's inset label.
TV rows use the shared 16-point content corners rather than the old 32-point
radius. With System card focus selected, each channel-logo action, channel-name
button and programme keeps a native control as its focus owner.
Each control's rendering stays inside its own cell, including focused content;
no focus effect may cover a neighboring logo, programme or row. Custom focus
preferences retain the existing fallback. Row heights and font sizes are unchanged.
Guide labels read native focus directly to switch their neutral highlight and
contrasting text together, without glass or a focus animation. Resting controls
retain their lightweight tile fills.
Focused elapsed time keeps the highlight brightness; a translucent dark
shading behind the label dims only the remaining time. It follows the time
direction in RTL, clamps to the cell, and does not invent progress for future
programmes. Resting progress shading and custom-focus styles are unchanged.
Time labels start at
their tick, flush with the corresponding cell edge. While a TV preview connects
or buffers, its player supplies a small activity indicator beside the matching
channel's header metadata, without resizing the title or guide.
On Apple TV, live channel previews can play behind the guide or in a top-right
picture with the same corner radius as the guide panel. It fills the space above
the guide with equal top, right, and bottom insets. If the channel is too wide
to fit beside the programme text, the picture stays right-aligned and vertically
centered rather than cropping. Fullscreen keeps the viewer's zoom setting.
Select slides the guide down and Back brings it up, whether
the selected live channel is already playing or still loading. Only native
fullscreen presentation waits for the guide; a new tune starts immediately.
A video already playing behind the guide stays fullscreen throughout both
slides when previews remain enabled after watching. Reduce Motion removes
the slide. For software-decoded channels, Select expands local rewind
retention and Back returns it to a bounded playback
cushion without replacing the decoder or changing the selected live delay.
Apple TV still controls actual display-mode changes through its Match Content settings.
Without a visible live preview, the upper trailing corner can show the focused
programme's picture. Missing artwork, a channel logo without a
programme image, or a failed image leaves the corner empty. These changes do
not move the channel name or rows; the native sidebar's tab sits above the name.
The TV logo column is 140 points wide. Artwork has 20-point side
clearance and four-point vertical clearance, giving compact marks more height
without letting wide marks crowd the edges. Stacked wordmarks fit within the
same area as a square logo, leaving space above and below their lettering.
Compact marks on a detected source background have extra vertical clearance;
the background itself still fills the tile.
Logo labels retain their original
full-tile backgrounds, using cached source-background colours or a restrained
brand tint. Only the plate becomes partly translucent on focus, allowing the
native control to illuminate it without a white replacement or small nested
contrast patches. Artwork and text stay opaque with their original contrast
treatment, including lightening near-black monochrome ink on dark plates.
Large preview artwork, mobile logo sizing,
and custom-focus backing treatments keep their existing presentation.

Settings → Sources and the guide's account-backed source rows open the same
profile source editor. **Show in guide** changes only that enrollment, not the
account's library selection. **Manage channels** shows only channels belonging
to that enrollment and edits this profile's visibility preferences. The disclosure
and refresh actions use the shared Settings rows. The last refresh time sits
beneath the guide status, on the same text keyline rather than in a separate row.
On Apple TV, the status row uses the same content insets as the neighboring
controls, including the trailing channel count.
Guide lists use a profile's source label when set, otherwise the saved Live TV name. An
account no longer available to the profile is not listed. Standalone URL and
file playlists keep their own editors and parental approval controls. Eligible
legacy playlist accounts can be restored explicitly from Settings → Sources;
displaying a saved enrollment does not grant account access.

Removing an IPTV source prevents automatic rediscovery. Explicitly adding the
same account again restores its removed guide enrollment for that viewer only.
Editing a connection or leaving **Show in guide** off does not restore it.

For an Xtream or remote playlist account, **Alternate server addresses** accepts
other addresses from the same provider, not a second subscription. The setup
form keeps this under **Advanced options**; an authorized viewer can also edit
it on the Live TV source page. Under **Saved addresses**, **Edit** lets the
viewer remove several addresses with one confirmation. Plozz times parallel
requests to the configured server roots without sending sign-in details or
opening streams. It prefers a responsive address and tries eligible alternatives
one at a time using the same account. The check does not measure video bandwidth
or buffering.

An enrolled IPTV account offers **Refresh guide**, which revalidates the guide without
refreshing the playlist or interrupting playback. Existing listings survive a
failed refresh. Completion distinguishes missing guide configuration, no current
listings, successful matching and failure; displayed matching counts cover the
next six hours (the first viewport for per-channel Xtream guides). Ordinary
cache-driven refreshes use the freshness policy below and do not create a
setup-progress task. Profile/account authorization changes cancel
explicit work and discard its presentation state.

Source setup explains that viewers must have authorization for their channels
and that Plozz does not provide TV content or channel subscriptions.

For past failures, attempted repairs and related tests, see the short
[IPTV troubleshooting history](iptv-history.md). It is historical context,
not a specification.

## Channel-name presentation

Settings > Live TV > **Clean channel names** is on by default and scoped to
the active profile. Its live preview uses the same formatter as the guide and
up to three distinct original names from the authorized loaded IPTV catalog,
preferring names that cleanup changes. It excludes hidden and manually renamed
channels, never fetches a playlist for the preview, and clears provider samples
when access is revoked or sources are removed. Until eligible names are loaded,
a fixed sample is explicitly labeled **Example**.
It tidies IPTV display names only: whitespace, paired `##` / `**` wrappers,
pipe separators, and recognized trailing spaced or superscript quality labels.
Country/provider tags, regional names, channel numbers, `+1`, quality labels,
and unknown text remain visible. `3840P`, for example, is retained as provider
text, not interpreted as a verified resolution.

Original imported names remain in the source catalog. Turning cleanup off restores
them; explicit custom names always win. Plex, Jellyfin, Emby, and scheduled
library channel names are unchanged. Guide matching, stream URLs/headers,
channel IDs, favorites, and provider boundaries do not use the cleaned name.
Equivalent-looking names still produce separate rows; this is not deduplication.

The approach borrows separation and conservative token-boundary principles,
not source code, from [IPTVnator's optional display cleanup][name-iptvnator]
and [Lume's quality parsing][name-lume]. It deliberately avoids IPTVnator's
broad prefix removal (`BBC: News` must not become `News`) and any interpretation
of hash-wrapped names as non-playable headers. Naming conventions are heuristics,
not a shared provider standard. Regression examples include decorations,
regional feeds, numbers, timeshifts, ambiguous acronyms, and untouched custom names.

[name-iptvnator]: https://github.com/4gray/iptvnator/blob/ff90ccb9402cfd53fdc4cbd2dfbbc6d0ede356de/libs/shared/m3u-utils/src/lib/strip-country-prefix.util.ts
[name-lume]: https://github.com/bilipp/Lume/blob/7b1d324b0ae339a0a77099e9a7b4a54831affb63/Lume/Services/Player/ChannelQuality.swift

For the reliability-first hardening priorities and explicitly deferred feature
gaps, see [Live TV reliability](live-tv-reliability.md). It records finite
provider cooldowns, safe connection-limit errors, controlled rolling-playback
results, and remaining real-provider/long-session coverage gaps.

## Diagnosing disappearing sources

**Send to Developer** automatically includes a structured Live TV source journal
on iPhone, iPad and Apple TV, including TestFlight/Release builds. No debug launch
arguments or playback overlay are required. Reproduce the disappearance and send
diagnostics before removing or re-adding accounts; the send action captures the
current account selection, active profile/storage scopes, saved source document
and enrollment suppression without refreshing a provider.

The local journal retains up to 48 hours, 512 events and 256 KiB across restarts,
separately from the short Recent Activity buffer. It records missing versus
unreadable source storage, save/removal and sync origins, suppression changes,
account membership, Sources/guide admission and loading, enrollment decisions,
and correlated IPTV catalog progress/failures. Launch IDs, sequence numbers and
build numbers distinguish sessions and versions. Provider catalog IDs link an
import to its account; profile, account, source and scope identifiers are hashed.
Names, server/playlist addresses, credentials, content and error descriptions
are never journal fields. Source snapshots cap detailed entries at 64 and report
the omitted count; eviction and persistence failures are explicit in the export.

The journal is local application-support data excluded from backup. Upload still
requires the existing crash-reporting consent and an explicit diagnostic send;
recording does not enable automatic uploads. Do not interpret absent events
after an eviction or storage failure as proof an action never occurred.

## Cached Home cards

Normal Live TV use publishes a small, profile-scoped **local** Home snapshot for
an eight-channel, favorites-first Live TV row. Home never inserts live channels
into Continue Watching or creates that row from recent channel history, including
Classic and Showcase layouts. Recent channels remain available on the Live TV page
and may appear in Home's dedicated Live TV row. Existing Home row controls determine
that row's visibility and order on Apple TV, iPhone and iPad. The selected cards
persist in a separate device-local cache file (at most 64 KiB, three recent cards
and eight row cards).
Cold launches hydrate only that file; opening Home does not warm the lineup.
Absent, corrupt, oversized or unsupported cache files are treated as cache misses.
There is no portable-state initialization or sync registration for this cache.
Portable state applied to another profile must not clear the displayed profile's
snapshot, pending selection, or persisted cache. A same-profile apply invalidates
channel identities until that profile's catalog owner republishes them.
If the selected profile is missing from the roster or access is denied, Home
hides cached cards without deriving an approval identity from the display-only
fallback profile. It reevaluates access when the real profile becomes available.

Home performs at most 24 candidate lookups in the already indexed catalog when
the Live TV owner publishes a snapshot. It never reads/decrypts a full lineup,
hashes an imported playlist file, refreshes a playlist/guide/provider, starts a
tuner, runs a preview, or introduces a polling timer. Cards retain channel
identity, display text and the selected channels' logo URLs. The shared channel
artwork pipeline fits logos without cropping, reuses prepared images, and falls
back to the channel name. Only visible logo requests are added; no catalog work
is needed for artwork. Snapshots containing potentially credential-bearing URLs
are authenticated ciphertext with a profile-specific Keychain key. URL-free
legacy snapshots remain readable; plaintext artwork URLs are rejected, and a
missing or locked key never causes a plaintext fallback or replacement key on read.
Home TV cards use a direct SwiftUI Button with the native card style for System
focus, keeping artwork loading and focus in the same view hierarchy. The native
style owns the dark surface, sheen and corner shape; only custom-focus and mobile
cards draw the fallback surface. Fast row scrolling must retire the previous
card's visible highlight as well as its focus state. Loading Continue Watching
keeps the hero empty until a real card is focused or the first slot finishes
loading, rather than seeding it from a trailing cached channel.
Playlist sources and server-backed sources
(including IPTV accounts) retain current profile, source-approval and server-user
authorization fences. Persisted scope uses non-secret account credential revisions
and profile/server-user identity, not ephemeral per-launch Plex override revisions.
Current source approval, credentials and profile access are checked before cached
cards are exposed. No plaintext credentials or token-derived identity hashes are persisted.
Scheduled library channels remain in the Live TV guide.
The mobile tab shell supplies its current `ProfilesModel` to the shared Home
scope and all tab destinations, not only the Live TV child. The shared scope
requires that model even when a different tab is selected.

Selecting a card first enters the existing Live TV destination. A one-shot typed
request waits for that destination's current authorized catalog and ordinary
playback gates, then uses its owned watch coordinator. Home itself neither opens
a stream nor records a channel as watched; normal video acceptance owns recents
and existing playback/lease cleanup remains unchanged.

## Run

Generate the project using the normal wrapper:

```sh
export GIT_CONFIG_PARAMETERS="'safe.bareRepository=all'"
tools/generate-project.sh
```

Open `Plozz.xcodeproj` and run a **Plozz** build on Apple TV or
**PlozziOS** on iPhone/iPad. Choose and connect a media server or **IPTV** during
first-run setup, then complete the ordinary profile and appearance steps.
Standalone IPTV requires no media-server account. Select **Live TV** in
navigation. Apple TV supports the top tabs, native sidebar and custom
navigation rail variations; iPhone/iPad expose the same destination in their
tab shell. Device installation must be authorized; a build alone does not
install anything.
Navigation uses the plain **Live TV** label in every style. Empty-source setup
opens directly to the choices, without a warning dialog or confirmation step.

On iPhone and iPad, the initial category directory shows **All** or the selected
source's name in headline weight. The source menu stays on that first screen,
not the category guide or search page; wide iPad layouts keep it on their
single root split view. Its native menu filters the combined lineup without disabling a
source or stopping an already playing channel; it lists only enabled, authorized
playlist and server sources. Switching sources retains a category when it is
available in the new lineup, otherwise returns to all channels. The guide's
category menu changes categories in place and is a nested guide's only title.
Wide layouts use the category sidebar instead of duplicating that menu.
**Add Source** in the source menu
opens the existing authorized IPTV/playlist and media-server setup choices.
**Search** then **More** share one native toolbar group on the directory and
guide. Back uses leading navigation placement before the category menu; a native
fixed spacer gives it a separate floating surface. Picker cancellation retains
its cancellation placement. Guide,
filters, Multiviews, source management and the existing **Settings** destination
are contextual actions in **More**. On vertical toolbars, **Search** and
**More** sit below the pinned profile. Horizontal toolbars have no separate
profile button. Category tiles use
shorter minimum heights while retaining channel counts and Dynamic Type growth.
On Apple TV, the categories sidebar places the same source menu above
**Search**, with icon-only **Multiviews** and **Manage channels** buttons beside
Search. These use native bordered buttons. On tvOS 26, leave the system fill
untinted so idle controls stay subdued and the whole focused button stands out.
Both control rows span the same width as the categories. The glass panel
uses the same inset above the source menu, beside the controls and between the
controls and the station column. The source menu uses the same playlist or
connected-server icon as Settings. The viewport
leaves room inside the panel for native focus shadows. There is no second custom background or focus outline,
and accessible names and help text are retained.
Directional handling belongs to the originating control, not a parent reading
the newly focused control. Focus moves across the action row before entering
the guide, and mirrors in RTL. Down from Manage channels enters the category
list without selecting a filter. Focus handoffs do not dim controls, including
on first arrival while the top navigation still owns focus. The focused
category has a capsule highlight like Search; the checkmark still identifies
the selected category.
Ordinary sidebar-to-guide handoff does not hide
app navigation or change its content insets; fullscreen playback return and
Search retain their separate navigation suppression.
The source menu shows the current source, supports **All**, and opens the existing
**Add Source** choices. Source filtering shares the mobile authorization and
category-retention behavior without changing connected sources or active playback.
Closing the menu returns focus to its button; entering the sidebar from the guide
returns to its last focused control, with the selected category as a fallback.

On every platform, a single enabled source shows its name on the button and in
the menu alongside **Add Source**, without a redundant **All** option. Disabled
sources do not count. This is presentation-only: it does not rewrite the saved
browse filter. **All** remains available for multiple enabled sources, or when
Plozz library channels also contribute to the guide.

On iOS/iPadOS 26 and later, the category directory and search results extend
behind the transparent native navigation controls, retaining their resting
clearance below the header. The system owns the toolbar appearance and
scroll-edge effects. Earlier OS versions retain bounded viewports.
The regular guide's time row and sidebar actions remain pinned; the guide stays
below a playing video preview.

The mobile toolbar's Search button opens a native `UISearchController`.
On iOS/iPadOS 26 and later its field integrates into the header; earlier versions
use the system's search presentation. Close is a separate native circular button
after the field, while the smaller clear action inside only clears the query and
retains editing. The search controller and pinned Close group are attached only
while searching and restore their owner's prior navigation state on dismissal
or removal. A standard UIKit clear button avoids regular-width integrated search
treating its built-in Clear action as Cancel. Expansion starts from a laid-out
native search button, not a newly inserted full-width field. Search temporarily
owns the navigation item groups. Closing waits for the native animation transaction,
then cross-fades the restored toolbar as one unit so regular-width search cannot
snap out separately. It does not race the modal-search delegate or use a fixed delay.
A reopen requested during dismissal waits for that handoff, and removal invalidates
the pending completion.
Reduce Motion suppresses the animated layout changes.
The search glyph stays neutral while the editing caret uses the app accent.
While searching,
browse controls and the category sidebar give way to the results. There is no
additional filter row, scope selector, search token or channel-count summary.
Mobile search always includes both **Channels** and **Programs**, across all
categories within the selected source. Closing it restores the prior category
and guide position. Results share one
scroll view, with channel matches and matching categories above program matches,
instead of embedding a second timeline guide. Source, regional, favorites,
guide-only, hidden-channel and authorization boundaries still apply to both kinds of result; a program
title match does not require a matching channel name. Selecting a channel starts
the existing inline preview; selecting a program opens its existing details.
The 28-day program search projects library channels without publishing guide
cells or moving the edit boundary. It searches each overlapping revision's cycle
once off the main actor and repeats only matching slots up to the result limit.
These future results, unlike a published guide window, can change after an edit.
Watching from those details clears the search query while retaining the selected
source. Selecting a result outside the previous category returns to all categories
so the playing channel is included in the guide and channel transport.

On iPhone and iPad, selecting a channel opens a video preview above the guide,
8 points below the existing navigation toolbar controls. There is no channel-artwork card or
Watch channel button over the video. Tapping the preview shows or hides the
shared player transport and fullscreen action; fullscreen keeps the same player
and stream. Its video surface stays in the same native parent during expansion,
return, and rotation; an interruptible resize follows the current window geometry
without waiting for a forced orientation. Reduce Motion disables that animation.
Expanding the current preview rechecks authorization and presentation ownership
without starting channel preparation or showing an opening-channel banner.
Before a channel is selected, the guide uses the available space.
Opening the preview reduces the guide's viewport without replacing its scroll
view or resetting its channel/time position. Search and the narrow category
directory hide the preview surface while retaining the existing playback policy.
In wide mobile layouts, the category sidebar retains its full height and scroll
position; only the channel guide sits below the video in the adjacent column.
Preview transport controls are centered on the video independently of its title
row, with a larger Play/Pause button than Previous/Next.
The playing surface is reflected below the preview, upward behind the toolbar,
and into available side gutters, without moving the video or controls. This
also fills the space around a fitted picture on folded and unfolded devices.
When both horizontal sides have room, the sharp picture uses the shared content
corner radius. The surrounding reflection uses native blur and a gradual fade into the guide
background. The reflection starts at full intensity, then follows a quadratic
falloff with a faint tail rather than a steep final cutoff. One transparency
mask fades both the reflected video and its blur into the actual background,
avoiding a flat-color edge where the reflection ends. The reflection sits
behind guide content, adds no layout height, and shares the original video
surface rather than opening another player or copying decoded frames. It is
disabled in fullscreen, multiview, Reduce Transparency, and when the
preview is inactive, interrupted, or continuing on an external presentation.
Apple TV keeps its existing browsing info bar and focus-driven preview.

In compact iPhone windows, browsing stays portrait. With Playback orientation set to Auto, rotating
a visible playing preview sideways expands the existing player; rotating upright
returns automatically expanded playback to the guide preview. Manually opened
fullscreen stays open on rotation. Close restores portrait browsing and waits for
physical upright before allowing another automatic expansion. This follows system
rotation lock; iPad browsing and playback rotation are unchanged. Expanded phone
windows (at least 600 points in both dimensions) follow system rotation instead.
Resizing or unfolding alone does not expand the preview. Layout uses the current
window and its independent leading/trailing safe areas; a vertical navigation
bar does not reserve its full height above the video.

For isolated physical-TV iteration, build a branded Debug app using the existing
per-branch build configuration. It has its own bundle ID, preferences and data;
normal Plozz remains installed and untouched. Cloud sync and Top Shelf are not
enabled for branded builds. A branded app therefore needs its own normal
profile/source setup. Once installed, launch that bundle explicitly:

```sh
xcrun devicectl device process launch --device <device-id> \
  <branded-bundle-id>
```

The old `--live-tv-prototype` and remembered prototype-entry preference no
longer bypass Plozz's root or its background services. The older prototype
schemes also open the normal app; enter Live TV through navigation.

Debug-only launch arguments:

- `--live-tv-5000`: repeat the real catalog into 5,000 clearly labeled rows for
  scrolling tests. These are copies, not 5,000 distinct stations.

The former `--live-tv-guide` flag is no longer needed: channels and their guide
are one screen, including when no listings exist.

Release builds never honor prototype launch shortcuts or stress-catalog
arguments. Synthetic channel/program fixtures and the public regression catalog
remain Debug-only; neither is a production default or a source offered to users.

## Try

### Native navigation and animated browsing

On Apple TV, Live TV remains inside the selected native tab/sidebar, including
its normal title/header. Browsing never presents a separate fullscreen host or
reparents the player to reveal navigation. One Back from the current guide time
opens and focuses the guide sidebar. Back from that sidebar belongs to native
navigation. The native sidebar also owns the leading
direction from categories (Left in LTR, Right in RTL). Search, dialogs, pending
channel preparation, and expanded playback retain their own Back handling.
Menu round trips preserve the guide and playback session; a genuine
destination/profile change still deactivates playback.

Profiles without a saved navigation choice default to **Pinned Sidebar**.
The first-run, new-profile, and Settings pickers list Pinned Sidebar, Sidebar,
then Top Bar. Saved profile choices are not overwritten.

Automatic entry reuses the account's saved channel catalog. Explicit Refresh
channels, Refresh sources, and retry actions bypass that cache and await the
replacement, including when the saved playlist has no channels.

Search and the guide keep clearance below native navigation. Pinned navigation
keeps its existing inset.
The full-height source/Search/categories pane collapses when focus enters the TV
guide and returns on a leading-edge move or a single Back press at the current
guide time. Both restore focus to the remembered sidebar control, or the selected
category on first entry. Back from a future listing still returns to Now first.
The pane slides and fades as one unit
over 0.28 seconds while the guide resizes; Reduce Motion suppresses the animation.
The reveal interceptor is active only while the pane is collapsed; the same
leading-edge press must restore the pane's last focused control, not merely open
the pane while the guide continues intercepting focus exits.
With pinned navigation, category entry requests focus after the opening layout
commits, while the pane is still sliding and fading in. The shared native owner
contains both the sidebar and the guide's collection-view host; a SwiftUI focus
binding alone can leave focus inside that nested guide. Hosts without that
native owner retain the reveal-completion fallback. Once the target has focus,
ordinary navigation is available immediately and animation completion must not
replay the request.
The request is cancelled when its control is disabled or detached and is not
replayed by later scrolling/layout. Restoring a retained category sends no scroll
command; only initial entry or an unavailable-category fallback reveals a row.
Leaving categories for pinned navigation does not rearm the completed request;
navigation owns focus until the viewer returns. New-page entry prefers the
first category over the source switcher, while closing navigation restores the
actual control from which it was opened. The remembered control is also the
entry preference if navigation interrupts the opening before its moving native
focus item can be captured.
As the pane opens or closes, the stationary glass outline clips the moving controls
and categories at its rounded edge. They never draw over the video or navigation outside it.
The category list remains lazy; no per-row animation timers or rasterized
snapshots are used. Mobile layouts choose the sidebar or category directory
from the available window dimensions, not the device name.
Native guide row hosts accept both growing and shrinking widths with leading
alignment, so explicit-width programme timelines do not recenter independently
of channels without listings during the sidebar transition.
Native-menu round trips, sidebar focus restoration, and preview-session
identity have remote regressions; hosted rendered-pixel tests cover synchronized
Search/Multiviews/category movement, mixed-source guide rows, guide travel, and
rapid reversal.

### IPTV programme archives

Guide replay uses the channel provider's recording, not a local buffer. It can
start an airing that began before the viewer tuned in. An in-progress airing
plays a **finite recording through tune time**, not a growing live stream.
Availability requires the original programme start to be inside the advertised
retention period (inclusive, in 24-hour days). Future starts, zero playable
duration and malformed airings are rejected. The supported bounds are 1–365
retention days and at most 48 hours per programme. A longer provider archive does
not imply the guide contains that much history.

- **Xtream accounts:** A live channel must declare `tv_archive=1` and a positive
  integer `tv_archive_duration` in days. The standard `/timeshift/` request uses
  the panel's `server_info.timezone`, a `yyyy-MM-dd:HH-mm` start, and duration
  rounded down to whole minutes. Seconds within a start minute or an ambiguous
  repeated local minute cannot be represented; no device-time-zone guess is made.
  Output is TS, or HLS when only HLS is advertised among supported formats.
- **M3U files, URLs and playlist accounts:** An individual `#EXTINF` must specify
  `catchup-days`, `catchup-source` (up to 4,096 ASCII bytes), and either
  `catchup="default"` (absolute or root-relative URL) or `catchup="append"`
  (query parameters starting with `?` or `&`). Both require the live stream's
  exact origin. Templates must identify the start **and** end or duration:
  `{utc}`, `{start}`, `${start}` are Unix start seconds; `{utcend}`, `{end}`,
  `${end}` are exclusive Unix end seconds; `{duration}`, `${duration}` are
  elapsed seconds. For example, `catchup-source="/archive/{utc}/{duration}.ts"`
  or `catchup-source="&start=${start}&end=${end}"`. Append preserves existing
  query parameters. A nonzero `catchup-correction`, unknown substitution,
  mode-only declaration, or other dialect (e.g. `shift`, Flussonic, or
  programme-ID VOD) does not enable replay.

Only availability travels with a guide row. A raw source's private template is
resolved from its authorized import and saved only inside the source-bound
encrypted channel record. Account playback retains the existing credentialed
provider and loopback lease. Old catalogs without archive declarations stay
live-only until refreshed (re-import older account-backed local files). Replay
never tries a guessed URL or falls back to the live channel.

### IPTV accounts and large catalogues

**Sources > IPTV provider** and **Add Server > IPTV** use the same account
setup on Apple TV, iPhone and iPad. Connections accept a personalized M3U URL,
HTTP Basic credentials, a bearer token, custom request headers, or an Xtream
server/username/password. On iPhone and iPad, **Playlist file (M3U)** imports
through Files into the same disk-backed catalogue. File catalogues remain on
the importing device; they are not copied by account sync. Use a playlist URL
for a source that should refresh independently on multiple devices.

Xtream episodes retain the series backdrop separately from the episode still
so Continue Watching can show spoiler-safe artwork.

Selecting **Playlist URL** does not require knowing the provider's protocol.
An Xtream `player_api.php` link containing a username and password is recognized
directly. For a server address or `get.php` link, Plozz first accepts a real
playlist; if the response is not a playlist or the endpoint is absent/unsupported,
it tries Xtream once on that same server using the URL's credentials or the
username/password entered under **Advanced options**. Basic-authenticated M3U
feeds remain playlists. No credentials are guessed, conflicting or incomplete
login parameters are not inferred, and authentication failures, rate limits,
network failures and cancellation do not trigger a protocol retry. The saved
account uses the detected protocol, including when reopening its connection.

The basic form includes **EPG URL (optional)**. Leave it blank to use the
provider's guide automatically; a custom URL takes priority. Additional guide
URLs and authentication remain under **Advanced options**. The old discovery
toggle is no longer shown or honored, including for existing sources. Its
serialized value remains compatible with older clients. Previously opted-out
URL accounts keep their saved channels while one background catalogue refresh
recovers playlist-declared guides; failures retain the saved catalogue and
normal retry backoff. Once discovery finishes, the active guide rechecks source
authorization and warms the recovered listings without requiring another source
reload. Old imported-file accounts whose guide addresses were
never retained require a replacement file or a custom guide URL.

When the guide loads, only enabled server enrollments for the current viewer
are eligible for connection warmup. Xtream can authenticate and warm its origin;
playlist URLs and imported files are not fetched for warmup.

Xtream and playlist playback follow provider-issued HTTP(S) redirects to
delivery servers automatically, including changing hosts/ports and URLs carrying
account credentials. No provider domain or delivery IP is hardcoded, and no
manual allowlist is required. This applies to live streams, movies, episodes,
and redirected HLS manifests, segments and keys behind the authenticated
loopback proxy. Provider-issued HTTP delivery can be unencrypted even when the
initial stream uses HTTPS; only connect providers you trust with the account.
Authorization, cookie and custom account headers are stripped when crossing
origins, including subsequent hops. Login, catalogue and guide requests retain
their stricter checks against copied credentials and HTTPS downgrades.

Event playlists can be added before their streams go live. A valid `#EXTM3U`
playlist with no entries is saved and remains in Sources with zero channels.
Refreshing Live TV or Sources checks the provider again, bypassing the IPTV
catalog's normal 30-minute cache. Newly published channels appear on refresh;
a successful empty response clears ended events without deleting the source.
Failed downloads preserve the previous catalog. Blank responses, web pages,
and lists containing only unusable entries still fail validation.

The 30-minute age is a refresh interval, not an expiry of saved channels.
Ordinary browsing, guide availability, library discovery and playback read the
last committed current-format catalogue immediately, while one background
refresh stages its replacement. A failed automatic refresh retains that data,
logs a sanitized reason and waits at least one minute before another automatic
attempt. Explicit refresh joins an in-flight refresh of the same catalogue or
starts a new one, waits for completion and reports failures without that backoff.
Cold accounts and old-format catalogues still await their required import.
Provider teardown cancels background work; cancelling one explicit waiter does
not cancel a refresh still owned by saved-catalogue readers.
`IPTVIntegrationTests` gates a slow refresh and requires saved reads within one
second; `IPTVLiveTVImportTests` checks that the actual import model publishes
channels and leaves loading before that gate opens. The opt-in physical
`PhysicalDiagnosticInputTests.testExistingLiveTVPublishesSavedChannels` observes
the foreground app, enters Live TV only through its existing navigation button
when needed, and retains its screenshot/tree without relaunching or changing
the user's preview choice, account or catalogue age.

The first-run chooser selects a provider, not a playback destination. Its
**IPTV** entry opens the playlist/provider connection form directly, just as
account management does. **Live TV** is a destination inside the app: it can
show channels from a connected media server or an IPTV provider. Server users
do not need to select IPTV to use their server's Live TV.

The provider separates live channels, movies and recognizable series/episodes.
Movies and series use ordinary paged libraries, Search, details, playback and
profile-scoped Continue Watching. Live-only accounts do not create empty movie
or TV libraries. Xtream categories become channel groups and item tags.
M3U file extensions alone never classify an entry as a movie: channels can use
MP4, WMV or other file URLs. An explicit live type takes precedence; otherwise
VOD classification uses declared types, movie/series paths, episode metadata or
a positive duration. Existing URL catalogues refresh once for revised mapping
without resetting the account; previously imported files need reimporting to
apply that mapping. Account-backed IPTV channels pass the same active-profile
authorization checks during enrollment, loading and playback.
Bracketed availability notices such as `[NO PUBLIC STREAM]` are skipped, not
resolved into fake relative channel URLs. Valid relative addresses, encoded
filenames and IPv6 streams remain supported.
Basic M3U files may contain absolute HTTP(S) URLs without `#EXTM3U` or
`#EXTINF`; unnamed entries receive a localized channel label without exposing
their URL credentials. Their identity does not depend on playlist order.
Headerless `#EXTINF` entries still support relative URLs; arbitrary bare text
does not become a relative stream. Malformed extended entries remain skipped,
and HLS segments/renditions never become individual channels. `#EXTGRP` supplies
persistent default groups until changed or cleared, while an entry's
`group-title` overrides those defaults for that entry.
Standalone duplicate rows retain additional category memberships when their
full stream address and accepted headers match. Their existing ID, first-entry
metadata and skipped-row accounting remain unchanged; headers are never combined.
Account category rows and distinct-delivery identity rules are unchanged.

Playlist `user-agent`/`referrer` attributes (including HTTP-prefixed aliases),
`#EXTVLCOPT`, and URL pipe headers share the same bounded header validation.
Precedence is entry attributes, then following VLC directives, then URL pipe
headers; none leak to the next entry or into playlist-download requests.
Kodi inputstream/DRM properties are not executable player configuration.
Account catalogues retain `tvg-name` and country metadata for XMLTV matching,
without relaxing the existing station/region checks or accepting name-only
guesses. Existing URL accounts refresh once for the new mapping; imported files
need reimporting to recover previously discarded metadata.

Explicit XMLTV guides are ordered, with separate first-guide-origin headers.
Xtream without an explicit guide uses the saved-index, whole-guide, then
unavailable-batch native fallback ordering detailed below. A usable saved index
or successful whole-guide answer, including an empty answer, does not trigger
per-channel requests to fill gaps.
The lineup's matching fingerprint is reused across batches for the same committed
catalog revision; a replacement or explicit invalidation requires validation again.
Freshness and requested-window coverage are still checked for every batch.
Working explicit guides remain preferred. If an
explicit Xtream guide returns HTTP 404, other configured guides are tried in
order before one attempt at the account's standard `xmltv.php` for uncovered
channels. A default URL already in the configured list is not requested again.
Its successful partial or empty result is retained rather than treated as a
missing endpoint.
This recovery does not fan out into per-channel native API requests, does not
apply to playlist/file accounts, and does not replace a working but empty guide.
An unavailable endpoint is not retried once per remaining channel in the batch.
Authentication failures, rate limits, transport failures and ordinary server
errors remain visible rather than triggering another request path; a failed
XMLTV fallback also remains an error. After such a native failure the remaining
channels in the batch are not requested. Listings already retrieved are returned
with the failure, and unanswered channels stay pending for the next on-demand
request. Playlist-declared HTTP(S) guide URLs load
automatically, including guides hosted on another server, scheme, or port.
Each guide is requested at its declared address without copying the playlist's
query credentials. Account headers stay scoped to their configured origin;
the standalone source loader does not share cookies or stored HTTP credentials.
Guide redirects reject HTTPS downgrades and copied credentials on other hosts.
An account-backed XMLTV request may retain URL credentials when upgrading from
HTTP port 80 to HTTPS port 443 on the same host; headers are still stripped.
This exception does not change login, catalogue or playback redirect policy.
Guide diagnostics record redirect counts and a bounded rejection reason
(`invalidDestination`, `downgrade`, or `credentials`), never destinations or secrets.

Account-backed XMLTV downloads retry transient timeouts, lost connections,
connection failures and HTTP 408/429/500/502/503/504 responses at most twice,
with one- and two-second backoff. A valid `Retry-After` takes priority; waits over
ten seconds are returned as failures rather than retried ahead of the server's
deadline. Cancellation, authentication, certificates, blocked redirects, missing
endpoints, size limits and XML parse errors are not retried. Failed body transfers
restart from byte zero; incomplete responses are never cached. Native Xtream
API requests are not retried.
Confirmed XMLTV 404s, malformed guides and transport byte-limit failures are reused
only within the current provider's refresh,
across its channel/window batches. Every new refresh can retry immediately;
neither another account nor a later refresh inherits those failures. Parser size
failures are not memoized: they may depend on the selected channels' retention
budget rather than the whole document. Diagnostics distinguish a reused failure
from a new HTTP request. Successful document caching
retains one account-scoped response per provider instance for at most 60 seconds,
honoring shorter max-age, no-cache and no-store. Both account and standalone guide
downloads spool through 64 KiB buffers into unlinked temporary files, then expose
immutable file-backed data to the existing streaming parser. Partial downloads
are reclaimed on failure, cancellation or process termination. Expiry and teardown
release the account response cache without requiring another
request. This transport cache remains available to the bounded parser adapter.
The app's account-backed adapter instead uses the indexed generation path below.
A storage failure fails
the import rather than falling back to an unbounded in-memory download.
Rejected XMLTV documents are evicted from the response cache in both account and
standalone source paths, so the next refresh can fetch corrected data rather than
replay cached HTML, malformed XML or an oversized expanded document.

Account-backed guide aggregation continues through independently failing configured
XMLTV sources. Valid listings, including native Xtream listings obtained before a
failed XMLTV fallback, reach the feature layer as an explicitly incomplete result.
Only channels with new listings replace their saved window; missing channels keep
their last-good data. The window remains failed and retryable rather than becoming
fresh or successfully empty. Cancellation and authorization failures remain terminal,
and publication still rechecks the active profile and source authorization.

Account-backed XMLTV now uses the existing encrypted SQLite guide cache, scoped
to account, profile, namespace and credential revision. An import retains potential
guide stations for the complete committed channel catalog within one day behind
and seven days ahead of the requested start. Subsequent channel/window requests
query that index rather than scanning XML again. Matching still runs against the
exact requested/remaining channel set: exact-ID ambiguity, name matching and
airing IDs do not change merely because another channel exists in the catalog.
Catalog metadata and each multi-channel query are read from consistent snapshots.
Result limits fail explicitly rather than silently truncating at the UI window limit.
These separate account caches omit the standalone search and manual-mapping tables;
the complete station metadata remains in the atomic guide document. Standalone
guide search and mapping retain their existing indexes.

Rows, projection, content digest, retained interval and freshness are committed
together. Malformed or cancelled replacements preserve the previous generation;
failed requests retain the existing failure/partial-result behavior. A shared
utility-priority import has separate waiter cancellation, and teardown or explicit
refresh cancels and drains superseded work. Existing visible listings remain
available in the presentation model while it refreshes.

Account XMLTV indexes use a conventional 12-hour maximum/default freshness,
honoring shorter HTTP max-age, Expires, Age and no-cache directives. ETag and
Last-Modified are encrypted alongside the parsed index, within its existing
account/credential-revision/profile scope. A conditional 304 advances freshness
without transferring XML or replacing the parsed generation. Validators belong
to the exact final response URL: redirects do not send them to another resource.
A changed catalog projection, language, or requested interval outside the retained
window requires a full response because a 304 cannot supply unindexed rows.

If the validator-owning resource rejects a conditional request with 400, 405,
412, 431 or 501 and no Retry-After header, the client attempts one ordinary
download without validators. A failed fallback remains an error, with no further
retry. Authentication, missing-feed, throttling and redirect restrictions are
not bypassed. Oversized or newline-bearing optional cache headers are discarded
without rejecting valid XMLTV. Unusable cache-policy headers disable persistence
and reuse for that response; invalid validators are never forwarded.

An identical 200 response can still reuse the generation by digest comparison.
No-store removes persisted source data before bounded transient parsing, including
malformed replacements. A 304 no-store revokes the old index and requires an
unconditional replacement. Explicit refresh bypasses freshness, but may validate
an unchanged index conditionally. The legacy raw-response cache remains bounded
to one document and at most 60 seconds; it is not a second persistent XML store.

The existing guide-use/resume request path checks loaded IPTV windows again after
12 hours, without a coverage-triggered polling heuristic; the optional automatic
update described below is the only timer.
Existing listings stay visible during refresh and ordinary failures remain
observable without advancing freshness. Missing windows load on demand. This
policy does not promise background execution while the OS suspends the app.
Standalone prototype-source fetching retains its separate existing HTTP cache.

Scrolling within the same server and time window lets an in-flight guide block
finish, then requests the latest visible rows. Intermediate scroll positions
are not queued. Leaving the guide or changing authorization cancels the work.

A Jellyfin-compatible server can explicitly advertise a remote live HTTP
channel that needs neither a tuner handle nor transcoding. Plozz uses the
account's normal stream endpoint for that source, not the supplied external
URL. Ordinary tuner sources still require an owned handle; a direct-play flag
alone is not enough.

Successful empty IPTV windows become retryable on use after 60 seconds. Truly
empty XMLTV sources (no programme elements) use the same maximum negative-cache
lifetime, honoring shorter HTTP freshness, including after restoration and
304 or identical-200 revalidation. A populated feed with no matches or no rows
in the requested window retains normal source freshness: an empty viewport is
not a reason to repeatedly download the whole feed. Legacy zero-row indexes
without a source programme count require one full rebuild to distinguish these
cases. Negative-cache expiry does not itself schedule polling.

For Xtream accounts without an explicit XMLTV URL, a guide request first ensures
that a committed live lineup exists, then reads the saved `xmltv.php` index when
it can answer without a guide download: indexed for the current lineup and window,
within its reuse limit, and not awaiting an explicit refresh. Otherwise the request
tries the whole-guide `xmltv.php` endpoint before native listings. Channels whose
listings cover the complete requested window need no native request. Missing or
partly covered channels use `get_simple_data_table`, including streams without
XMLTV guide IDs. Native listings take precedence on overlap; non-overlapping
XMLTV airings remain available, including earlier history missing from the native
table. Empty, malformed or unavailable native answers retain the batch listings.
A transient native failure stops further requests and preserves retrieved listings
as an explicitly incomplete result; authentication and cancellation remain terminal.
An unavailable batch endpoint (HTTP 404, 405 or 501) is remembered in memory until
guide invalidation, so later requests can skip the missing batch. Batch authentication,
overload, transport and parsing failures do not trigger native recovery requests.

Native fallback uses stream IDs, not guide IDs (`epg_channel_id`): it sequentially
requests each distinct caller-requested channel, including channels without guide
IDs, never the unrequested lineup. An empty native listing table is remembered
in memory for six hours (cleared by an explicit refresh). Merely receiving rows
outside the requested window does not create that suppression.

The saved XMLTV index's matching projection contains only lineup channels with
guide IDs; it cannot supply XMLTV listings for channels without them. Renaming
such channels does not change that projection. Native fallback can still supply
their listings even when the batch endpoint succeeds. The lookup retains the
prepared lineup, its digest, the decoded station document and normalised station
names between requests.

The earlier sample of one provider found no native listings absent from its guide
file; that observation is not a guarantee for other providers. The reported
few-millisecond answer for twelve channels describes a reused-index lookup, not
visible Live TV opening, first download, parsing or full-lineup publication.
PR #458's title claim of 13 seconds to under 200 ms lacks comparable real
visible-open baseline/candidate evidence and is not an established speedup.
The import replay and publication checks documented below cover their own
workloads, not that end-to-end claim.

Separately, Live TV can seed an empty destination from at most 150 last-seen
server-channel rows in a sealed, disposable local file per profile. Restoration
requires the currently authorized source, account, provider kind and stable
server/viewer scope, including the Plex Home viewer; credential/session rotation
alone does not change that scope. Legacy rows without viewer scope are ignored.
Authorization is rechecked after asynchronous work. Categories and counts are
derived from admitted rows under current filters, not restored whole-lineup
aggregates; the authoritative lineup replaces these provisional rows. Cloud
erasure and first-run reset on tvOS and iOS/iPadOS remove last-seen files and their
keys without deleting unrelated catalog secrets. Erasure fences already-prepared
saves so they cannot recreate the erased files or keys; newly admitted saves may
persist later authorized rows.

For an Xtream account using its own `xmltv.php`, the lineup and guide share one
key, so a channel's guide ID alone decides its listings: HD, 4K and regional copies
that carry the same ID all receive them, and the answer for a channel does not
depend on which other channels were requested with it. Letter case and surrounding
spaces in the ID are ignored, and when a provider declares a station under several
spellings the channel's own is read first and another only if it has no listings in
the window. Playlists and explicit guide
addresses keep the stricter matcher, where channels sharing an ID must also share a
name, because there the ID and the guide come from different parties.

Settings > Live TV > Guide preferences > **Refresh while open** (Off, or
every 1, 3, 6, 12 or 24 hours; 12 by default; profile-scoped) sets how long a saved
account guide is reused. A chosen interval can outlast the built-in 12-hour default
but never a lifetime the server stated. While the app is in the foreground and the
profile may use Live TV, a low-priority task brings guides that are *already saved*
up to date once they are older than the interval: one conditional whole-guide
request per interval and account, never per-channel requests, and never a first
download for a profile that has not loaded that guide. Playlist-declared guide
URLs are read from the committed catalog without refreshing the playlist;
explicit guide overrides retain precedence. An Xtream account's saved
live lineup is refreshed by the same task on the same interval. Independently,
reading a saved Xtream live lineup can start a background refresh once it is at
least 24 hours old, while returning the committed channels immediately. Off
disables the periodic task, not this stale-lineup refresh or on-demand guide
loading. Playlist accounts and the film and series libraries keep the 30-minute
rule. The periodic task starts one minute after launch, waits at least five
minutes between checks, and backs off from 15 minutes after a failure. Off restores the on-demand behaviour
described above.

A guide request answered with HTTP 429, 502, 503 or 504 is a signal to back off.
After any applicable in-request retries, the account makes no new guide transfer
(per-channel or whole-guide) for five minutes, doubling on each further refusal up
to one hour, or for a longer valid `Retry-After`, capped at 24 hours. The delay
applies to 429 and 502/503/504 responses. Requests needing a transfer during that
period fail with the provider's error without touching the network; reusable
saved listings remain available. The deadline, refusal count, status and granted
delay are persisted in the account's catalog and validated on restoration, so
reopening the provider does not reset the cooldown. A successful guide transfer
clears it. Explicit refresh bypasses the current deadline but retains the refusal
count, so another refusal continues the exponential sequence rather than
restarting at five minutes. Cancellation does not record a new refusal. Guide
backoff does not affect playback or lineup requests.

Server lineups are published before startup guide requests. A pending listing
request from one account must not prevent switching to another account's
channels or requesting its visible listings.

Xtream without an explicit XMLTV URL advertises per-channel guide loading.
Startup discovery and guide preparation warm only the first 12 channels, then
browsing requests its bounded neighborhood. Xtream startup warmup uses the
grid's half-hour anchor so opening the guide can reuse the same six-hour request.
After a lineup reload, the grid rechecks visible coverage even if the channel IDs
did not change. Preparation counts describe that
sample, not the complete lineup. Explicit XMLTV sources still prepare the complete
catalog through one shared index; neither mode opens streams during preparation.

The guide-only filter keeps per-channel sources' unrequested channels eligible
for demand discovery. A successful guide response resolves that pending state
for the requested channels; partial failures resolve only channels with returned
listings. Confirmed empty channels are filtered out, while failures remain
discoverable for retry. Pending channels do not count as known guide matches.
Explicit per-channel source refresh clears window freshness and restarts
discovery, retaining visible programmes and fetching unsampled windows when used.
An ordinary catalogue reload preserves already-resolved discovery state.

Catalogue imports, XMLTV downloads and Xtream per-channel guide requests share
cancellable admission within each IPTV provider instance. They do not compete
for a provider connection. A started transfer finishes without being discarded;
queued catalogue work precedes the next guide transfer. Cached guide reads and
saved playback-locator reads need no admission, and other account instances remain
independent. Teardown rejects queued work; retry backoff does not hold admission.
This intentionally trades waiting behind an active transfer for avoiding its
cancellation and re-download. It does not serialize playback streams or promise
that unrelated provider APIs never overlap.

The bounded-retry comparison used
[Kodi IPTV Simple's XMLTV loader](https://github.com/kodi-pvr/pvr.iptvsimple/blob/f4071e16c747e1a13d4710e249cb03ff11204f17/src/iptvsimple/Epg.cpp)
and [Jellyfin's XMLTV download/cache handling](https://github.com/jellyfin/jellyfin/blob/5b385862fb97201d954a6ac7c9c745d791a738fa/src/Jellyfin.LiveTv/Listings/XmlTvListingsProvider.cs).
Plozz retains its own credential boundaries, cancellation behavior, strict parser,
resource limits and visible failures rather than copying broad fallback policies.
The large-guide comparison also inspected
[Lume's file-backed transport](https://github.com/bilipp/Lume/blob/36d2df31616a6f58cee679b220a0412173b762bf/Lume/Services/Network/M3UClient.swift)
and [guide ingestion](https://github.com/bilipp/Lume/blob/36d2df31616a6f58cee679b220a0412173b762bf/Lume/Services/Sync/EPGSyncManager.swift).
Plozz extends its own temporary-file and streaming-parser infrastructure; it does
not copy upstream code or adopt global cache deletion or success-on-partial-failure.
The generation/query separation also draws on
[Kodi's indexed EPG database](https://github.com/xbmc/xbmc/blob/6a26de1efa2d908d020eec39f9a2c06d554d49a4/xbmc/pvr/epg/EpgDatabase.cpp)
and distinguishes it from
[TVHeadend's in-memory schedule snapshots](https://github.com/tvheadend/tvheadend/blob/941d132fde23f1c22e35175fe2e276f0728295f9/src/epgdb.c).
Neither implementation establishes a speed estimate for Plozz or justifies
replacing its bounded streaming XML/gzip validation with a materialized XML tree.

XMLTV accepts year-, month-, day-, hour-, minute- and second-precision timestamps, compact and
colon-separated numeric timezone offsets, and the unambiguous UTC/GMT/Z labels.
Missing date fields use the start of the specified period (January/first day,
midnight, zero minutes/seconds); absent zones mean UTC, never device time.
Calendar and offset validation remains strict, and ambiguous regional timezone
abbreviations are rejected. A programme still needs an end after its start or
the existing bounded same-station missing-stop inference.
Programme-only feeds can supply exact channel IDs without invented display names
or relaxed station matching. Repeated channel declarations with the same exact
ID combine distinct display names in source order, rather than rejecting the
whole guide. Different IDs remain separate and ambiguous names do not establish
a match. Manual station search includes every declared display name, including
names merged from repeated declarations, while showing the first name and the
safe station ID. Searching never changes an automatic match or saves a correction.
Referenced IDs and declared channels share the channel/text budgets;
repeated declarations still count toward the declaration limit. Declarations
with missing, empty or whitespace-only IDs are skipped without inventing an
identity; they still count toward declaration limits and their display names
remain subject to text limits. Other channels and programme-only IDs remain usable.

Programme titles, subtitles and descriptions select the first nonempty variant
in the requested language, then untagged text, then the first nonempty variant.
The default is the device language, independent of the profile's UI-language
override and audio/subtitle preferences. Matching reuses the shared ISO-639
normalization, including two/three-letter codes and regional variants. Empty
variants never erase usable text. Indexed guide settings include the normalized
language and parser version so old selections cannot pass cache-restore checks.

XML remains strict: malformed markup, unknown entities, external/internal entity
declarations and exhausted resource budgets fail the import, not a partial-success
fallback. Standard external DOCTYPEs do not fetch their DTD. Harmless entity-like
text in comments, processing instructions and CDATA is not a declaration.
`XMLTV_PARSE` diagnostics identify the failing pass, a closed-vocabulary reason,
numeric parser code, line/column and channel/programme counts. They never include
XML fragments, station names, URLs or native error descriptions. Compatible
duplicate and skipped declarations are reported once per metadata pass as counts.
Successful parses requested for channels also report candidate station counts,
retained listings and skipped-row reasons (channel ID, start, stop, missing title,
outside the window, unmatched station or unresolved missing stop). Account index
imports identify themselves as `stationIndex`, not final per-channel matches.
Both account projections and standalone cache settings include the parser version,
so an older empty index cannot mask newly supported timestamps.

`tools/iptv-guide-corpus.py` captures two public XMLTV feeds into ignored local
storage, with hashes and independent exact-ID schedule references. The opt-in
`IPTVGuideRefreshTests` replay those bytes through production networking/parsing
and a controlled single-connection transport; ordinary tests do not download
guides. A separate `PLOZZ_LIVE_GUIDE_PROBE=1` opt-in exercises the public endpoints
through the production downloader and full station-index parser. Neither route
opens a stream or establishes commercial-provider limits. See
[the comparison evidence](live-tv-reliability.md#refresh-coordination-and-real-guide-evidence)
for the measured sample and remaining limitations.

Playlist and imported-file accounts without an explicit or playlist-declared
guide immediately report no guide capability. Both platforms show "No program
guide available" and skip guide warmup and browsing requests instead of showing
"Loading guide...". Channels remain playable. Configured feeds and Xtream retain
real loading, empty-listing and failure states; an empty response does not disable
their guide capability.

Catalogue imports stream into encrypted SQLite staging, not a retained
document or a giant array of media items. They have no legacy 128 MiB document
or 100,000-entry cutoff. Individual lines/records, guide documents and playback
manifests remain bounded; malformed data, unsupported protocols, exhausted
storage and provider errors remain explicit failures. Movies and series are
decoded by page; the guide still holds lightweight channel values for its full
lineup. This is not a claim of unlimited device memory or measured performance
on every older device.

First-import identity generation reuses the same lowercase digest encoder as
durable Live TV identities and compiles the episode-name expression once.
Digest inputs, IDs, classification, encrypted records and atomic catalogue
replacement are unchanged. The opt-in `IPTVPerformanceProbeTests` accepts only
an owned loopback replay through `.build/iptv-performance-source.json` (`url`
and `entries`). It reports reading/staging and final commit time separately.
Optional `verifyRecords: true` computes a sorted-key fingerprint of every
decrypted record, without printing its contents; `expectedRecordDigest` checks
that fingerprint against a baseline. Fingerprinting happens after timing.

An optimized tvOS simulator comparison used two separately captured 102.6 MB
responses with 382,408 entries each (382,407 accepted and one skipped). Fresh
local replay imports took 91–95 seconds before these changes and 63–66 seconds
afterward, with identical per-source fingerprints across all 413,265 resulting
records, including series and seasons. Faster digest formatting supplied most
of the gain; expression reuse reduced the reading stage further. The one-time
upstream downloads separately took 24–30 seconds, including 18–24 seconds before
headers. These small-sample replay measurements isolate app-side work; they
are not end-to-end provider timings or physical-device guarantees.

`IPTVScaleAndRecoveryTests` exercises an 800,005-entry, 50 MB HTTP playlist
through sign-in, encrypted catalogue commit, session restoration and final-page
queries. The fixture includes 2,000 live channels and 798,005 movies. It also
checks interrupted downloads and truncated Xtream arrays beyond 2,000 rows:
failed refreshes preserve the previous catalogue, and complete retries replace it.
These are simulator integration checks, not a reproduction of an unavailable
provider playlist or physical-device performance guarantees.

IPTV HTTP teardown closes request admission before invalidating its session.
Requests still creating their native URLSession tasks are cancelled and drained
first; delivered response bodies are cancelled by final invalidation. Late
callers receive cancellation, not an Objective-C invalidated-session exception.
Cancelling one caller does not close the session for other callers.

Opening Settings also restores each authorized IPTV account's committed channel
catalogue, not just standalone playlist caches. This cache-only operation does
not authenticate, refresh channels, fetch programme listings, or tune a stream.
It distinguishes a missing catalogue from a successfully imported empty lineup
and rechecks profile/account authority after asynchronous work. Reopening
Settings therefore shows the saved channel count rather than "Ready to load"
after a successful account import. Upstream authentication/access refusals are
reported as provider permission failures rather than missing profile membership;
local account/profile authorization checks are unchanged.

The mounted Live TV destination suspends catalogue loading while profile
authorization is unavailable and resumes it when setup or unlocking completes.
New account enrollment and saved channels recover without reopening the tab,
while genuine profile, parental-approval, and server-permission checks remain.

The shared live-channel publication path normalizes each matching name once,
rather than during every sort comparison, and collects language/country facets
from distinct metadata values. It avoids full-lineup copies for absent overrides
and indexes only the visible recent/favorite shortcuts it needs. Sorting moves
lightweight browse keys instead of full channel records. Catalogue and guide
lookups share their immutable presentation arrays and index IDs to ordinals,
rather than duplicating every record in dictionaries; guide sections are assembled
in one reserved array. Publication remains synchronous and validates the complete
replacement before changing the current catalogue. This preserves
all channels, search relevance, ID tie-breaks and profile filters; it does not
cap the lineup. `LiveTVLargePlaylistHostedTests` measures the synchronous
publication of 10,000 and 100,000 channels in both sort orders with a one-second
budget. That focused budget is not an end-to-end import, memory, frame-pacing,
or older-hardware guarantee.

Private URLs and authentication headers remain in Keychain credentials and
encrypted catalogue records. Playback uses an account/revision/session-fenced
locator and a provider-owned loopback proxy. It forwards authorized headers
only to the original origin, rewrites HLS playlists and supports byte ranges.
Opaque proxy paths preserve only verified `m3u8`, `ts`, `m2ts`, and `mts`
suffixes, never original filenames. The suffix must agree with the encrypted
upstream URL. Known raw transport-stream URLs use Aether's regular live-source
path rather than its HLS-only native bypass; HLS retains native playback,
including fragmented MP4. Hosted tests require a rendered frame and advancing
time through the authenticated proxy on both platforms. Opaque or otherwise
undeclared HTTP addresses receive a bounded content check before engine loading:
at most 1,024 consumed bytes and a 15-second request/resource deadline. Manifest
bytes select native HLS (including fragmented MP4); framed MPEG-TS selects raw
ingest, regardless of a missing or generic MIME type. Other bytes go to Aether's
container probe rather than being assumed to be HLS. The check closes before
playback opens its request, so it adds a sequential request for these addresses,
not a simultaneous provider stream. It applies to legacy direct HTTP channels
as well as account-backed proxy URLs; declared formats skip the extra check.
Cancellation or replacement retires the owned check, and an HTTP refusal is
reported rather than retried on another route.
The proxy observes player disconnects while waiting for upstream headers or
body data, cancels its native HTTP tasks, and drains owned request work on close.
Within one live proxy, root requests are serialized so duplicate player probes
cannot open two long-lived channel streams. HLS child resources remain
independent. An IPTV channel replacement waits for prior owned lease cleanup
before publishing its URL to the player; intentional multiview panes keep their
separate ownership.

Preview/Watch admission is separate from its presentation commit. Admission
rejects stale intent before stopping an existing stream; after cleanup, current
intent and authority are rechecked, then the UI commit and replacement
publication run without an intervening suspension. In particular, clearing a
preview's `pendingRequest` must not cancel its SwiftUI task during cleanup or
let an old-player teardown erase the replacement's selected channel.

Upstream HTTP failures retain their status with an empty, sanitized response.
Authentication, access-block, and rate-limit refusals are latched for that proxy
so native retries cannot repeatedly contact a rejecting provider. HTTP 451 is
an access restriction, not evidence of an invalid password or a codec failure.
The live engine retains this typed refusal for the current playback attempt
even if AVFoundation later reports a generic load failure. These safeguards do
not add automatic channel reconnects or guess another output format, guarantee
that the provider immediately releases its connection slot, or enforce a
subscription limit across different devices.

Ambient cookies and credential stores are disabled. HTTP remains unencrypted;
use HTTPS when available. HLS/file playback does not establish DRM, DASH,
browser-login, or remote AirPlay receiver support. Credential-protected artwork
is not currently resolved; credential-bearing artwork URLs are not published
into ordinary item caches.

**Settings > Servers > account > Edit connection** reconnects an account without
changing its account identity or losing profile watch state. New credentials
use a fresh encrypted catalogue; the existing connection is replaced only
after authentication/import and persistence succeed. A removed account,
changed credential revision or switched profile invalidates an in-flight form.

Existing legacy sources remain intact. Their details offer **Connect as IPTV
account** for URL sources, preserving the name, URL and guide order.
This is additive, not an automatic migration: disable the old source
after connecting to avoid duplicate channels. Existing source approvals,
favorites and manual guide mappings are not silently reassigned. Legacy source
editors and encrypted imported-file archives retain their existing bounds and
compatibility; new account/file imports use the disk-backed path.

Source setup appears only after the initial source reload, server enrollment,
and library-catalog restoration have established that there are no channels.
The setup mesh uses the current profile and accounts' last displayed Home artwork
colors, or a subtle Plozz tint if Home hasn't supplied any. Setup doesn't load
Home or fetch artwork. The mesh follows the theme, stays still with Reduce Motion,
and disappears when gradient backgrounds are off. Empty setup has no video scrim.
Reduce Transparency replaces the native glass with a solid panel.
Pending catalogs keep the page layout in place with non-focusable skeletons for
the info artwork/text, category column, channel logos, and programme cells. They
share the loaded guide's sizes/insets and Home's neutral fills/shimmer, including
Reduce Motion behavior; normal startup never replaces the page with a loading
message. The storage-opening stage uses that same layout. Already-loaded
channels remain browsable while other sources finish. Library failures use the
unavailable state and can retry both library and external sources.
On Apple TV, the pinned guide's horizontal gutter is measured from the physical
viewport, like the rail itself, so title-safe-area changes during entry do not
shift or resize the skeleton or loaded guide.
The shell keeps this clearance while Live TV temporarily suppresses navigation
to focus its first channel or restore guide focus. Navigation visibility and input
remain gated; the full-screen video and native Search use their own full bounds.
The guide background still reaches the trailing screen edge, but channel and
programme controls retain the guide's inner gutter on both sides so their focus
outline stays fully visible, including in right-to-left layouts.
An empty configuration does not contact a public feed or play an unsolicited
channel. Add your own M3U playlist or use an authorized
connected server. Plozz does not provide or offer a public channel catalog.
On wide Apple TV layouts, **Set up Live TV** spans two lines, centered vertically
beside the choices inside one rounded glass panel. At narrow widths and
accessibility text sizes the heading sits above them without a forced line break.
Each choice has one label and a plain forward chevron. Inset dividers separate
the rows; only the focused row gets a filled highlight. Choose **M3U playlist
or Xtream**, **Jellyfin, Emby, Plex** (one server action), or **Automatically
generate channels from your libraries** when library setup is available.
Custom channel creation remains secondary.
Enabled sources are combined;
adding one does not replace another. Channels become available before guide
loading finishes. There is one unified
channel guide, not separate Channels and Guide tabs. It groups up to three
**Recently watched** channels first, then **Favorites**, then the full filtered
channel list. Empty groups are omitted. Recent and Favorite entries are
independent shortcuts: a channel can appear in both and always remains in the
main list. Each section/channel occurrence has its own stable row and focus ID.
Search, categories and view filters apply across every group.
Search, categories, sorting and Favorites survive opening the player,
returning to the guide and refreshing sources.
Favorites and recent channels are saved per Plozz profile and restored across
sessions. Initially empty or temporarily unavailable source catalogs do not
erase saved IDs. Unreadable preferences are not overwritten, and failed writes
offer a retry rather than displaying an unsaved change as successful.
Search text remains session-scoped; browse selections are saved locally with
the profile. Playlist addresses, optional guide
addresses and their order, source names, and enabled states are stored securely
per profile. Server sources store an account reference, not duplicate credentials.
View preferences and source management live in **Settings > Live TV**.
**TV sources** is the first section on the Live TV settings page on both
platforms, with a regular-sized **Add source** button in its header. Saved
sources open directly from this page; there is no separate Sources drill-in or
truncated list with an All sources row. Up to four sources use their natural
height. Longer lists reuse `FadingScrollView`, measuring the rows to show four
complete sources and half the fifth with the existing directional edge fade.
Long names and source errors contribute to the measured height rather than
being clipped. Scrolling or remote focus reaches every source without moving
the following settings down by the full list height.
Saved sources use icon/name/status rows instead of repeating every control and hostname.
Provider/type and status share one secondary line, with compact row insets rather
than another full layer of group padding. Long content can still wrap.
Playlist icons on TV, iPhone, and iPad optionally load the source origin's favicon, with a generic
fallback; no playlist credentials or third-party favicon service are used.
GitHub repository and raw-file URLs use the generic icon rather than the hosting site's mark.
Connected media servers reuse `ProviderBrandMark`, including the same Plex,
Jellyfin, and Emby logos and focus-aware colors used elsewhere in Settings.
Their identity comes from the active profile's account metadata, not their
user-entered name or a credential lookup while rendering. Unavailable account
metadata retains the generic server icon.
Each source opens its controls and diagnostics on a child page with Back.
**Plozz channels** follows the sources, with the guarded **Auto-create channels from
your libraries** switch and a separate **Manage channels** action. The toggle label
explains the action directly, without a detached section footer. Turning automatic
channels off leaves custom channels available. **Guide & browsing** labels its root picker
**Live TV opens to**, with Categories or Guide as its value. **Channel order** is
also a root-level menu, offering Channel number or Name without opening a child
page. Guide preferences and channel visibility have child pages. Single-line
TV navigation and menu rows share the standard form height; configured source
rows retain their compact sizing. Mobile retains its network playback preference. **Tools** contains
source refresh, channel availability checks, and guide coverage when applicable.
Source management remains PIN-protected while ordinary browsing preferences stay
available without unlocking source mutations. On Apple TV, child pages stay
inside the Settings workspace. Custom channel creation/editing and save dismissal
use the same page navigation.
The guide's separate Sources presentation also opens channel checks directly,
without requiring Plozz channels to be available or open first.
On tvOS, Generated channels is a bounded scrolling group with focusable,
read-only rows. It shows four full rows and half of the next row to hint at more
content; Up/Down browses the lineup and leaves it at either end.
Custom-channel actions and menus use the shared form sizing, and Source
libraries uses the same multi-select check rows as other Settings pages.
Genre and ordering rules are explicit controls, without a one-off Comedy preset.
Guide lookback/lookahead use native value menus on TV so all day choices fit
the fixed detail column without overflowing horizontal pills.
Child pages inherit the workspace background rather than drawing a second
gradient. Hidden-channel restoration also lives in its detail pane.
Setup and source pages reuse Plozz's shared settings groups, row labels,
switches, focus/card styles and page heading.

**Manage IPTV channels** is available from Categories on mobile and Manage
channels in the TV sidebar. Category choices are scoped to the configured
source and profile, so equally named groups from different sources stay separate.
Automatic follows the regional filter, Show overrides it, and Hide excludes the
category. A hidden membership wins when a channel belongs to several categories;
an individual Show channel exception wins over category/regional filtering.
Manual channel hiding and scan exclusions remain separate.

Management links use shared disclosure labels with group-owned padding.
Visibility uses a native menu on iPhone/iPad and a disclosed selection page
on TV. Hidden-channel recovery uses native secondary action buttons aligned
to the trailing edge; narrow widths and large text place the action below the
description rather than squeezing it.

The optional regional filter includes channels matching **any selected country
OR language**. It uses supplied tags, normalizing known codes/English names, not
guesses from channel names. Nonmatching and untagged channels appear in the
searchable **Hidden channels** page with a reason and a Show channel action.
Nothing is deleted. Reset category and region visibility retains individual
hidden channels, scan exclusions, and favorites. Settings also offers this reset.
Non-IPTV providers are not region-filtered.

Favorite category follows membership after refresh without writing a favorite
record for every channel. Individual favorites survive unfavoriting a category;
individually removed favorites remain exceptions. Rules follow new channels in
the same category, while a renamed category is a new choice. Category, region,
and individual exception choices participate in the existing profile-scoped
Live TV sync; browse filters and recent playback remain local. Hidden channels
are excluded from guide/search, pickers, and Home without stopping playback
already deliberately started.

On iPhone/iPad, Sources and its grouped detail pages use a scroll-based settings
surface rather than embedding multiple navigation links in one native List cell.
Saved sources appear first as compact icon/name/status rows. Each opens its own
page for enabling, editing, checking and removing that source; guide policy and
diagnostics sit behind named links rather than expanding every source inline.
Each tap pushes only its selected destination, and Back returns one level.
This applies to both Settings and the Live TV toolbar's Sources entry.
Channel, guide and access failures appear beside the affected enabled source,
using the shared theme-aware inline error style and naming failed guides.
On mobile, the source row, error and Retry stay together as one item, including
inside the bounded settings list.
Retry shows an inline loading spinner and label, prevents duplicate taps, and
briefly retains feedback even when the provider refuses the request immediately.
During a source Retry, that inline indicator replaces the source's loading
subtitle and page-wide loading indicators instead of showing duplicate spinners.
Source Retry refreshes only that playlist and its guides, or that server; it
preserves other sources' channels, errors and in-flight server-guide requests.
The source detail page offers the same error and Retry. Page-wide storage,
configuration, enrollment and profile-access failures appear above the source
list rather than in a duplicate generic footer. Provider access errors are
reported as received, not interpreted as proof that an IPTV trial expired.
When embedded in a native List, the iPhone/iPad Sources pane clears its row's
background, separator, and extra insets, so the shared settings gradient and
group keylines continue through the whole page rather than an opaque inner panel.
The mobile welcome screen places its heading above a single rounded glass panel.
Inset dividers separate full-width buttons without adding row backgrounds or
shadows. IPTV setup uses the same settings-page background
as the other setup sheets. The media-server choice identifies Jellyfin, Emby, and
Plex without implying Plex is limited to guide listings. Actual server setup,
permissions, and playback availability are checked during enrollment and tuning.
Modal sheets have an icon-only Close control,
distinct from the form's Add/Save action. Source choices cover playlist URLs,
local files (iPhone/iPad), and connected media servers. Playlist fields keep their
labels visible while editing and show example URLs instead of repeating labels
as URL placeholders. Primary setup actions use full-width Settings rows with
at least 64-point height on Apple TV and 44-point height on iPhone/iPad; removing
a guide is a labeled action beside its URL on Apple TV and an accessible
44-point icon button beside the field on iPhone/iPad. New playlists start with
no guide fields; Add guide reveals the first, then Add another guide reveals
additional fields. Existing guides remain visible when editing. Guide mapping
on mobile is offered only when explicit or discovered guides exist. Both playlist editors
limit guide fields to 32 and retain explicit guide priority. Adding a URL still
checks and saves in one action; canceling or failing validation writes nothing.
Add/save/import and server-check actions use the app's filled primary pill,
with the palette's inverse text color, so the next step stays visible even
without focus. Canceling a check uses the secondary treatment.
The Add a source section uses concise playlist-URL, local-file and supported-server
labels rather than repeating the section's action in a subtitle.

Rendering source choices does not resolve server credentials. Profile account
selections are observable model snapshots, read back from durable storage after
membership writes and refreshed when profiles are imported or reset. An unset
selection remains distinct from an explicitly empty selection.
An unreadable membership suspends account access rather than inheriting the
household account set. Account reload and foreground recovery retry only
unconfirmed selections; rendering never retries Keychain. Cloud capture retains
the previous membership record during that failure, and setup transfer waits
for confirmed selections instead of exporting a temporary access denial.
Catalog display state checks the current in-memory profile/account admission without reopening
the secure source store. This display state is not an operation permit: catalog
publication, scans, imports and mutations retain their fresh durable-source and
parental-authorization checks.
Sources admission compares actual playlist/server settings and current authorization,
not the Cloud sync checkpoint stored alongside them. A checkpoint-only write must
not revoke an open Sources page, discard a pending channel refresh, or stop channel
checks. Checkpoints remain intact in secure storage; real source edits, account
changes, profile locks and parental-approval revocations still invalidate old work.
An open Sources page also observes profile-scoped local and synced source changes.
If a real configuration change invalidates its snapshot, it cancels the old work
and restores the newly authorized cached catalogue without requiring Retry or
reopening. Changes while inactive wait for normal presentation admission; they
never bypass a profile lock or re-enable a deliberately disabled source.
App and Sources admission use the same provider-aware identity check: only an
active, locally present Plex account can owe a server-user choice. Sync can
record pending questions before an account's provider is known; a marker that
later resolves to IPTV, Jellyfin, Emby, Silo or a network share must not block
Live TV. These markers remain stored, and genuine Plex questions still gate
access until answered; no identity or PIN requirement is cleared by this check.
Diagnostic builds record Sources admission transitions and rejection stages in
the bounded `HandoffDiagnostics` journal under `SOURCES`. These distinguish app
entry gates, runtime invalidation and changed catalogue authority without logging
profile/account names, identifiers, credentials or source addresses. The mobile
Settings host also records which app-entry conditions are pending.
Earlier prototype builds did not store Favorites or Recents on disk, so there
is no prior in-memory history to migrate on the first updated launch.

- Browse, search names/numbers/categories/sources, filter and sort.
  Live TV opens to Categories by default. The profile-scoped **Live TV opens to**
  preference in Settings > Live TV can select Guide instead. On Apple TV this
  applies when returning from another destination, even if the guide stayed
  mounted. Guide restores an available selected channel without an extra remote
  press; opening and closing app navigation without changing destinations
  preserves the current focus.
  Narrow windows show a grid of category tiles and an All channels tile, each
  with its eligible channel count. Selecting a tile opens that category's guide
  without tuning; Categories returns to the directory and its previous position.
  Counts exclude hidden/filtered channels, deduplicate multi-group membership,
  and do not change with the current search query or selected category.
  Eligibility/catalog changes refresh counts; category/query changes reuse them.
- Select a channel logo to open its Play, Favorite and Hide actions. The
  right-hand programme/channel-name area plays directly; long-press actions
  remain available there.
  Hidden channels are excluded from Search and every guide section for this
  profile. Restore them in Settings > Live TV > Hidden channels. Returning to the
  guide applies restored visibility to rows and categories even when the lineup
  and browse filters have not changed. Hiding retains
  their favorite/recent metadata and source data, and does not end deliberate
  playback. After hiding, focus goes to the next remaining row, or the previous
  row when the hidden row was last; another occurrence of that channel is not
  a replacement. An all-hidden catalog explains where to restore channels.
- Search transforms the current screen rather than opening a second results
  dialog. Apple TV uses the native inline search keyboard above the familiar
  channel/programme rows; mobile uses native toolbar search without
  reserving the hero's height or keeping a separate search row above the tiles.
  Both use the same query and filtered catalog, without truncating channel matches.
  Channel search also shows matching categories above its channel results.
  Category matches use the same active browse filters and hidden-channel rules;
  a channel-name match alone does not make its unrelated category a result.
  Selecting a category closes Search and opens that category at the first guide
  row without tuning a channel. Back without selecting a category still restores
  the previous guide position. Mobile searches both channels and programs across
  categories, restoring the prior category on Close; TV retains its separate scopes.
  The programme grid uses a native collection view with reusable UIKit station
  and programme controls and a pinned time ruler. The standalone Apple TV guide
  places one stationary glass panel over the full-screen channel preview; it
  uses an opaque panel with Reduce Transparency or increased contrast. Channel
  details sit just above that panel: an unscheduled channel shows its category
  and name, and a scheduled programme keeps its timing even without a synopsis.
  Missing text leaves more of the picture visible above the title, without
  moving the grid as focus changes. Search
  retains its separate hosted-row collection, keeping keyboard-collapse scrolling
  aimed at the actual result.
  Stable row identities and cached row configuration avoid rebuilding unrelated
  rows as focus moves. The native layout computes frames only for the requested
  viewport, using the guide's shared Dynamic Type-scaled row and section-label
  metrics. It can jump directly into a 100,000-row catalog without a synchronous
  full-catalog self-sizing layout pass. Guide lookup indices are refreshed
  with catalog/filter changes, not rebuilt for every scroll callback.
  Guide-window preparation uses those indices for the current occurrence instead
  of scanning from row zero. A removed Recent/Favorite occurrence still falls
  back to the first remaining occurrence. Server authorization and guide mapping
  lookups inspect only the requested 12/48-row neighborhood, not every channel's
  reference or mapping, including while the category pane opens.
  Category selection uses normalized category-to-channel offsets built with the
  catalog/facets. Multi-group aliases do not duplicate channels; hiding, scan
  exclusions, metadata overrides and catalog replacement refresh the index.
  The large-catalog regressions cover repeated selection and deep neighborhood
  lookup; simulator timing does not establish physical-TV frame pacing.
  The current category remains identified. Leaving Search restores the
  original guide occurrence and time position; the video stays in the same player.
  On Apple TV, Back works from both the native keyboard and the results.
  Completing programme-focus restoration retains that focus; it must not request
  another native Search focus update that sends selection back to a different row.
  Search has a full-screen, transparent navigation host rather than an inset
  sheet. The old guide fades away, then the native search surface fades in
  without sliding down; closing reverses that handoff. Reduce Motion removes
  the fade timing. Temporarily opening playback or another sheet hides Search
  without discarding its query or results host.
  App navigation is suppressed before the TV keyboard opens and stays suppressed
  through closing and guide-focus restoration, so Back does not briefly open the
  native navigation menu or pinned rail.
  Live TV is the root of its native navigation stack, with no hidden empty page
  for Back to expose. Its shell sends Search/playback chrome visibility directly
  to that owning stack, restoring native navigation while browsing. With native
  navigation, watching uses a real fullscreen presentation above the tab shell,
  rather than relying on a root toolbar preference to hide its menu chip.
  The existing playback owner transfers the same engine's output view into
  that presentation and back; it does not create another engine or reload the
  channel. Pending startup survives the handoff. Presentation does not slide
  the picture in, and dismissal restores the retained guide before restoring
  its focus. The custom pinned rail
  retains its existing chrome coordinator.
  Live TV also participates in the profile's Hide or Reorder Navigation list,
  alongside Home, Search and the other destinations. Settings remains visible
  but can be moved. Press-and-hold Hide keeps focus at the vacated list position;
  Move Up/Down follows the moved item.
  Pinned navigation reveals its selected row before requesting native focus,
  including Settings or another destination below a long list's visible area.
  An open request expands the complete panel instead of leaving a thin backing
  at collapsed width. Collapsed icons have no panel behind them.
- Wide TV screens pin Search and an independently scrolling category list
  to the left of the guide. Search never scrolls away
  with either list. Select a category directly; Right enters its guide.
  Mobile windows with at least 700 points of content width and 500 of content
  height use the sidebar, including roomy phone layouts. Narrow iPad windows and
  short landscape windows use the same category directory as narrow phones.
  On iOS, Search and More share one native navigation-toolbar group. Back and
  the category dropdown have separate native surfaces. Browse actions use
  standard native button sizes and system Liquid Glass rather than custom
  backgrounds. Mobile search expands in the header, temporarily hiding browse
  controls and the category sidebar; its separate Close button remains outside
  the input.
  The category heading and tile grid share one content keyline; category
  columns and rows use the same gap. Only the timeline guide uses edge bleed.
  Narrow guides expose Search directly, with Filters and Multiviews in More,
  without a Now shortcut. All mobile Live TV layouts open Settings from More
  rather than showing a separate profile shortcut.
  Apple TV reserves 384 points for categories on wide layouts and 320 on narrower
  sidebar layouts, without shrinking category text. Mobile sidebars use
  200, 224, or 272 points according to available width.
  Its sidebar runs the full content height, beside both the channel details and
  guide. Loading and loaded layouts use the same two-column container.
  The category panel collapses when native focus enters the TV guide;
  channel details and the same mounted guide expand into its space without
  resetting the channel, vertical position, or time. A leading-edge move out of
  the guide reveals the panel and restores its last focused control or category,
  even when that category is not the selected filter. The collapsed TV pane keeps
  its native scroll view mounted, disabled, and hidden from accessibility, preserving
  the exact category viewport. Returning focus does not center an already-visible
  category; it stays at the same vertical position. Unavailable controls fall back
  to the selected category, scrolling only as far as needed to reveal it.
  Back closes Search and restores its sidebar Search control; the next Back
  belongs to native app navigation. Internal
  programme-to-programme moves keep their normal timeline behavior.
  Once a category-entry focus request completes, transient focus loss during
  native fast scrolling must not re-arm its eligibility gate. Only a new
  entry request or a real native focus departure to another region may gate
  the other controls; otherwise an offscreen selected category can leave every
  visible category disabled. Real menu round trips restore the remembered
  control before releasing that gate.
  Left/Right continues across the guide normally. Exactly one leading press
  from the far-left channel column (far-right in RTL) must enter categories,
  without entering them early or also opening app navigation.
  A separate leading press from the panel should reach the app menu.
  The guide's boundary recognizer gives ancestor horizontal navigation
  recognizers a failure dependency: they wait until the guide decides whether
  it owns the press. Otherwise window-level navigation can begin before the
  guide receives the press and expand over the focused category. Non-boundary
  input fails immediately, preserving normal guide navigation; boundary input
  remains owned through release.
  Remote regressions use the production destination handoff and full native
  tab layout, checking ordinary, rapid, and held input in both directions and
  with preview enabled and a non-default category selected. A native-focus counter
  detects transient focus theft;
  screenshots must also be checked for expansion without a focus change.
  The opt-in `PhysicalDiagnosticInputTests/testExistingLiveTVRevealsOnlyCategories`
  checks the existing foreground app without installing, relaunching, selecting
  channels, or changing settings; enable it only in an agreed physical testing window.
  With pinned navigation visible, the Live TV controls also clear its title-safe
  margin; native top-bar/sidebar styles keep their tighter leading spacing.
  The selected category uses a checkmark rather than a second focused-looking
  box. Favorites are grouped in the guide, not a separate sidebar button.
  The More menu is gone: sorting, Live previews, Favorites-only and guide-only
  preferences are in Settings > Live TV. Sources and Guide time remain
  directly available through channel/programme context menus; failed or empty
  imports also expose Sources beside Retry.
  On Apple TV, a compact “Enable live previews?” dialog appears on each profile’s
  first Live TV visit with available channels after installing or upgrading to
  the new placement prompt, unless the profile already chose in Settings.
  Behind the guide initially has focus. Focusing it or
  Top right pans the silent illustrated broadcast behind a stationary miniature
  guide or inside its corner picture. Both illustrations start with the cable
  car clear of the title and hold that frame with Reduce Motion. No channel
  is tuned until selection. No preview and Back both keep
  previews off. Settings > Live TV > Guide preferences > Live previews changes
  placement later. A previous on/off answer or a style saved by an older build
  does not skip the prompt. After an explicit choice it does not appear again
  for that profile. Filter saves do not count as a choice. Inactive,
  backgrounded, or unauthorized profiles cannot answer the prompt. iPhone and iPad
  retain tap-to-play and do not show this prompt.
  The loading and populated guide share one view so loading the first channel
  after unlock doesn't clear its focus and cancel an authorized preview.
  On Apple TV, Back from a guide row focuses Search without scrolling the list.
  Back from the controls goes to the
  surrounding app navigation. Holding Select on a channel/program also opens
  its context menu with Search channels, Sources, Guide time when available,
  and Back to top. The sidebar's bottom clock remains removed.
  The channel/program context-menu Back to top action remains and does not
  reset the selected time.
- Compact category choices use an explicit navigation list with checkmarked
  selections, not nested system Picker presentations inside a sheet. Sorting
  uses the app's standard Settings controls.
- The guide sits in one rounded tray with roomier channel rows and
  quieter programme tiles. Logo plates, channel tiles and the outer tray use
  shared content radii. Standard TV rows are about 72 points tall, with
  140-point logo columns and 16-point row spacing.
  On first entry, focus moves to the first available channel's current programme
  to the right of its logo. With no guide data, the channel-name area remains
  separately focusable and playable. Missing-listing gaps have their own focus
  identities rather than pretending to be programmes. Subsequent playback/Search
  returns keep their remembered row; an explicit visit to a logo is still
  preserved when returning from browsing controls.
  Native glass illuminates the focused station plate; resting plates have no glass.
  Artwork fits without stretching, with 20-point side and four-point vertical padding.
  Guide, Search, preview metadata and the player use the same `ChannelLogoArtwork`
  component. Every logo keeps its full-tile plate, including native-focus controls.
  Detected source backings are extended unchanged, including white boxes inside
  transparent margins. Otherwise a restrained, desaturated brand tint sits over
  a light or charcoal plate; even a small bright wordmark can require charcoal.
  A quiet perimeter stroke keeps
  the standalone plate boundary visible. Native controls let the system focus
  surface show through the plate without dimming the artwork or adding an outline.
  Boxed source colours remain intact.
  The existing shared hero preparation cache and synchronous memo resolve the
  logo and its backing together, so a warmed guide logo appears immediately in
  the player without another fetch. Hero/search/player sizes and plates remain
  independent of the full-row guide treatment.
  Plozz library channels without supplied artwork use the locally rendered Byline:
  a prominent, original-case channel name above a small pixel-mascot and Plozz
  signature. Both share an inset leading edge; the signature is lifted away
  from the bottom corner. Category moods tint the active theme's opaque surface:
  cinematic blue, playful amber, calm green, warm rose, intense terracotta,
  mysterious plum, and imaginative indigo. Light, Dark, and Black keep their
  own surface and text contrast, including increased-contrast borders.
  Automatic group keys and custom recipe genres determine the mood, never
  translated or renamed display titles, current programmes, or provider order.
  Unrecognized categories and mixed custom moods use a neutral field; unfiltered
  movie-only channels use cinematic blue. Studio/director channels use cinematic
  blue without guessing their content, and decade channels use warm rose.
  The guide and player carry the same mood to the shared renderer. No saved
  channel identity, schedule, recipe, or sync format is changed by this styling.
  Real source logos still take precedence; missing
  external-channel logos keep their ordinary name fallback. No network service,
  generated image asset or per-channel manual design is needed.
  Station tiles show only the logo, or a name fallback when artwork is missing,
  rather than repeating names, numbers and badges beside it. Names and numbers
  remain searchable and available to accessibility; the focused channel's name
  and full programme title remain in the hero.
  No second surface surrounds the logo backing. Programme surfaces are quieter,
  with lighter-weight 26-point TV titles and the standard Plozz system font,
  not a separate rounded face.
  A small Liquid Glass surface anchors Search on the left; compact windows
  retain the glass control group. Programme cells do not create individual glass
  surfaces. Glass reduction preferences and Reduce Transparency use the existing shared
  fallbacks. Guide focus uses a crisp rounded outline and tonal fill, with a
  solid high-contrast treatment under increased contrast or Reduce Transparency.
  Focus outlines pair a bright outer edge with a dark inner keyline so white
  artwork cannot hide focus. Both strokes sit inside the existing rounded bounds,
  with no extra gutter, and strengthen under increased contrast.
  Focus and selection never swap the button's structural identity.
- The preview spans the screen width behind the upper guide. One continuous
  fade reaches the page colour before the video's lower edge; the date/time
  header no longer starts an opaque panel. The tray begins at five percent
  opacity rather than disappearing completely, then grows more opaque lower
  down, with a solid fallback for Reduce Transparency or increased contrast.
  A compact, noninteractive Now pointer sits just below the fixed time ruler,
  with a small shadow for contrast rather than a line through the channel rows.
  A subtle fill marks elapsed time inside programme cells, no-guide rows and
  gaps between listings, staying aligned with the pointer when the timeline
  scrolls or categories open or close. The pointer uses the rows’ time scale
  and scroll offset without a second position animation during the 280 ms reveal.
  It disappears when the current time is outside the visible window. Wide
  guides retain the time ruler and pointer even when
  no channel has listings. On no-guide rows this indicates elapsed clock time,
  not a known programme duration; channel names remain stationary. Compact
  channel-only layouts without a time ruler do not imply programme progress.
  Shared smooth edge masks dissolve rows underneath the fixed time header and
  programme cells at the horizontal viewport edges. The guide has no bottom
  fade and extends to the TV screen's bottom and trailing edges in both Search
  and normal browsing, without a trailing gutter or rounded trailing edge;
  the sidebar controls retain their safe inset. Touch layouts retain their
  bottom safe-area clearance. Each remaining fade ramps in only
  when content extends beyond that edge, keeping reached endpoints readable.
  Programme containers match the full height and corner radius of their station
  logo plates. Row spacing still separates channels; time widths and inner text
  padding are unchanged.
- **Sources** adds, edits, pauses and removes playlists and connected servers.
  Playlist checks finish before saving, and stale editors cannot overwrite a
  newer source. Guides are optional and can be added, removed or reordered later.
  The address can describe an M3U channel list or a direct HLS stream. A direct
  master or media manifest imports one channel, not one channel per segment.
  Channel-list entries can also point to HLS streams.
  Playlist downloads parse incrementally, with bounded line buffering rather
  than a retained raw response, full decoded string and split-line array.
  Legacy source imports accept up to 100,000 entries and 128 MiB, with a 64 KiB
  line bound. New IPTV account imports use the disk-backed path described above.
  An exact 100,000-entry network fixture exceeds the previous 20 MiB ceiling
  without truncation. Parsed response caching has a separate 64 MiB budget;
  guide bodies retain their existing limits and cannot reuse playlist validators.
  Imported files use authenticated, chunked encrypted archives and incremental
  parsing; legacy encrypted files remain readable. Failed replacements retain
  the original, and incomplete or tampered archives cannot publish a catalog.
  Source details retain playlist/skipped-entry counts, guide matches, loaded
  listings and per-feed failures; the guide overview shows loaded coverage.
  Settings restores authorized cached channels and guide statistics without
  starting network requests merely by opening Sources. Refresh sources loads
  fresh data there; source changes refresh the retained Settings catalog.
  Failed sources do not block successful ones or erase their last-good data.
  **With guide listings** filters populated channels without changing source
  authorization or stopping a hidden, deliberately watched channel.
- Guide retains all channels, even if none has a schedule. Unknown intervals
  remain honest gaps; they do not hide channels or shift later programs under
  the wrong time. Channel buttons still tune live without guide data.
  Missing listings show the channel name to the right of the logo in place of
  a program, without inventing a show title, start time or duration. Real
  listings still show their programme title. Entirely unlisted rows
  keep that label stationary rather than drawing an empty six-hour program.
  Detailed diagnostics remain in Sources, not repeated on every channel.
  A focused missing-listing row can show a loading, failed or not-yet-requested
  state. Program details identify the selected guide source.
- On wide screens, the station/logo column stays fixed while program rows scroll
  horizontally through a shared timeline. It starts at six hours and adds six
  more as the viewer nears the end, up to seven days. Rows render nearby
  programmes; guide data loads around the viewed time, not all seven days at
  once. Returning from Search restores the browsed time and its extended span.
  The time ruler stays above the vertical list and follows the same horizontal
  offset, with day labels after midnight. When the Apple TV guide contains
  multiple groups, the current group has a full-width heading above the clock
  labels, on the same leading edge and in the same type as the group headings
  between rows. A channels-only guide keeps the compact ruler.
  Guide time in the context menu retains the date and Earlier/Now/Later controls.
  Earlier/Later shifts the window in two-hour steps. The default is one day
  back; playlist guide retention or an account's replay window can extend that
  to seven days. Listings are only available when supplied by the source.
  The forward limit is seven days.
  The time anchor does not jump at the half hour while browsing; **Now** recenters
  it on the current wall clock. The header pointer tracks that same clock.
  Focused programme details above the grid show the full title and broadcast times,
  including for very narrow cells.
- **Replay** opens a past programme on an IPTV channel that advertises a
  compatible archive. **Watch from Start** opens the recorded portion of a
  programme still airing, up to the time requested. Neither requires that
  Plozz was playing the channel earlier. Open programme details or the guide
  cell's context menu; selecting a replayable past cell also starts replay.
  **Watch channel** still tunes live. Archive playback ends at the end of
  the recording and does not record the channel or fall back to live.
  Programme search covers current and upcoming listings; browse earlier guide
  times for past programmes. Replay is not available in Multiview.
- Wide-guide stations, programme cells and horizontal scrollers share one scaled
  row height. Short programmes and clipped edge intervals cannot enlarge an
  entire row through timestamp wrapping, including cells outside the viewport.
  Wide cells prioritize titles rather than repeating timestamps/progress bars in
  every row. The UIKit timeline fades the leading edge of a programme already
  in progress at the start of the guide. A visible slice shows a title only if
  the full title or at least two whole words plus an ellipsis fit. Compact touch cards retain times.
  Their time widths remain accurate, and full titles/times remain available
  through accessibility and programme details.
- iPhone and narrow iPad windows use compact rows with horizontally browsable
  program cards; no-guide rows put the channel name beside its logo.
  Video stays above the scrolling list. Touch browsing does not automatically
  open streams; selecting a channel starts playback, and returning leaves its
  preview visible. Use Watch channel to reopen playback.
- Select a channel or its currently airing program to watch real video.
  Past/future programs open details, not a pretend future broadcast.
  The live host exposes real buffering,
  failure/retry and live transport state rather than a fabricated VOD timeline.
  Recently watched records only deliberate fullscreen viewing after the matching
  source is playing and has presented video. Automatic previews, failed startup
  and stale callbacks do not count. Revisiting moves a channel to the front.
  Next/Previous snapshots the filtered guide order, deduplicated by channel, when watching starts, so
  promoting a channel into Recents cannot make transport bounce between stations.
  This channel history never writes movie/episode progress or watched status.

Straight Up/Down browsing initially enters each channel's currently airing program
(or its current guide gap), independent of how wide the previous program was.
Only the active row exposes its other programs. A deliberate Left/Right press,
horizontal focus move or timeline drag hands navigation back to tvOS's ordinary
spatial behavior. **Now**, playback's current-time restoration, or a fresh guide
restores current-program entry. Explicit focus restoration still takes priority,
and VoiceOver keeps unrestricted native navigation. No after-the-fact focus bounce
or invisible focusable target is used.

### Preview display mode and original titles

On tvOS, all guide previews, including Plozz channels, leave dynamic-range and
refresh-rate matching off. They keep the Apple TV's configured menu format
(SDR when that is the menu default), without changing system settings. Opening a
channel full-screen enables matching; returning to the guide disables it even
when Keep watching while browsing retains the player. Multiview still has one
display owner, independent of which pane supplies audio.

Plozzigen applies this policy before source loading with explicit host-owned
display criteria for previews, not AVKit-owned matching. Ready SDR players change
policy in place through AetherEngine's `updateDisplayMatching(enabled:)`, retaining
the player, item, buffers, playhead, pause intent and tracks. HDR sources still use
the session-preserving option reload when the output pipeline must change; an SDR
output badge is not proof that an HDR source can skip that rebuild. Queued
superseded requests, source replacement and stop cannot revive an older policy.
Failed changes surface through playback recovery instead of silently retrying.
Fullscreen frame-rate or dynamic-range matching can still cause an HDMI blackout
when entering or leaving watching, but browsing does not request a new HDMI mode
for every automatically previewed channel. Changing channels can briefly leave
the preview unavailable while the new source loads; no second decoder or held-frame
crossfade is used.
Plozz channels play normal library files through that decoder, with a scheduling
controller choosing the file and position; they are not actual live broadcasts.
With **Original** audio selected, each scheduled title uses the same original-language
lookup as ordinary playback. If the language is unknown, the file's default track
plays. A manual language choice takes precedence on subsequent programs.
Shared loading messages say **Loading channel** rather than “live stream.”
Scheduled-channel playback uses **ON NOW**, **DELAYED**, and **Jump to now**;
genuine stream sources retain their **LIVE** and **Go Live** controls.

Library-channel catch-up waits for a usable playback position, not merely an
engine `ready` notification. Plozzigen requires its real first frame and settled
seek/reload state before the schedule can issue corrective seeks. Losing that
readiness during a seek defers reconciliation without spending the retry budget;
unsettled positions do not earn watch coverage. The existing 45-second startup
limit still bounds genuine failures. An end within
the already-allowed three-second clock drift waits for the published schedule
boundary instead of briefly reporting a missing file. Materially early endings
still fail, and a failed join disarms its old startup watchdog.

Playback errors name the movie or episode when known and say it could not play,
rather than labeling every startup failure unavailable. User-facing English uses
“program”; XMLTV's standardized `<programme>` element and existing protocol names
are unchanged. Structured `LIBRARY_CHANNEL` diagnostics record readiness,
positions and failure reasons without channel names, IDs or credentials.

Plozz channel menus, program details and playback controls offer **Go to show**
or **Go to movie**. These open ordinary title details; they do not start playback
or rewrite watch history. The underlying library item carries the original
account and native IDs, so no title-name matching is needed. An episode without a
known parent offers **Go to episode** rather than guessing a show. Playback uses
the actual scheduled item, including a paused/delayed program, not wall-clock
guide selection. The active profile and library authority are checked again when
invoked, then channel playback is stopped before navigation.
tvOS uses Home's regular title stack, temporarily making that destination available
if navigation customization hid it, without changing the saved layout. iOS pushes
the title in the Live TV navigation stack.

### Connected-server Live TV and standalone setup

IPTV playlists and XMLTV guides do not require a media server. With automatic
Plozz channels disabled, the library-channel runtime loads local definitions
without querying unrelated connected servers. Discovery is limited to libraries
referenced by enabled custom channels; opening their editor explicitly discovers
the other available libraries. Enabling automatic Plozz channels opts into
discovery of the profile's accessible supported libraries.
A failure in an unused server is not reported as a broken channel in the IPTV
guide. Failures affecting configured Plozz channels and saved schedules remain
visible, and editor-only discovery errors stay in the editor.

The guide and Sources share one profile-authorized library refresh. Navigating
away from either view does not cancel the other view's channel preparation or
report an access change. A changed account authorization or explicit retry
supersedes the old refresh; profile checks still reject late results.

### Automatic Plozz channels

Enable **Plozz channels** once to prepare a lineup from the accessible movie and
TV libraries on Plex, Jellyfin, Emby and native Silo. The automatic path does not ask for
channel names, library selections or scheduling rules. **Create custom channel**
remains available separately for users who want a particular recipe.

Automatic scans include both movies and episodes in Emby mixed-content libraries.
The server-wide Collections shortcut Plozz creates when Jellyfin or Emby omits
that view is for browsing only. It is not a library source for automatic scans
or custom channels.

Automatic scans can read two independent servers at once. Accounts on one
origin and known aliases of one server take turns. Each server shares one
request budget across its libraries and media types:

| Server | Items per page | Concurrent pages |
| --- | ---: | ---: |
| Emby | 400 | 6 |
| Jellyfin | 100 | 4 |
| Plex | 250 | 6 |
| Silo | 200 | 1 |

Automatic scans and custom previews can overlap first pages, but wait for
each query's total before requesting later offsets. Plozz processes pages in
library, media type and offset order so episodes inherit metadata only from
their own library's series. If a server shortens a page before the end, Plozz
cancels speculative reads and resumes sequentially at the actual next item.
A changed total rejects the scan rather than publishing a partial library.

Plex skips stream tracks, cross-server identifiers and presentation fields
during scheduling. Jellyfin and Emby omit artwork. Playback still checks the
selected file against current server details. Refresh reads the catalog again;
reopening a saved guide does not require another scan.

Native Silo uses concrete file durations and its protocol-3 client-owned progress
contract, not ordinary playback reporting or the downloads API. Owned transport
sessions are heartbeated and released independently of watch history. Only
seekable original files are scheduled for playback; multipart/combined-episode
files and server-converted delivery are not supported on this path. See
[native Silo's channel contracts](../Sources/ProviderSilo/README.md#plozz-channels).
Unsupported sources and unavailable sign-ins are shown as source failures, not
as missing movie or episode durations.

The lineup is based on actual library metadata, not a fixed catalogue of empty
presets. Broad movie and TV channels cover eligible content, with useful themed
channels where enough matching content exists: genres, decades, animation,
family-friendly ratings, studios/networks and directors. Decades use year ranges
such as **2020–2029** without changing channel IDs. When a production year is
missing, an episode's air date takes precedence over its series year. Neither
animation nor a genre called Kids or Family substitutes for a qualifying rating.
Missing metadata does not produce invented classifications or cause an
otherwise playable title to disappear from the broad channels.

Automatic selection favors a compact, varied lineup: up to 24 themed channels
alongside the broad channels, skipping duplicate names, identical lineups and
themes with too little distinct content. A genre takes precedence over a studio
or director with the same name. Animation includes Anime and Animated titles;
an alias only gets its own channel when its lineup is distinct. Existing
catalogue and snapshot limits still apply. An oversized broad catalogue
reports a preparation error instead of silently
omitting part of the library. Metadata-poor libraries may therefore have fewer
themed channels, but do not require manual recipes.

Automatic recipe revisions reuse an existing snapshot when all immutable inputs
match, rather than duplicating them for a metadata-only recipe change. Published
revisions and their boundaries are never rewritten. This prevents new redundant
payloads; it does not migrate or delete previously published duplicate snapshots.

The opt-in is stored per profile on this device and defaults to Off. Disabling
it stops automatic discovery and removes generated channels from playback and
the guide without deleting their saved identities or any custom channel/IPTV
source. Re-enabling reuses the generated lineup rather than making duplicates.
Imported generated definitions do not opt a new device into library discovery.

Preparation and failures are visible in Plozz-channel management. An empty or
unavailable library does not turn an unrelated IPTV station into a failed
library channel. A failed saved server does not block channels from other
reachable servers. Management names the failed connections and distinguishes
connectivity, rejected access and invalid responses; it does not tell an
already signed-in user to add the same account again. Saved groups belonging
to temporarily unavailable servers are retained, but cannot play without
current library authority. Media-share libraries are not yet supported by
the automatic channel generator.

Automatic scans skip individual items with invalid scheduling metadata as well
as missing or invalid durations, and show the skipped-item count in management.
Only validated native identities and metadata enter saved schedules; rejected
values are never repaired by guessing or logged. Page diagnostics contain only
item type, offset and counts. Source identities are checked before paging.
Malformed responses and unstable pagination discard that server's incomplete
scan, report it as unavailable and allow healthy servers to finish. An entirely
malformed scan retains the server's saved groups instead of treating it as an
empty library. Access changes, cancellation, catalogue limits and publication
failures still stop publication. Custom-channel previews remain strict.

Preparation reports the current server/library, actual page counts and total
library items checked, followed by building-channel and saving-guide stages.
The progress bar belongs to the current library/item type, not an invented
whole-job percentage. Elapsed time and a waiting-for-server message explain
long requests without claiming a predicted completion time. Progress is held
in a separate observable object so elapsed ticks and page updates do not redraw
the guide. Turning the feature off cancels preparation even during initial
server discovery; late callbacks cannot replace the next run's progress.

Catalogue changes trigger coalesced refreshes; foreground
periodic refreshes provide a fallback. Refreshes wait while playback holds live
identities. Published programme slots remain frozen, with changed catalogues
applied in future schedule revisions rather than rerolling the current show.

### Connected-server tuning

Jellyfin, Emby and Plex adapters discover authorized channels, load native guide
data, and open explicitly owned live-stream sessions. Plex tunes the selected
DVR/channel, negotiates a consumer through the playback decision API, and uses
the returned HLS consumer path or an individually identified universal
transcode. A current guide programme is not fabricated or required by Plozz.
No adapter invokes administrative or device-wide session termination.

The provider-neutral `LiveTVServerEnrollmentCoordinator` accepts the existing
authorized account choices and resolver. Composition calls `refresh` at login,
profile activation and refresh, then reloads source catalogs. Configuration and
removed-account suppression are read again before each source is saved, so a
concurrent remove, manual add, rename or disable wins. Call `invalidate` before
changing profile/account authorization. Source IDs are stable account-derived
identities; secret tokens and server-user credentials remain in the existing
account resolver, not source configuration.

Checking a server is metadata-only and never acquires a tuner. The chooser
distinguishes missing tuner setup, no channels, permissions, an unreachable
service, explicit subscription requirements, unsupported APIs and guide-only
playback limitations. It uses only
accounts available to the current profile, including effective Plex Home
credentials, and rejects stale results after profile or authorization changes.
Source configuration uses the existing household parental-PIN policy.

Plex gives each pane/tune a fresh playback UUID, carried on tune, consumer
decision/start, timeline reports and scoped transcode stop. A detached allocation
request is observed to completion even after cancellation, then rolled back
using the same identity. Provider retirement fences late opens. Heartbeats run
every ten seconds; close serializes behind outstanding reports, sends the
owned viewer's stopped timeline, and stops only its own transcoder identity.
Stopping one viewer never deletes the shared live-session UUID.

#### Server API evidence and verification boundary

The [official Plex Media Server OpenAPI](https://developer.plex.tv/pms/)
(embedded schema 1.2.2, inspected September 8, 2026) documents channel tune,
live-session/consumer HLS, universal decision/start, and `POST /:/timeline`.
The timeline contract explicitly specifies a separate
`X-Plex-Session-Identifier` for simultaneous playback on one client and a
ten-second LAN/WAN cadence. It does **not** document a consumer DELETE endpoint:
none is invented here. Session-specific universal stop and the live stopped
timeline are additionally corroborated by independent existing clients,
including [Rivulet's playback client](https://github.com/l984-451/Rivulet/blob/6985966892ba00dcbeb1822a6360142fc5764b19/RivuletCore/Plex/PlexNetworkManager.swift)
and [live timeline implementation](https://github.com/l984-451/Rivulet/blob/6985966892ba00dcbeb1822a6360142fc5764b19/Rivulet/Services/LiveTV/PlexLiveTimelineKeepalive.swift).
These are API-behavior references, not a claim of local real-server testing.

[Plex's permission documentation](https://support.plex.tv/articles/115007689648-watching-live-tv/)
limits Live TV sharing to permitted Plex Home users. OTA viewing must not be
rejected merely because the owner lacks Plex Pass.
[Emby's Live TV setup](https://emby.media/support/articles/Live-TV.html) requires
Premiere; [its user-authenticated Info API](https://dev.emby.media/reference/RestAPI/LiveTvService/getLivetvInfo.html)
exposes enabled users, while its [Open](https://dev.emby.media/reference/RestAPI/MediaInfoService/postLivestreamsOpen.html)
and [Close](https://dev.emby.media/reference/RestAPI/MediaInfoService/postLivestreamsClose.html)
contracts identify individual stream handles. Missing entitlement metadata is
not evidence that Premiere is missing. An explicit HTTP 402 is distinguished
from permission denial; fixtures for this status do not assert which server
versions emit it.

Jellyfin's [API reference](https://api.jellyfin.org/) and
[official LiveTv controller](https://github.com/jellyfin/jellyfin/blob/master/Jellyfin.Api/Controllers/LiveTvController.cs)
identify the authenticated `LiveTvAccess` policy on channel/Info requests.
Discovery does not require its administrative tuner-configuration endpoints.

Focused deterministic selectors: `PlexLiveTVTests`, `JellyfinLiveTVTests`
(including independent Emby response shapes), `LiveTVServerEnrollmentTests`,
`LiveTVServerImportTests`, `LiveTVServerProbeTests`, and
`LiveTVServerGuideImportTests`. Fixtures cover no-guide tuning, permission and
subscription states, cancellation/retirement, same-tuner independent viewers,
failed handoff cleanup and concurrent source opt-outs. These are not integration
tests against a configured server. No supported-server-version matrix or
physical tuner contention, long-running renewal, remote streaming or
Home-user two-viewer release result is claimed without authorized real-server
verification.

Native guides bypass XMLTV name matching. The browser requests the displayed
two-/six-hour window for a bounded neighborhood of at most 12 rows; recently
watched and favorite duplicates do not produce duplicate requests. Loaded or
in-flight coverage is reused. Larger requested windows are split at the provider
limits rather than downloading every Plex channel for every day on entry.

Standalone admission is an explicit, device-local choice, separate from
accounts, profiles and source count. Deleting the last source or signing out of
the final server does not strand an opted-in installation at server login.
Existing profile confirmation and PIN/Plex Home gates remain intact. An explicit
first entry can temporarily expose a hidden Live TV destination; later launches
respect navigation customization, including Settings-only layouts. This behavior
is shared by Debug and Release builds on both platforms.

### Channel scanning

After importing a source, an optional scan can check channel availability
without blocking browsing or playback. Sources exposes Scan channels,
Scan results, Show hidden and Rescan channels. Browsing also exposes Check
channels. Importing a playlist does not start probes automatically.

Scan catalog preparation parses origins and hashes stream/health identities on a
cancellable worker, not the main actor. Identical authorized playlist/channel
inputs reuse the existing binding when guides publish again. Source edits and
refreshes revoke old scan eligibility immediately; a completed preparation must
still match the active owner, catalog request and freshly checked authorization.
Scan controls show progress while preparing; browsing and playback remain usable.

Results belong to the profile, source, channel and stream identity. Confirmed
missing links can be hidden reversibly without deleting playlist entries,
Favorites or guide mappings. Restore is separate from manually hiding a channel.
Timeouts, offline checks, authentication/geo restrictions and unsupported
playback remain uncertain; one failed request does not remove a channel.
An HTTP 200 master playlist alone is not evidence of playable media, and
reachability checks are not decoder compatibility tests.

Concurrency, response sizes, deadlines and retries are bounded, with progress
and cancellation. Source refreshes, authorization changes and profile changes
fence old results. Each profile has one active scan owner. Scans inspect imported
IPTV links, not network discovery or tuner-consuming Plex/Jellyfin/Emby streams,
and do not commandeer the playing engine.

### Audible previews and seamless viewing

On iPhone and iPad, tapping a station, programme, or empty guide cell starts that
channel in the upper preview without opening fullscreen. The preview sits below
the top safe area. This is explicit playback, independent of the TV auto-preview
preference; channel preparation, authorization and stale-request cancellation
still use the shared Watch coordinator. Watch and the channel's Play action open
fullscreen without replacing an already prepared channel. Long-pressing a station
retains its channel actions, and programme selection still updates the info bar.

On Apple TV, resting on a different channel for **600 ms** requests its preview.
Rapid scrolling cancels pending requests; moving between programs on the same
channel does not restart the delay or retune. The delay is **not** a stream
startup guarantee: network, source, keyframe and decoder startup follow it.
Ordinary guide preview and fullscreen viewing share one active player, with
sound on while browsing. No second decoder is opened to fake an instant
crossfade. A server change can prepare a replacement
session while the current feed remains visible, then retire the old owned session.
Tuner contention offers an explicit stop-current-and-retry action rather than
silently interrupting playback. Cleanup attempts completing cannot guarantee
that an unreachable server has released its tuner.
Search, controls, sheets and inactive
scenes cancel pending focus-driven tunes.

Live video fills the upper backdrop rather than a boxed preview. A leading scrim
protects programme details and a continuous bottom fade blends through the
translucent upper guide into the solid page background.
The picture remains anchored while either guide axis scrolls. The backdrop
extends through the safe-area margins; only text and controls receive the
navigation rail's leading inset. On Apple TV the guide slides away from the
picture, not the other way around. Its movement does not depend on first-frame readiness.
Back returns to the guide without clearing its filters or restarting playback.
Reduced Motion removes the spatial animation.
On Apple TV, Search and surrounding navigation remain unavailable during the
focus handoff. Back resets the timeline to the current half-hour so the channel
column is reachable without a second Back. The currently airing programme receives focus
in the same Recent, Favorite or main-list occurrence used to start watching.
If the guide clips the beginning of that airing at the new half-hour, the same
tile keeps native focus. Programme rollover selects the new programme, and
missing listings fall back to the channel. If a shortcut no longer exists, the
same channel's main-list entry is used instead. A changed channel or offscreen
programme is brought into view.
Focus restoration waits for the row to mount and for native focus confirmation,
not merely an assigned focus binding. A bounded station fallback releases the
entry gates if it fails, so the guide cannot remain unreachable from Search.
Moving from the sidebar toward the guide reveals its remembered occurrence even
when that row was scrolled offscreen.
Returning from fullscreen keeps the chosen channel playing in the selected
placement while guide focus is restored if **Preview after watching** is enabled.
Subsequent focus movement uses the same 600 ms settling delay. The separate
per-profile **Keep watching while browsing** setting opts into retaining the
deliberately watched channel instead. **No preview** disables both focus-driven
tuning and post-watch guide playback. No preview can commit during focus restoration, and stale
restoration callbacks cannot rearm it. The remote's Play/Pause also works during
browsing.
The normal tvOS player header has no Close button; Back returns to the guide.
Transport focus selects an available playback action instead of a removed
header target. Startup and interruption escape/retry controls remain available,
and iPhone/iPad retain their touch Close button.
The player also offers Add to Favorites / Remove from Favorites for the channel
being watched, using the same profile preferences as the guide. The star reflects
saved state; failed saves keep the previous state and surface the existing retry
alert. Favorite changes do not retune or restart playback.

Tuning another channel reuses the engine with a new, fenced source attempt.
Loading/failure states remain local and nonfocusable in the preview, with an
opaque placeholder until the new source actually produces a first frame.
Opening a failed preview exposes the existing full retry/close UI.
Leaving the Live TV destination releases playback and invalidates pending tunes,
including when a native tab keeps its view alive. Ordinary playback tears down
on background entry; explicit mobile PiP/AirPlay follows the authorization-gated
continuation policy below.

## IPTV compatibility checks

`ProviderIPTVTests` includes controlled Basic, bearer, cookie, custom-header,
signed-query and Xtream authentication cases. They exercise sign-in, catalogue
import, provider restoration and actual requests through the playback proxy;
rejected/expired accounts and HTML login pages cannot create successful sessions.
All credentials are synthetic. This does not certify a particular paid provider,
DRM service or browser-based login flow.

For an opt-in public corpus, run `python3 tools/iptv-playlist-corpus.py` before
running `ProviderIPTVTests` through the package test runner. It captures nine
public channel lists, with byte counts, hashes and independent HTTP-entry counts,
under `.build/iptv-playlist-corpus`. The test replays those exact snapshots through
account sign-in, channel enrollment and the guide loader, checking that channels
are retained without inventing movie/TV libraries. It makes no external requests.
The downloader fails explicitly for unavailable sources; ordinary runs skip only
the corpus test when no snapshot manifest exists. Captured catalogues stay out of
Git. These are import/routing checks, not a claim that every listed stream is
online, playable in every country, or fast on every physical device.

## Developer test inputs and artwork

These public addresses are developer test inputs only. They are not offered
in onboarding or Sources, and the importer has no default playlist or guides.
To use one for manual testing, add its address explicitly through the ordinary
playlist editor. Previously saved sources remain editable and are not removed:

- Playlist: `https://iptv-org.github.io/iptv/countries/us.m3u`
- Pluto TV US: `https://i.mjh.nz/PlutoTV/us.xml.gz`
- Samsung TV Plus US: `https://i.mjh.nz/SamsungTVPlus/us.xml.gz`
- Plex US: `https://i.mjh.nz/Plex/us.xml.gz`
- EPGShare US2: `https://epgshare01.online/epgshare01/epg_ripper_US2.xml.gz`
- EPGShare Plex: `https://epgshare01.online/epgshare01/epg_ripper_PLEX1.xml.gz`

The September 6, 2026 source snapshots import 1,468 stream entries across 28
primary categories, with 1,443 logo URLs. The multi-feed import provides listings
for 253 streams, compared with 70 in the original US2-only build. Evaluated at
2026-09-07 03:04 UTC, all 253 had current listings, with 11,257 programs retained.
The selected sources supply 185 Pluto, two Samsung, three Plex and 63 US2
schedules; EPGShare Plex supplies overlapping fallback data, not extra channels.
These counts describe those snapshots, not guaranteed availability or coverage.
The remaining 1,215 streams stay available without invented program information.

Playlist entries are not necessarily distinct stations: feeds can include
alternate resolutions and stream providers. Stable stream identities preserve
variants without duplicate row IDs. Channel logos come from `tvg-logo` metadata
in the [iptv-org catalog](https://github.com/iptv-org/iptv).
Channel and hero marks reuse `HeroLogoArtwork`: cached off-main preparation,
transparent/solid-margin trimming, ink-aware sizing, monochrome contrast and
contrast analysis. A bounded fit contains the whole mark inside the station plate;
measured ink chooses a legible solid backing. The existing preparation pass
retains the background colour it already detects before removing a solid plate.
That sample follows the prepared-logo cache and synchronous memo to the host.
The solid plate adds no image download, resampling pass, blur or continuous animation.
Multicolour artwork is not recoloured. Failed/missing artwork keeps a readable
fixed-size text fallback. Loading artwork never changes the reserved row height.

The original nine-channel `LiveTVPrototypeCatalog` remains a small regression
fixture, not the app's default catalog or a channel limit.

Availability and regional restrictions may change. These are developer test inputs, not a
Plozz-provided channel service, broadcaster endorsement, or permission to
rebroadcast, record or redistribute content. No third-party image binaries
are committed.

Import does not certify that every stream plays. A reachable master alone is
not sufficient: inspect its media playlist and segments, then exercise actual
device playback. Playlist request headers pass through the live host to Aether,
including retries and automatic source resets.

For example, ABC News Live 1's published master returned HTTP 200 on September 7,
2026, while all ten advertised media playlists returned HTTP 404. A guide match
or a valid master cannot make those missing media playlists playable. The
prototype keeps the supplied channel identity rather than silently substituting
a different ABC feed.

Guide loading and parsing run outside the main actor. Listings are associated
with imported channel identities, not synthetic layout scenarios. Unknown or
ambiguous matches receive no schedule. Guide failure does not remove a working
playlist; failed refreshes preserve the last successfully imported data that
still belongs to current channels.
Playlist-declared guide URLs are optional metadata: exceeding the automatic
guide-source budget does not reject playable channels. Header/attribute size
guards still bound parsing. Each playlist retains at most 32 configured and
discovered guide sources, with explicit guide URLs taking priority and an
informational notice when additional declarations cannot be added. Discovered
guides may use a different HTTP(S) origin and retain their stable IDs through
cache restores and portable mapping sync. Excess declarations do not authorize
extra requests; unsupported URLs and embedded user-info credentials remain rejected.

Matching first uses exact native Pluto IDs from recognized stream URLs, then
explicit guide IDs, verified aliases and unique display names. Provider guides
only use name matching for streams identified as that provider; similarly named
streams from unknown or different providers are not silently assigned a FAST
schedule. Explicit foreign Samsung stream origins are excluded from the US
guide even when the playlist's station ID ends in `.us`. Country, affiliate
and time-shift conflicts continue to prevent name-based matches. An unmatched
native Pluto ID is not replaced with a guessed same-name station.

Each stream receives one whole schedule, never interleaved programs from
different feeds. Stronger identity evidence wins. Equal-confidence matches
prefer a schedule with upcoming listings, then the source order shown above.
An unavailable refresh retains that source's last good data for current channels.
Source changes fence late network/parse results before reloading.

Each guide allows at most 256 MiB of gzip input, 2 GiB of expanded/plain XML,
100,000 channel declarations and 4,000,000 programme elements. Byte limits apply
while downloading/decompressing, not just after allocation. Gzip integrity and
every concatenated member are validated; truncated members and trailing garbage
fail the import. Expanded XML is streamed, never assembled in memory or written
as a second full temporary copy.
Optional descriptions are retained only for requested listings and shortened at
a valid Unicode boundary to the existing 16 KiB field budget. Diagnostics count
shortened descriptions; an unrelated channel's long synopsis cannot discard a
valid schedule. Required titles, identifiers and structural validation remain strict.
The combined in-memory guide cache is also capped at 250,000 programs and
32 MiB of program title/subtitle text. Sequential feed loading limits transient
memory. Two streaming XML passes discover channel metadata before retaining
matched programs, supporting feeds that interleave channel declarations and
listings without keeping all unmatched programs in memory. Plain XML and gzip
are accepted. Normal external XMLTV DOCTYPE headers are accepted without
retrieving the DTD; entity declarations remain rejected.
Custom-source setup is available in both build configurations. The importer uses an
encrypted, indexed catalog and guide cache. Guide windows and program searches
fetch only the requested channel IDs and time range; a large import does not
publish its entire schedule into observable UI state. Cached data is bound to
the current source URL and profile authority. Changing credentials cannot
restore streams or guide data from the previous source binding. A failed
refresh retains the last good generation for an unchanged, still-authorized
source. Backend playback handles remain runtime-only.

## Boundaries

The integration includes manual guide mapping, durable channel identity,
generated library channels, indexed program search, channel checks and four-channel
Multiview. Multiview retains each player's decoder and prepared stream through
side-by-side/corner layout changes, audio selection and returning to one player.
Setup keeps the pictures inside a bounded canvas with room for controls.
On Apple TV, setup reserves the measured bottom toolbar and 24-point native
focus clearance, not a matching empty header band. Equal-picture and Main picture
layouts pack the actual aspect-fitted pictures with 24-point gaps; they do not
apply another inset to each picture. Main picture uses the same horizontal
and vertical gaps, including mixed source aspect ratios. Its widened layout
uses 8-point gaps. The focused picture still receives the system's native lift.
Packed pictures keep transparent clearance outside their resting frames for
native focus scale and shadow. Only the picture is clipped; the outer card remains
unclipped so its native shadow feathers over neighboring pictures rather than
ending at a hard boundary. Visible picture sizes and gaps do not shrink to make
room for it.
Focus outlines hug the actual video aspect, reported by the retained player,
rather than its letterbox area or caption. Add and Replace return to the actual
guide in selection mode: the same channel/programme rows, vertical catalog,
Favorites, Recents, category sidebar and native Search, backed by the same
profile model and loaded guide. There is no separate channel browser or
horizontal all-channel shelf. On Apple TV, an existing multi-picture composition
stays behind the guide in its current layout; opening Add or Replace never
promotes the audible picture to a full-screen preview or hides the other streams.
The TV picker guide and its scrim disappear together without sliding or fading
across the returning pictures; the retained videos still animate into their slots.
The initial single-picture picker and mobile guide use the audible preview.
Browsing never retunes a Multiview player. Selecting a station or
programme adds/replaces its live channel, then returns to setup. Already-added
channels are marked; selecting one returns to it without allocating another
player. Cancel preserves every stream and the existing composition.
Entering Multiview from a single channel opens this picker
immediately to choose the second channel; restoring a saved composition does not.
Cancelling that first selection or selecting the already playing channel returns
to normal single-channel playback. Removing pictures down to one also returns
automatically, retaining the remaining player and tuner lease. The normal
player's Multiview action opens the picker again; no separate exit is required.
On Apple TV, the picker hides app navigation while retaining the full guide,
category sidebar and Search. The shell's retained full-screen workspace moves
the existing guide/player host outside the native tab focus tree, without
reconstructing players. Closing Multiview restores that host to the shell.
This full-screen guide does not reserve the app sidebar or top-navigation insets.
Guide and scrim visibility animate independently of the retained picture layout;
adding a channel animates existing pictures to their new slots and introduces the
new picture in its own slot rather than passing through a full-screen frame.
New channels show a skeleton at their picture's exact size while preparing and
waiting for their first frame. It shares the picture's rounded boundary and
does not fill native focus clearance or cover neighboring pictures. The existing
reduced-motion-aware shimmer is shared across preparation and player startup;
errors, cancellation, and first-frame audio gating keep their existing behavior.
Filtering scrolls the guide to its first row without taking focus from categories.
Left from the guide reaches categories; Right
returns to the filtered guide. These directions reverse in right-to-left layouts.
Back cancels selection and returns to Multiview
without stopping streams; Back from Search first returns to the picker.

On Apple TV, ten seconds without interaction automatically leaves setup for the
full physical-screen canvas, including safe-area edges, and hides controls and
focus treatment. There is no Watch button. Remote activity restores the
interactive layout and controls. On iPhone/iPad, Watch remains an explicit action.
The Apple TV bottom actions enter together with a half-second fade and a
20-point upward movement, on both initial setup and return from idle or the
guide. Reduce Motion shows them immediately without movement. Their measured
layout and native focus styling remain unchanged.
Two channels are labeled Side by side in landscape and Top and bottom in
portrait; three or four use Grid. Main picture places
one large picture on the left and up to three separate pictures stacked on the
right, without overlap. Corner mode retains its overlaid inset column.
Layout controls and menu options use count-aware SF Symbol previews: two,
three or four pictures, with a large primary and the correct number of stacked
pictures for Main picture. Corner previews include the selected position and
inset size; position and size options preview their respective destinations.
Native menu checkmarks remain separate from the preview icon. The mobile
two-picture icon also follows portrait/landscape orientation. Favorite descriptions
use the saved picture count and the presenting canvas orientation, not the sheet's
dimensions. Layout names do not change persisted enum values.
Each renderer fits its source without cropping. Edit layout returns to setup;
ordinary viewing never reserves permanent space for controls.
Widened Apple TV split/grid layouts pack the actual picture edges with equal
8-point horizontal and vertical gaps, including three-picture and mixed-aspect
grids. Viewing layouts keep a 12-point outer margin for TV pixel shifting and
edge cropping. The centered group fills the remaining width or height without cropping;
unused space stays outside the group rather than widening individual gaps.
An expanded Multiview picture keeps that same outer margin; ordinary fullscreen
playback is unchanged.

Apple TV animates the retained video surfaces into Multiview and between layouts,
including pane entry/removal, return to watching, promotion and expansion.
Multiview layout and new-renderer fades share a half-second ease-in-out
transition. New renderers no longer add a separate scale-in. Moving focus
between pictures keeps the native animated lift and defocus. Only restoration
of an already-focused idle surface suppresses an extra scale-in, without a
competing setup-resize animation. Returning focus to the interactive canvas
does not shrink below or grow beyond the focused size.
Up from the Apple TV toolbar returns directly to the last-focused picture.
A native focus guide spans the gap above the toolbar, avoiding a visible
handoff through a different picture. Ordinary picture-to-picture navigation
and focus animation remain native.
Native full-screen playback first hands its existing renderer back to the full-size
inline canvas, then shrinks it; no replacement player or screenshot stands in
for the video. A temporary window host keeps that renderer visible during native
cover dismissal, and resizing waits for the inline host's actual layout.
Focus clearance around a shrunken corner picture is transparent rather than an
opaque backing rectangle. On tvOS, 20-point rounded corners clip each fitted picture, not its letterbox slot,
and disappear when a picture is expanded. Reduce Motion makes these changes
immediate. Removing a pane still retires its stream immediately; visual removal
never delays authorization or tuner cleanup.
The renderer follows the container's size in the same animation frames when
shrinking or growing. Placement and focus clearance share one interpolation,
so all pictures shrink together instead of starting nested resize animations.
The selected picture's lift remains the native tvOS focus effect.
During idle/native label replacement, temporary live renderer hosts track the
incoming labels' animated presentation geometry even before those labels reach
full opacity. Motion coverage uses real decoders, native style replacement and
timestamped display-link samples without forcing layout from the test. The next
transition starts after the unfocused pictures reach their expected width; native
focus lift is not an endpoint for the whole grid. Sidebar motion tests likewise
check the rendered guide edge before reversing direction.
The close confirmation and playback errors share `playerPlatformAppearance`
with transport controls, preserving native focused-label contrast without a
dialog-specific button style.

On Apple TV, native pane focus selects that channel's audio once its source is
prepared. Moving into the controls keeps the last selected audio. Select makes
the focused picture primary without hiding the other streams or leaving the
current layout. On touch devices, tapping a picture likewise selects its audio
and makes it primary. Interaction reveals hidden controls.
iPhone/iPad controls use the original container safe area even though the video
canvas extends beneath system chrome. A compact Close control and separate Watch
action stay at the top; a touch-sized bottom dock exposes Add, Layout, and Audio,
with Favorite and channel management in More. At large text sizes or narrow
windows the dock scrolls rather than truncating labels. Setup's pictures reserve
the measured header and dock heights so landscape and large-text controls cannot
cover them. TV focus controls and the retained players' full-screen geometry are
unchanged.
Apple TV multiview has no top-left title. The toolbar is bottom-aligned with
32 points below its visible buttons (24 points outside and 8 points inside the
toolbar). Pictures use a 24-point top inset and reserve at least a 24-point
gap before the toolbar, plus its internal padding. Focus lift does not reposition the group. The toolbar
contains Add channel, Layout and More. More holds
Favorite and, while expanded, Show all. Holding Select on a picture opens its
native menu for Make main video, Replace channel and Remove; Remove is
available only with multiple pictures. Loading pictures retain their menu, and
failed pictures expose removal beside recovery actions. Channel actions always
target their own picture rather than the last audible channel.
Prepared video menus anchor to the picture without moving or snapshotting its
renderer. Layout-changing actions wait for the native menu dismissal completion,
so its returning preview cannot resize or reposition a picture during promotion.
Holding Select does not also activate or promote the picture; cancellation leaves
its position unchanged. A short Select or Make main video remains an explicit
promotion action. The video with sound has a broad, soft, live-color glow that
starts fading in as soon as the video becomes audible. The fade takes three
seconds; moving audio to another video immediately reverses the old glow into
its 1.5-second fade-out. The glow remains visible when focus moves to the toolbar.
An unfocused audible picture also has a 44%-opacity border, two physical pixels
plus one point wide, using a brighter tint of the live palette and the same activation fade. A fine dark edge
separates it from bright or saturated footage without strengthening the broad glow.
Native focus hides that border; idle playback
shows it without adding focus chrome. Both indicators share the video's motion.
It does not change picture geometry or replace the native focus treatment.
Reduce Transparency hides the glow; Reduce Motion removes its fades.
First focus after fullscreen or idle uses one whole-card transition to the
native card's displayed size, keeping the focus sheen and live video together
instead of shrinking the video and then separately adding the focus lift.
The renderer's destination-local geometry is committed before returning it to
the native card, avoiding a one-frame double scale. Ordinary focus moves still
animate natively.
The toolbar keeps visible title-and-icon labels with
the same native button treatment as normal playback, including the Layout menu.
Their height stays transport-sized while width follows the action's title.
Focused labels stay dark against the bright fill in native-glass and
reduced-transparency modes. These controls do not use the larger page/form action pills.
Apple TV uses the same ten-second inactivity deadline for setup and viewing.
Native menus, channel selection, initial preparation, failures and VoiceOver
block that deadline. Mobile retains its four-second viewing timeout and keeps
controls available while editing.
On Apple TV, only the focused picture briefly shows a compact channel logo and
name, using the native playback glass treatment and its reduced-effects fallback.
The label fades after three seconds, independently of the controls, and returns
on refocus. VoiceOver retains it while focused; the pane's accessible channel
name and audio state remain available even when the visual label is hidden.
During interaction, every fitted picture reserves space for the system's native
card lift and specular highlight. The focused video itself grows within that
space; no custom outline is painted on focused or unfocused pictures. The inset
scales with picture width and reserves at least 28 points per side where the
picture is large enough. After the ten-second idle deadline, focus effects
disappear and the retained videos expand into the viewing layout. VoiceOver
keeps the interactive presentation available. These changes do not reload or
replace streams; Reduce Motion uses final layout sizes immediately.
Idle/native focus-label replacements retain each live renderer in a temporary,
picture-sized window host until the replacement is visible, avoiding blank
frames without taking snapshots or covering neighboring pictures. Cancellation,
authorization loss and playback teardown release that temporary host.
Reduce Motion suppresses the fade, and loading/error indicators remain separate.
Native menu focus notifications do not write back into the pinned controls'
activity state, avoiding an update loop that can repeatedly rebuild the menu.
Back from a picker guide row, its category controls or Cancel returns to setup.
In Multiview, Back restores all pictures if expanded, then
leaves setup or dismisses active controls. Apple TV has no explicit Close
Multiview button; Back asks for confirmation when it would leave the composition
and return to the guide. The Close control on iPhone/iPad also asks for
confirmation. Keep watching dismisses the confirmation without closing streams.

Favorite saves channel IDs in display order, the main picture and the chosen
layout. The guide's Multiviews control opens these saved compositions. Favorites
are profile-scoped and device-local, survive relaunches, and store no stream
URLs, credentials or tuner leases. Restoring resolves channels against the
current catalog and authorization; missing or unauthorized channels produce an
error without replacing current playback. Channel identity migrations update
the saved composition, and ordinary channel preferences or portable preference
imports preserve it. Required lifecycle or authorization cleanup never waits
for exit confirmation.

On tvOS, Favorite Multiviews uses a compact native sheet rather than a full
Settings page. Its title and Done control stay above the scrolling saved list;
the empty state fits its content, and long lists cannot expand the sheet beyond
600 points. Typography follows the smaller sheet scale with Dynamic Type, and
focused rows retain the shared contained highlight without growing. iPhone and
iPad retain their native navigation-sheet presentation.

Its hardware decoder capacity, mixed HDR/SDR behavior and long-running resource
use still need real-device acceptance; controlled fixtures are not proof of
those guarantees.

Generated channels use immutable schedules and seek into the current program
when joined, rather than resuming an ordinary movie or episode session. Library
history defaults to Off. With consent, sufficient actual watched coverage can
produce a canonical watched completion through the existing profile outbox.
Generated completion never writes resume position or sends a legacy
playback-stop event. Pending completions retain runtime consent and account
authorization checks; restoring an outbox cannot recreate an expired grant.

IPTV provider catalogues retain their indexed metadata, including on-demand
movies/shows where supplied, rather than downloaded video. SQLite retains at
most a 4 MiB reusable WAL after a completed reset/checkpoint. The client also
attempts a non-waiting checkpoint of oversized legacy journals on first use and
after imports. Active readers defer truncation; their snapshots and committed
catalogue are never removed to meet a space target. No database sidecars are
deleted manually, and these limits do not cap the underlying catalogue itself.

Live TV follows the main iCloud Sync switch for each profile. The existing
portable channel covers channel preferences, matching hints and generated
definitions/snapshots. A separate encrypted source channel carries playlist
and guide addresses, stable guide identities, source options and imported files.
Both use the same existing CloudKit engine. Source records reuse deployed
encrypted fields in an isolated zone; old clients cannot erase them.
Parental approvals, history grants and channel health remain device-local.
Server sign-in credentials retain their existing authorization flow.

**Sync Auto-Generated Plozz Channels** is a device-local choice under iCloud Sync.
Turning it off keeps the current Plozz Channels guide usable and stops this installation from
publishing or applying generated schedules. It does not stop source, favorite, or
channel-organization sync. The transport still mirrors the shared Live TV zone.

On rejoin, each profile keeps its local guide until a complete, verified shared
lineup is available. The device checks the zone inventory, reuses unchanged record
payloads and stages every referenced snapshot before replacing the timetable.
Offline edits are not merged into the shared guide. A manual channel absent from
the shared lineup stays local; an explicit shared channel tombstone is respected.
A verified empty profile can seed from local schedules only without evidence of
a previous shared guide. A failed fetch is not an empty profile.

Server-source enablement and enrollment suppression travel through the
non-secret portable channel. Incoming state cannot overwrite a local re-add,
removal, or enablement change that has not been captured. A captured server
change remains protected across restarts until the ledger acknowledges its
exact digest; delayed cloud state and fallback hydration cannot bypass that
receipt. Both app shells pass the incoming delta and capture receipts together.
Confirmed hard deletions retain the removed ledger entry's receipt for that
apply, so unchanged sources still follow legitimate deletions on other devices.
This does not delete or replace the authenticated server account.
The local observation also records suppression caused by accepted remote source
changes. Split source/enrollment delivery can then re-enable a source without
mistaking the earlier remote disable for a new local decision. Only the applied
accounts advance that observation; unrelated local changes stay protected.
Suppression also keeps its remote origin in the same atomic local document as
the decision itself, so a failed journal/observation commit cannot lose that
provenance. Explicit local decisions clear it; saving an already-suppressed
unrelated source remotely cannot relabel a local restriction.
Source tombstones retain their account association locally. Enrollment updates
must also respect that account's uncaptured or unacknowledged source removal,
including removal of a source that was already disabled.
Exact remote server records and resulting local-state digests (including
deletions) are saved atomically with the source configuration, scoped to the
profile and iCloud account epoch. A
failed source-record journal write can then be retried or captured without
mistaking the already-applied remote state for new local intent. Local server
edits invalidate the affected receipts, including edit-away-and-back sequences.
Accepted descriptors awaiting native enrollment replace older deletion receipts
even without a configuration change. Enrollment also protects new, uncaptured
source IDs for the same account. The encrypted playlist channel retains its
separate checkpoint.
`IPTVCloudOverwriteHostedTests` exercises these races on iPhone/iPad through
the separate presentation test host, isolated Keychain/defaults storage, and
controlled incoming payloads. It does not mutate the normal app's sources or
claim to reproduce CloudKit network delivery timing.

These generated-channel snapshots are different from IPTV catalogue/guide
downloads: they carry immutable library-item inputs so devices agree on the
generated schedule, not video files. Authenticated IPTV accounts use the normal
account-descriptor and credential-transfer paths; their disk-backed catalogues
and downloaded guides remain local. The imported files mentioned below belong
to the older playlist-source transfer path, not the newer IPTV account catalogue.
The sync breakdown separates **Plozz Channels schedules** (definitions and
immutable inputs) from **Live TV preferences**, and reports pending-upload bytes
separately from all locally retained payloads. These are encoded record bytes,
not measured CloudKit storage or wire traffic. Unchanged acknowledged records
are not re-uploaded on every capture.
For genuinely empty onboarding and separate cloud-restoration tests, use the
[cloud-enabled first-user cases](per-branch-builds.md#cloud-enabled-first-user-cases)
rather than resetting the normal app or disabling sync.

Imported files use immutable, bounded chunks and a manifest containing their
byte count and checksum. A source is installed only after the complete file
verifies, regardless of delivery order. Imported identities cannot replace
different existing file content. Source deletions use explicit tombstones.
Canonical source observations and remote-ownership receipts are committed with
the source configuration in Keychain, preserving unreported local edits.
Captured edits remain pending until a durable ledger receipt acknowledges that
exact intent. A failed write or restart cannot let an older cloud fallback
overwrite them; a recorded server-wins conflict can still converge normally.
Account/profile/root-namespace and snapshot-order fences reject stale work;
an account change quarantines sources received from the previous account.
Parental grants are invalidated through the existing approval-aware store.

Encrypted CloudKit channels also seal their local ledgers with a device-only
Keychain key. A small atomic index references separately encrypted entry files,
so acknowledgements do not rewrite all imported playlist bytes. Legacy plaintext
credential ledgers migrate only after validation; unreadable keys or ciphertext
never restore an empty ledger. These reconstructable files are excluded from
backup, and missing encrypted ledgers force a complete cloud fetch. Source
ledger indexes also bind the account epoch, so an old file left by a failed
account-switch write cannot be replayed as the new account's sources. Channel
state commits before engine cursors advance; failed persistence stops delivery
and retries from the last durable state. Source transfer retains a 256 MiB
aggregate record budget rather than silently dropping
files when an account exceeds the device's supported working set.

The non-secret Live TV state channel also uses an incremental local record
ledger, not a whole-library JSON rewrite on every acknowledgement. Matching
local/server payloads are stored once while edit clocks, server fields, pending
changes and deletions retain their exact semantics. Legacy whole-ledger JSON
(including files above 256 MiB) is validated and migrated before replacement.
Unchanged entry files are reused; failed saves retain the committed index.
Startup validates that index before reclaiming unreferenced entry files and
abandoned atomic writes for this channel. Credential channels remain encrypted;
CloudKit record formats and schedules are unchanged.

Incomplete transfers remain pending. Identity changes are deferred while
playback holds their identities, while authorization revocation takes effect
immediately. New clients leave legacy plaintext playlist descriptors unchanged,
but only the encrypted channel owns playlist configuration.

The mobile Settings root supplies its active profile model to both compact and
split navigation, including the shared Live TV sync controls and pending-source
list. Availability still comes from the bridge registered for that exact model;
the UI does not substitute a different profile or infer CloudKit availability.

Sync troubleshooting shows a dedicated Reload From iCloud progress indicator
and retains its completed, unavailable, interrupted or failed outcome on both
platforms. Intermediate automatic fetch/send updates cannot dismiss that
indicator or overwrite its result. Reload and Reset are disabled during a
reload, and repeated reload requests cannot rebuild the sync engine concurrently.
Full reloads retain the existing per-channel ledger and verified-deletion rules.

Portable library schedule validation, snapshot assembly/encoding and merge
planning run on a serial worker actor using immutable inputs. Prepared exports
are reused during capture instead of rebuilding schedules on the main actor.
Definition-only changes, such as advancing the published guide horizon, are
revalidated but reuse the same encoded snapshot records. Changed snapshot
contents or a different profile require a fresh export; matching UUIDs alone
are insufficient.
Consent, source changes, acknowledgements and definition publication remain
main-actor-owned. Every worker result is checked against the current profile,
account epoch and consent revision; definition publication also rechecks the
original definitions before compare-and-swap. Disabling sync or opting in again
cannot authorize an older preparation. Pending-source settings read descriptors
without reconstructing library schedules, and revocations do not wait for that
reconstruction.

The bridge partitions incoming records off the main actor, applying current
schedule participation even when it reuses parsed record IDs. Each profile's
adapter prepares and captures only its own partition and still checks ownership.
Portable journal reads and full record validation are prepared off the main
actor, then reused for one bridge operation. Preparation does not hold the
journal lock during decoding. Writes and resets invalidate other adapters'
prepared views; UI-facing readers require preparation rather than falling back
to synchronous decoding. Pending-source lists reload asynchronously, while
saving a source checks only its own descriptor record. Prepared journal data is
discarded when the operation ends.

Settled captures retain a bounded per-profile receipt, not decoded journals or
schedule snapshots. Before reopening large payloads, the bridge checks current
consent, namespace/account epoch, portable preferences, source configuration,
definitions, playback holds, SQLite change counters, Keychain publication
manifests and imported-file/journal metadata. SQLite counters cover writes from
both the current connection and other connections; file identity checks reject
evicted or replaced databases. The cloud fallback must also exactly match the
previous capture's input, not its output: unacknowledged local uploads may differ
from the server baseline. Reuse returns the previous local output. With unchanged
inputs, polling skips journal decoding,
snapshot reads, schedule partitioning and identity/guide exports.

Successful, settled captures qualify after their inputs remain stable through a
complete operation. An otherwise settled capture rejected solely by the library
export's size guard also qualifies, retaining its unavailable status and previous
library records rather than publishing a prefix or claiming recovery. Unchanged
oversized inputs must not be reread and reserialized on every poll. A real edit
invalidates that receipt and retries immediately. Storage quotas remain enforced.
Pending transfers, other unresolved changes and transient failures continue
through normal reconciliation. Remote apply and account/profile/consent changes
invalidate receipts. Stores without authoritative revision support retain the
full path. Receipts keep compact SHA-256 fingerprints of the cloud input and only
the local output that differs from it, rather than retaining another entire
schedule collection. Fingerprint checks run off the main actor. Retained output
is capped at 64 MiB, with 50,000 fingerprint/output entries across profiles; an
unchanged collection larger than 64 MiB still qualifies. Wire formats, schedule
agreement and polling cadence are unchanged.

The journal enforces its **128 MiB storage budget** before writing. Large
payloads (8 KiB or more) use a local zlib frame only if it halves their size.
Smaller or poorly compressible records stay in their original form. The charge
includes the receipt and at least half the uncompressed payload, even when the
file is much smaller. Thus a committed journal fits both the disk ceiling and
the 256 MiB decoded staging ceiling. Each frame has a checked decoded length,
checksum and end of stream; it restores the exact wire bytes, including fields
this version doesn't interpret. No channel, pending change or deletion is
discarded to make room. Charging uncompressed records at full size keeps the
disk ceiling meaningful for them too.

Existing Base64 and raw journals are validated before migration; eligible
records are replaced atomically at the next write. Old Base64 expansion alone
can be discounted when opening a legacy journal. Shrinking records are
committed before growing ones, so an interrupted migration can resume with
mixed formats. The cloud record format is unchanged; older app versions do
not gain these local limits and cannot read compressed journal files on an
in-place downgrade.

Each export and incoming preparation has a separate 256 MiB staging quota and
50,000-record bound, not a 64 MiB whole-library memory limit. Encoded records
above a **4 MiB working buffer** spill to invocation-owned, memory-mapped files.
Their file names are unlinked before payload bytes are written. Each returned
`Data` owns its mapping, so releasing the export owner cannot invalidate a
retained value, and process termination reclaims the backing without requiring
`deinit`. Startup removes only recognized old numbered-record staging folders
from this app's temporary directory, off-main, even when sync is disabled.
These are per-operation working limits, not a claim that all simultaneously
retained exports together occupy only 256 MiB. Sync may reconcile up to 400,000
entries across saved schedule snapshots to accommodate overlapping lineups;
the 200,000-item generation budget and 50,000-item per-snapshot limit are
unchanged. Downloaded IPTV stations are not schedule entries: only stations
with user-authored state (or existing sync records) participate.
Journal reopening validates one wrapper at a time with the same bounded backing;
prepared snapshot entries retain only validated identity and encoded bytes, not
a second decoded copy of every item. Opt-in replay and failed-apply hydration use
that validated identity too; immutable snapshot parts have no local preference
fields to compare, so replay must not decode their bodies on the main actor.
The export still owns the immutable schedule
inputs, and the existing cloud ledger/transport still owns its record dictionary;
this is a bound on additional preparation buffers, not a 4 MiB whole-app RAM claim.

Snapshot digests stream the exact existing sorted-JSON bytes one item at a time.
Snapshot-part IDs, v1 wire records and digest values are unchanged. Deferred import
decodes parts on the worker only when assembling a required snapshot, checks all
parts and the complete digest, and keeps each incomplete definition pending.
The prior schedule remains authoritative until its replacement passes ordinary
snapshot staging and definition compare-and-swap publication.

Journal commits stage record descriptors rather than another fully serialized
collection. The worker encodes and writes one bounded wrapper at a time; quota
charges are checked before any new records are written. Storage quota,
record-size and record-count failures remain explicit and never authorize a
partial schedule. Retired temporary backing is reclaimed with its mappings; failed/cancelled
operations retain no reusable authority. A fresh device can receive more than
64 MiB of valid parts in one preparation or progressively across deliveries.

Replacing or deleting a known library definition retires snapshot parts only
when no remaining definition revision references that generation. Current,
future, retained and pending revisions all count. Retirement uses explicit
tombstones; old unreferenced parts are not discarded merely by age or absence of
a definition, because a delayed transfer may deliver its definition later.

Unchanged schedule exports are reused by the worker after comparing the complete
definitions and snapshots, not snapshot IDs alone. Authorization reads still
check current credentials and durable definitions each time; only their
unchanged hashes and validated JSON are reused. External edits, storage errors,
profile changes and credential rotation retain their existing revocation checks.

Transient server-discovery failures that leave no lineup retry one minute after
the attempt finishes while the library host is active, instead of waiting for
the normal 15-minute refresh. A working partial lineup keeps the normal cadence. Playback identity
holds still defer refreshes. The empty guide exposes the same per-server errors
as source settings; tvOS source management opens as a full page rather than a
compact quick-action sheet.

Preparation shows the current stage, library/server, count and elapsed time.
Connection failures remain source-specific and wrap instead of truncating.
The compact history copy retains the watched-coverage threshold, no-resume rule
and original-file requirement.

Channel checks use bounded probes and keep unsupported, blocked and uncertain
results distinct. Only confidently missing streams can be automatically hidden;
restoring a scan-hidden channel does not change a manual hide. Scanner network
permissions do not grant the media engine a transport capability it lacks.

DVB-I, DASH-specific integration, catch-up,
programme-rating restrictions and recording management are outside this
implementation. Source-configuration PIN protection is not a
programme-content rating filter. Real tuner installations remain a validation
gate beyond controlled provider fixtures. Many streams still lack a confidently identified schedule;
more name guesses are not a substitute for accurate provider/region mapping.

The normal shell owns account/profile models; the Live TV feature does not
create a second account or profile stack. The small
`FeaturePlayback.LiveChannelPlayerView` hosts the existing real engine without
constructing the VOD `PlayerViewModel`, VOD reporting sessions, resume
writers or trackers. Live server sessions have separate UUID-scoped first-frame,
progress and cleanup reporting. This avoids incorrectly treating an endless channel as a
movie while leaving ordinary library playback unchanged. The app shells inject the
player into `FeatureLiveTV`; UI feature modules do not import one another.
The app also injects the `LiveChannelEngine` implementation into the host, so
`FeaturePlayback` does not depend back on `EnginePlozzigen`. Engine initialization
failures are visible; the prototype never silently substitutes direct AVPlayer.

The paired `FeatureLiveTV` / `FeatureLiveTVCore` types are explicitly named
`LiveTVPrototype*`; they are not a final provider API. The core's synthetic
30-channel fixture catalog remains Debug-only for deterministic guide/filter/state
tests, separate from the real catalog used by the app. Without supplied channels,
the Release model is empty; imported listings never receive synthetic gap fillers.

## Live activity and diagnostics

Account-backed IPTV guide batches write `IPTV_GUIDE` events to Recent Activity
on both platforms. A random batch ID links the source mode, requested channel
count, Xtream-to-XMLTV fallback counts (empty, malformed, or unavailable),
channels whose whole window the saved index answered (`indexed`), and
completion outcome. Up to six operation samples retain the first four, first
failure, and last operation, with the omitted count reported explicitly.
Samples identify `get_simple_data_table` or XMLTV, lookup/request/download/parse
stage, observed HTTP status and allowlisted response type, bytes, cache use,
returned listing count, elapsed time, and a classified failure/network code.
Cached XMLTV does not invent an HTTP response; cancellation is not a failure
or success. These diagnostics add no requests or retries and do not change
fallback selection. They contain no hosts, URLs, account/channel/program
identities, credentials, raw headers/bodies, or error descriptions.

Guide-only endpoint failures show **Guide unavailable**, not a claim that the
server's channel API is unsupported. Working channels and previously loaded
listings remain available. After reproducing, use **Settings > Help & Diagnostics
> Recent Activity** to copy the log, or enable **Share Crash Reports** and use
**Send Diagnostics > Send to Developer** with a short identifying note.
Guide events are local recent activity, not new automatic telemetry; a reporter
must run a build containing this instrumentation to supply the missing evidence.

Copied playback reports use `plozz-live-tv-2`; `stream_format` is separate from
the report-format identifier. Both the local report and opt-in failure telemetry
retain the engine route, first-frame state, up to eight nested native error
domain/code pairs, and the last four native error-log domain/code pairs. Native
logs are read off the UI actor with a 500 ms deadline and at most two outstanding
readers process-wide. Missing items, busy readers, and timed-out captures are
explicit, not interpreted as an absence of native errors. A replaced or stopped
playback cannot publish a late capture into its successor.

The authenticated IPTV proxy keeps a bounded, playback-local delivery history:
the latest completed root GET (or the current attempt until one completes),
first failed upstream attempt, and eight recent attempts,
including successful responses. Facts include root/child role, GET/HEAD, relative
timing, HTTP status, observed format, redirects/cross-origin delivery, range
presence/validity, expected/received bytes, and network error codes. HLS facts
include target and maximum segment durations, media sequence, segment count,
master/end-list flags, byte ranges, initialization maps, and encryption presence.
They are observations, not a playlist validator or a new retry policy. A child
404 remains available even if AVFoundation replaces it with a generic failure;
an earlier recovered request does not become the terminal error.

For live root GETs, the relay also recognizes HTML/JSON/XML document signatures
or an empty body from its existing 16-byte prefix. A recognized non-video
response fails without opening a second origin request, preserving the actual
HTTP status and a fixed body classification in the error shown to the user.
It does not infer authorization failure. Unknown prefixes, HEAD, byte ranges,
opaque HLS children and on-demand delivery keep their existing behavior.

These reports never include URLs, hosts, IPs, channel names, response bodies,
raw headers, native descriptions, or native error-log comments. Local copying
does not enable telemetry; the existing consent-generation, report-count, and
deduplication gates still apply. Diagnostics make a subsequent failure more
actionable but cannot reconstruct the missing evidence in an older report.

The centered activity indicator is owned by `LiveChannelPlayerModel` and driven
by AetherEngine's typed `playbackPhase`, gated on
`hasFirstFrameReadyForDisplay` for initial video. Connecting, buffering, seeking
and reconnecting are distinct. The host no longer reconstructs engine state
from AVPlayer transport hints or a second playback-clock classifier.

TV controls keep one stable set of focus targets. Live playback reuses the normal
player's `InfoActionButtonStyle`: white labels at rest and black labels on a
white capsule when focused, with both colours changing together. The same style
covers transport, Favorite, loading, retry and close actions. Its type stays
constant as focus changes, avoiding replacement of the focused control.
Shared CoreUI focus-activity observation and monotonic inactivity tracking
keep native remote input non-consuming and use the same four-second grace
across live-player and Multiview overlays.
An available transport or recovery action receives focus; normal TV playback
has no top-right Close control. The connecting indicator does not intercept input. On-device regression checks
must include video rendering and Back/Close while a channel is still connecting;
the headless package test runner has no window scene to exercise TV focus.

Live loads use `isLive: true`. The expanded single-channel player requests
bounded local retention on compatible feeds unless the profile turns it off.
Native HLS uses the origin's sliding window; Aether owns route selection,
engine state and recovery. The host uses actual seekable ranges and Aether's
Go Live API, never a fabricated timeline or a guessed seek target. See
[Live rewind scrubbing](../Sources/FeaturePlayback/README.md#live-rewind-scrubbing)
for route selection, disk limits, and preview/Multiview behavior.

The host subscribes to `liveSourceReset` before loading. A fixed public channel
reopens the same URL, with one automatic retune in flight, at least 20 seconds
between automatic attempts and at most three before recovery is exhausted.
Five minutes of continuously observed playing state with a presented frame and
an advancing playhead replenishes that allowance. Pause, inactivity, buffering,
seeking, a new load, backward/nonfinite clocks or more than five seconds without
observed progress discard the healthy interval; elapsed wall time alone does
not count. This clock observation only qualifies recovery credit, never changes
the engine's published playback phase or starts a periodic retune.
Duplicate signals coalesce, pause/inactivity defers recovery, and exhaustion is
visible. Two manual retries remain available; they do not replenish automatic
recovery's budget. Startup is bounded at 30 seconds and sustained activity/stall
at 60 seconds, leaving room for Aether's own recovery before failing visibly.

Brief inactivity pauses the current feed and cancels pending tunes without
releasing the current server lease. Background entry or leaving Live TV closes
ordinary playback; an explicitly authorized mobile PiP/AirPlay continuation
retains its exact player and preparation until it ends or loses authority.
Returning to active browsing follows the Live previews preference; touch browsing
still requires selecting a channel. Stop, failure, authorization changes and
replacement invalidate outstanding loads and seeks. Ordinary VOD playback and
its lifecycle remain unchanged.

Mobile cellular playback is allowed by default. The optional "Stop without
Wi-Fi or Ethernet" control stops playback after detecting a network change.
The engine does not expose per-request cellular restrictions, so this is not
a guarantee of zero cellular bytes during a handoff.

Debug diagnostics use the existing `HandoffDiagnostics` bounded playback journal
and `PlozzLog` recent-log ring, tagged `LIVE_TV` with `engine=AetherEngine`.
Snapshots include typed playback phase, actual video route, first-frame readiness,
playback/buffered positions, behind-live time and seekable bounds. Changes are coalesced to at most one
snapshot per second; steady playback emits a heartbeat every ten seconds.
Lifecycle and classified failure events are also recorded. Correlation uses a
random session ID, not a channel name, locator or credential. Error text and
raw URLs are never included in these new events.

Committed focus previews record monotonic `settleMs` separately from the
player's tune-to-first-frame timing. A canceled focus request emits no tune
event. Startup timings describe actual first-frame readiness, not merely a
manifest response or successful `load` return.

The journal is `Library/Caches/Plozz/playback-trace.log` (64 KiB limit).
Use existing in-app diagnostics export when available. Do not copy the active
tvOS app container, attach a debugger, or relaunch with `--console` during
someone's viewing without authorization: these can interrupt playback.
The existing `PlozzigenVideoEngine` log mirror is reused; the live host installs
no competing `EngineLog.handler`.

Terminal live errors retain Aether's typed `PlaybackErrorInfo` classification.
Explicit source HTTP refusals, connection failures, rate limiting and decoder
failures receive distinct channel-specific copy, rather than generic media-server
or sign-in instructions. Native AVFoundation failures do not imply a particular
HTTP status unless the engine actually supplies it. Bounded failure diagnostics
include an allowlisted error kind/domain and numeric code; messages are not
regex-parsed for classification, and raw locators are not added to those fields.

Run the focused model and native layout tests through the existing simulator runner:

```sh
tools/run-tests.sh FeatureLiveTVTests FeatureLiveTVCoreTests FeaturePlaybackTests EnginePlozzigenTests
```

`LiveChannelFullscreenPresentationTests` additionally needs an app-hosted tvOS
test target with a window scene; the standalone package runner skips it.
It exercises native sidebar/top-bar presentation, actual dismissal, focus
ownership, in-flight startup, channel changes and reuse of the engine's output
view. It does not substitute for a physical Siri Remote usability pass.

The [native Live TV regression fixture](../Tests/FeatureLiveTVRemoteTests/README.md)
provides that scene-backed host, actual remote Search traversal and isolated
source-onboarding navigation. Its independent project and inputs are committed;
it does not require a configured server or download a channel feed.
