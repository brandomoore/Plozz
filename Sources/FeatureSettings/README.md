# FeatureSettings

**Tracker v1 exposure:** Connecting a tracker starts its supported tracking activity.
The first switch is named for the service (for example, **Use Trakt**). Turning it off
pauses tracking without disconnecting. **Watch history** groups 2-way sync, its libraries
and the last result. An **Experimental** badge appears beside **2-way sync** before and after
opt-in; it does not apply to playback reporting. Library controls are hidden when 2-way sync is off. Turning it on
asks which libraries to sync; canceling reads no history and leaves sync off. **Start sync**
enrolls only the confirmed libraries. Once enabled, one library displays its name and badge directly. For multiple libraries,
the collapsed row shows the selected count; expanding it lists each library once with its badge and switch.
On mobile, the Settings list must show the entire sync error at the available width.
While a check is running, its current stage and available page counts replace **Sync now**.
Wrapped errors use the same inner clearance as Settings descriptions; the group owns the horizontal inset.
**Account** groups connection status and account actions. Every tracker uses a red **Disconnect** button.
**2-way sync** brings supported
tracker activity into matching titles on selected media shares in Plozz. Enabling sync
imports existing watches and supported paused positions without a second confirmation.
For Plex, Emby, Silo, and Jellyfin libraries, Plozz can report playback to the tracker,
but 2-way sync does not import watch history back into those libraries.
Outside MDBList, one-time imports and exports, PublicMetaDB watchlists, history management, ratings, contributions,
discovery, external-ID tools, and the Last.fm listening-history browser are not v1 destinations.
The implementation notes for those tools below describe deferred code, not shipping entry points.

`TrackerSettingsUI` owns the shared activation and sync rows, PublicMetaDB
key entry and the iPad/Mac account controls. `TrackerServices` in `TrackerRuntime`
registers the service handles, supported history readers, playback receivers
and Watchlist destinations for all three shells. Settings and search use
`SettingsSearchPage.trackerPages` for availability and order. Keep platform
browser callbacks separate from service capability and credential policy.

On Apple TV, iPhone and iPad, each Settings search builds its localized index
off the main actor and reuses it across keystrokes. Changes to locale, platform,
profile restrictions or available features invalidate it. Only results for
the current query and scope can appear; empty searches show suggestions directly.

Tracker QR codes and device-flow browser buttons carry the displayed user
code, never the polling credential. `TrackerPairingLink` uses `user_code` for
Trakt, `code` for WeTrakr and `/pin/<code>` for Simkl. MDBList supplies its
own complete `user_code` link. Keep the manual address and code available
as a fallback. Prefilling a code does not grant approval.

**Trackers → MDBList** appears only for an authorized adult profile with a usable
device-code registration. Apple TV and Mac show a QR code and manual code. iPhone and
iPad use the same approval layout as Plex: **Open MDBList** opens the prefilled
page in the default browser, and `mdblist.com/oauth/device/`, the code and its
countdown remain visible for manual entry. An approval survives closing and reopening the page.
Like PublicMetaDB, the disconnected account shows only its Connect action.
Access is explained during authorization,
including alongside the device code. Connecting starts playback reporting but
does not sync the watchlist. **Sync watchlist** asks before adding all titles
saved in Plozz to MDBList. Only **Enable sync** starts syncing; canceling
leaves it off, and switching it off takes effect immediately. Browsing existing lists and using
**Refresh lists** work without either switch. List editing stays on mdblist.com.
Turn off **Track playback** to avoid duplicate reporting from a server plugin.
Ongoing sync for eligible media shares is a separate choice.
Comparison and export require review before writing and are hidden when using
only trackers for watch history. Settings search opens the matching control or
the connection prerequisite, never an authorization request.

PublicMetaDB catalog labels load verified title names, retaining the exact TMDB
ID and child coordinates as a fallback when lookup is unavailable. **Open title
in Plozz** uses the shell's normal detail route rather than a second playback or
request implementation. Child history uses **Open show in Plozz** because server
episode numbering must be resolved by the normal show page.

PublicMetaDB confirmations compose every paragraph into one localized `Text`
through `publicMetaDBConfirmationMessage`. Native dialogs can omit sibling
message views, hiding visibility, propagation or publication disclosures.
Keep the reviewed date or vote details in that same message.

PublicMetaDB contribution reads belong to the enclosing page's
`publicMetaDBRead` modifier, never to the lazy rows emitted by
`PublicMetaDBReadContent`. Result-row appearance must not start another request.
The shared read model fences connection, selection, refresh and disabled scopes;
each action remains a separate native row. Rating browsing can show an explicitly
capped collection, but contribution changes still require complete readback.
Single and batch rating scores use native menu pickers with explicit accessible
labels and values. Do not rely on the automatic tvOS picker style: it compresses
all 101 scores into an unreadable segmented control.

Settings → Sources lists the current viewer's connections before **Add Source**.
Both Settings and the guide open the same account-ID-based editor. Libraries
are the source's actual discovered libraries; changing guide visibility does
not remove its movies or shows. Rename and removal affect only this profile,
not the household sign-in or navigation shortcuts. Each saved IPTV playlist
has its own row even when several share an origin. Website logos use the
public origin only; playlist addresses stay in secure storage. Xtream sources
also have a **Live stream format** menu. When both formats are advertised,
MPEG-TS is the default unless this viewer has saved a choice for this account.
Choose HLS if a provider's raw stream is unreliable or its HLS playlist offers
a longer seek window. Changes apply to the next tune. If the server offers only
one supported format, Plozz uses it. Ordinary playlists keep their supplied URLs.

Mobile customization choice groups use the same Settings cards and content
insets, including contained groups such as Hero content sources. TV row sizing
does not select a different mobile section style. Enabled switches keep the
system green appearance instead of inheriting the page's monochrome navigation tint.

The Settings screen and its detail pages. Profile-aware and integration-aware.

In the Libraries picker, SMB roots on the same host and port share a header
only for the same saved sign-in. Each named root controls its own profile
membership. Mixed roots retain individual catalog choices; Browse Files stays
inside the library. This grouping never changes connection or credential identity.

On Apple TV, a newly opened Settings page should focus its first enabled
content control, not the Back button. Back remains reachable with the remote.
When the Settings root remounts, it scrolls the remembered category into view
before the pinned sidebar hands focus back to it.

PublicMetaDB connection and tracking settings are shared across TV and mobile.
**Connect PublicMetaDB** opens direct, secure key entry on mobile without
starting browser pairing. On TV, **Connect PublicMetaDB** immediately starts
pairing and displays `plozz.app/pmdb`. The QR and short code appear
when ready. Below them, **Enter API key manually** cancels pairing and
opens the secure field, including during loading or an outage. The keyboard
opens only when the viewer selects the field. PublicMetaDB and
the other trackers share `TrackerConnectedStatus`, including the native-platform
checkmark and green connected label. Replacement
still requires confirmation; pairing never enables history or playback consent.
Cancelling an unfinished or failed replacement restores the saved connection
through read-only verification. A credential-persistence failure stays visible;
closing the form cannot imply that the required retry succeeded.
The replacement and disconnect launchers are ordinary native buttons; only
their confirmed actions have the destructive role.
The server watch-status setting uses marking a movie watched as its example:
the update applies to matching copies on all the viewer's servers.
On Apple TV, **Sync across servers** stays focusable whenever visible, so
viewers can set the preference before adding a second server.
**Use only trackers for watch history** is an experimental per-profile opt-in under Trackers.
It leaves the cross-server sync preference intact but hides it while on. Servers
and media shares still supply playable titles, not watched status or resume
positions. Connected, enabled video trackers supply the history; disconnecting
all of them leaves Continue Watching and Up Next empty. With multiple trackers,
a newer pause can resume a previously completed title; completion wins a tie.
A tracker without playback positions can still contribute watched episodes to
Up Next. Both shelves require a matching playable library item. Turning the
setting off restores server history without backfilling tracker-only plays.
Watchlists and favorites are independent.
Native media menus, Picks, list entries and history records share title-level
controls for explicit tracker history and ratings. Publishing
and deleting contributions require confirmation and fresh readback; votes use
the authenticated own-vote field rather than inferring ownership from names.
Unsupported identity is explained without guessing a match or sending a tracker request.
External-ID controls retain conflicting contributions and offer reverse lookup,
explicit publishing after a two-direction conflict review, exact deletion and
votes. These actions never replace server IDs or episode ordering.
Anime mapping pages distinguish logical seasons from TMDB coordinates, preserve
cross-show/specials chunks, and separately confirm whole replacement,
current-key season deletion and exact-chunk deletion. Cached or uncertain
readback blocks replay rather than claiming the operation was confirmed.
Community-rating lookup is a separate, default-off profile preference. Its
description discloses title lookups and preserves existing ratings/server metadata.
**Compare watch history** is a separate, one-time import. The review names the
selected destination: a share changes this profile's history in Plozz; a managed
server changes that server user's history. An anonymous share displays its name
without a username. Confirmation does not enable ongoing sync.
The page owns its ephemeral approval and revokes undelivered work
on exit. Comparison and export share the grouped Settings result list. Counts,
status and selected-only filters, title search and bounded pages let users
review large inventories without bulk selection. Filters never alter the selection;
competing changes to one destination item cannot be selected together. See
[PublicMetaDBService](../PublicMetaDBService/README.md) for current
coverage, history fidelity, and remaining integration work.

**2-way sync** is off until the user enables it on the tracker account page.
Only Plozz-managed watch state for this profile's selected network libraries can change.
Enrollment starts the first check immediately. A single eligible share is named at the switch;
with several shares the user chooses the destinations once. Historical import applies only to
the originally selected shares and categories. Previously skipped history stays skipped.
Older watched-only enrollments require a fresh opt-in before progress can be imported.
Returning to the app checks eligible trackers after the libraries are indexed. Repeated index
callbacks in the same foreground visit are coalesced; failed checks retain backoff. **Sync now**
checks all eligible activity present at the start across every selected library in one action.
Writes are batched internally and checked against current tracker and destination state.
Disabling 2-way sync leaves reporting on and does not undo updates.
**Last sync** shows confirmed updates from that check. Expand it for counts by
library: matching history, skipped comparisons and their reasons, and deferred
entries. Titles in active playback are deferred until playback ends. An unverified
update instead names the library to check and is not automatically repeated.
Older saved results have no per-library breakdown. Opening the result never reads or writes history.
Pre-beta permissions cannot authorize sync. Opening settings reads no tracker history. The comparison
entry retains its reviewed snapshot as evidence, not the previous page's write
authorization; returning to comparison creates a fresh session.
The comparison distinguishes a previously watched title from one never watched,
even when the current viewing is incomplete. Its resume position is shown separately.

PublicMetaDB, WeTrakr, Trakt and Simkl offer watched state and compatible resume points. AniList and
MyAnimeList retain their completed-movie-only import restriction. Unsupported
categories are neither displayed nor accepted by the controller. Simkl retains its
activity-gated read path on foreground checks. None installs a polling timer.
Anime rating, count and list-update edits do not turn an existing completed movie
into a new completion for automatic import.

Trakt, WeTrakr, Simkl, AniList and MyAnimeList expose **Export server history**, using the shared
native export page. The user chooses one server user and library, previews,
selects up to 50 titles, then confirms. AniList and MyAnimeList copy movie
completion without dates or play counts. WeTrakr copies watched movies and
exactly identified episodes with known or explicitly unknown dates, never
repeat plays or whole-show expansion. Trakt requires a known server watch date and
exact movie or episode/parent identities; undated sources remain unsupported.
Simkl exports
only exact movie-catalog matches with explicit known or unknown dates; episodes
and anime-catalog entries remain unsupported. Existing watches, conflicting progress
and explicit planned/on-hold/dropped list choices are protected. Back,
source changes and reopening discard the selection. Mobile pickers, title
switches and actions occupy separate native List rows; TV uses native directional
focus. The confirmation discloses tracker-account effects and possible racing
edits without granting ongoing permission. PublicMetaDB retains its richer
watched/resume exporter and existing receipt format.

Permissions use the stored connection identity, not a process-local generation.
Refresh and relaunch preserve it; a fresh sign-in replaces it even if the service
returns identical token bytes. Disconnect and replacement revoke the device-local
permission before changing the credential, using its profile namespace even
if another profile is visible. Failed revocation pauses current-process delivery
and requires retry rather than claiming durable disconnection.
PublicMetaDB uses a specific credential-change failure state so this required
retry is visible instead of being swallowed by the generic unknown-error copy.

Trakt and Simkl use this same comparison and approval page. A paused percentage
can resume a matched media-share file using that file's measured duration, not a catalog estimate. Episode imports
require corroborated episode and parent IDs rather than inferred numbering.
Simkl's aggregate episode counts remain informational, never invented individual
watches. Its read-only comparison checks activity before fetching changes and
reconciles removals without clearing server state; see
[SimklService](../SimklService/README.md).
WeTrakr uses the same page with complete, cursor-paged individual plays and
playing-list observations. Unknown watched dates remain unknown. Paused progress
is eligible only with the tracker-supplied runtime and a compatible server
runtime; active or runtime-free percentages stay informational. See
[WeTrakrService](../WetrakrService/README.md#reviewed-server-history-comparison).
AniList's comparison preserves list status, episode counts, repeats and personal
scores. Only a completed, exactly matched movie can offer a watched-flag import;
aggregate series progress never becomes individual episodes. The shared page
also displays Simkl's aggregate counts without making them importable. See
[AniListService](../AniListService/README.md).
MyAnimeList uses the same informational anime-progress presentation and
completed-movie approval rules; see [MALService](../MALService/README.md).
The existing TV Last.fm account exposes read-only listening history, separate
from movie/TV comparison and server play-count changes. See
[LastFmService](../LastFmService/README.md).
All connections keep their existing independent playback/watchlist behavior.
Watchlist destination selection is a separate, device-local profile consent.
It names the selected list, discloses visibility and cross-destination effects,
and can be stopped without deleting remote records. Connecting a key does not
enable this choice automatically.
Playback reporting has its own confirmation and device-local profile consent.
It explains progress/completion thresholds and duplicate-reporter limitations,
shows unresolved delivery failures, and does not authorize history imports.
Owned PublicMetaDB list management confirms visibility and destructive actions;
public-list browsing is read-only. Account sheets close on key/profile changes
so old list choices cannot be applied under a newly connected account.
Individual history records support confirmed date changes, exact-play deletion,
resume clearing and undropping without importing those changes to media servers.
Multi-play deletion selects at most 50 observed records per page and confirms
the selection before any writes. Partial completion stops further records and
requires a fresh history read/selection, not a blind replay.
Adding a play is explicit about preserving rewatches and unknown dates. Mobile
uses a native date picker; TV currently uses native ISO-8601 text entry with
explicit time-zone validation. Shared mutation state blocks double submission,
cancels on exit and prevents immediate retries of uncertain writes.

Settings search opens **Auto-hide controls** or **Auto-hide delay**
under Playback → Player on TV, iPhone, and iPad. The profile mode defaults to
**While playing**. **While playing or paused** also clears the paused picture
without resuming playback. **Never** leaves dismissal to the viewer and hides
the delay control. VoiceOver and Switch Control suspend automatic dismissal.
The delay is local to the device, defaults to 4 seconds and adjusts from 0
(immediate) to 10 seconds. The mobile slider uses 0.05-second steps, with
one guide mark per whole second. The TV stepper uses
quarter-second steps. Video starts with controls hidden regardless of the delay.
The delay applies on resume, and on pause only when paused controls can also hide.
The helper shows how long manually opened controls stay up after the last
input: the selected delay or 4 seconds, whichever is longer.
Multiview is independent.
Apple TV's **Player** group also contains **Show and hide controls by tapping the remote**,
independent of Seeking. It applies to the on-demand player.
Apple TV always filters short horizontal swipes during playback without changing paused scrubbing
or button skips. It also requires a clearer downward swipe to open Info, even
when paused or when **Seek without pausing** is off.

Playback starts with **Autoplay & Up Next**, **Intros, credits & more**, and
**Resuming playback** on Apple TV, iPhone and iPad, followed by **Streaming quality** on mobile only.
The remaining order is **Seeking**, **Player**, **Audio**, **Video**,
**Versions**, **Discs**, **Advanced**. External player stays under **Advanced**.

**Settings → Trailers & theme music → Trailers before playback** shows On or Off
and opens a separate page independent of Home and detail trailers.
**Play trailers & pre-rolls** defaults to **Automatic** with one trailer before
movies. Saved choices, including Off, are preserved. Server never adds library
picks: Jellyfin and Emby choose their own movie or episode queues, and Plex
movie queues support **Pre-roll only**.
**Automatic** keeps server bumpers and prefers identified promotions with future
release dates. With no usable queue it can fall back to attached movie trailers.
**My Libraries** skips server queues and works with network shares and Silo too.
**Discover** selects identified server trailers without a matching movie in
the viewer's active libraries. A connected Plex server can supply theatrical
or Blu-ray previews for a movie playing elsewhere if it has the same movie
by verified external ID. Identification of these promotions requires TMDB.
**Mixed** alternates Discover and library picks, starting with Discover.
With no qualifying previews, Discover goes straight to the feature and Mixed
can still use library trailers. External YouTube links never autoplay.
Without a native queue provider the source menu is hidden. In Server mode
Jellyfin and Emby control the entire intro sequence.

For **Trailer folder**, open a connected network share (such as SMB or WebDAV)
or a Jellyfin or Emby folder library. Browse to a directory containing only
trailers and choose **Use this folder**. **Include subfolders** is off by
default. **None** clears the selection. Indexed shares require a subfolder
and are unavailable if a profile has disabled any of that share's libraries.
Plex and Silo do not expose this file browser.
Automatic, Mixed and My Libraries recheck the path before using it. A bounded
scan checks up to 32 directory pages and collects up to 24 clips; known
runtimes over ten minutes are excluded. To enable movie actions, name a
clip `Movie title [tmdb-123].mp4` using the actual TMDB movie ID. Only the ID
is looked up, not the filename. Without a verified match the clip can still play
without movie actions. Plozz supplies no trailer feed and requires no Plex Pass
for these files.

With multiple eligible libraries, Automatic, Mixed and My Libraries link to **Plozz trailer libraries**.
Reorder or disable libraries here without changing Home, navigation, the playing
server's queue or the feature itself. A single enabled library needs no editor.
Both watched filters default on. Kids profiles have no cinema controls.

Playback's **Video** section groups Video upscaling and beta-only Dolby Vision
conversion in one card, followed by a card for Video buffer
and Live TV buffer. Apple TV adds a third card for the two display fades. Each
switch has its own note about the corresponding Apple TV Match Content setting;
neither switch changes the display format. Dividers separate controls within a
card; a narrow gap separates topics.
**Default player zoom** uses the shared native menu on TV and mobile.
Each profile stores separate iPhone, iPad and Apple TV choices; the current platform's
control edits only its own choice. Custom exposes the existing 50-200% range.
Saved movie/series mode overrides take priority. Auto-crop's pinch-selected
screen-edge/cutout-safe framing instead carries across all videos for that device
type and profile. Changing Custom's percentage preserves that shared framing.
The playback settings payload carries all three defaults through profile switching,
transfer and sync.

**Resuming playback** groups the resume-or-start-over prompt with the rewind
interval for returning to a title. Skip intervals apply during playback instead.

Live TV's **Clean channel names** switch is profile-scoped and off by default.
The shared TV/mobile section previews up to three distinct original names from
the authorized loaded IPTV catalog, preferring names affected by cleanup.
It updates immediately without fetching a source or changing stream/guide identities.
Hidden and manually renamed channels are excluded. With no eligible loaded names,
the fallback is explicitly labeled Example. Custom names win;
the formatting rules and retained metadata are documented in
[Live TV](../../docs/live-tv-prototype.md#channel-name-presentation).

On mobile, Appearance starts with the shared visual theme cards, Gradient
Backgrounds and Liquid Glass. Cards, Artwork and Circadian Mode form a separate
group below. Theme previews share one horizontally scrolling row. Mobile swatches
are 75 by 55 points and widen equally for longer localized labels. Each shows a short heading line
and two poster tiles with subtle caption lines, inset from the rounded corners.
Theme search results open Appearance directly.
Theme previews on mobile and TV update immediately with Gradient Backgrounds,
using the app's shared ambient mesh or the theme's flat background. System
continues to preview both light and dark.

**Plozz logo** chooses the Home Screen icon. Default uses the filled-letter
wordmark; Plozzy uses the outlined TV icon. Both use the same in-app lettering and
the outlined mascot for expressions; Classic keeps its pixel icon and
expressions. UIKit's alternate icon is the source of truth for the whole
installation, not a profile or iCloud preference. The App Store image and
static TV Top Shelf banners are shared and don't follow this choice. On mobile,
the final Appearance section shows app-icon-sized previews in a single horizontal
row. Each icon is centered in a square above its label for equal top and side
padding. The default icon keeps the framing and silhouette of its iOS export.
tvOS declares its alternate image stacks as an array in `CFBundleIcons`.
Keep Xcode's alternate app icon names setting on iOS only; it generates a
dictionary that App Store Connect rejects on tvOS.
To regenerate the artwork on macOS, install `tools/brand/requirements.txt` in a
Python environment and run `python3 tools/generate_brand_assets.py` from that environment.

On mobile beta builds, Appearance → Music player sits beneath the theme controls
in the same group and exposes the per-profile choices Match App Theme (default),
Artwork, Black, Dark, and Light. Its visual cards use shared preview-card
styling, with each platform's actual player
background. Match App Theme previews the current app theme and Gradient Backgrounds;
explicit choices stay independent. The picker updates the active player's
settings model directly, without changing the app theme or music browsing pages.
Preview-card title heights match only within each visible row; wrapped labels
do not add empty space to other rows or single-column accessibility layouts.
Mobile preview grids and strips own even 8-point outer insets and gaps through
`settingsPreviewRow()`, without a second row inset from the group. Their 18-point
card corners nest inside the 26-point settings group; the 8-point preview inset
leaves 10-point swatch corners. Ordinary rows keep their 16-point insets.
Illustrated Cards rows, including the color picker, use `settingsIllustratedRow()`
for a 16-point gutter on every side. Single-line controls keep their compact height.
Onboarding and TV retain their standalone card geometry.
Settings search reaches the same
control; production mobile builds hide the page and its search entry. The TV-only track
details toggle is not offered on mobile.

Metadata Providers → Custom uses the shared reorder list. Drag a provider across
Disabled or use its context menu to disable or re-enable it. The Disabled area
remains visible even when all providers are enabled. On mobile, the empty
drop area's dotted outline sits equally far from the card's sides and bottom.

Ordinary Settings text inputs use CoreUI's `SettingsInputRow` with a native
placeholder and a persistent accessible name, not a caption above the field.
Existing settings groups/panels own backgrounds and insets; the row does not
add another surface or replace native editing, secure
entry, keyboard traits, focus, validation, or save behavior. Home row names, Seerr
connection fields, TMDB tokens, custom player URLs, and mobile subtitle-language
codes share this treatment. Search, authorization-code entry, diagnostic-message
composition, sign-in, server setup, and profile forms keep their intentional
task-specific presentation.

Version selection offers Ask every time, Choose automatically, and Use first from server
on both platforms and at first use. Use first from server uses the selected server's first
version and ignores remembered choices; a manual file selection still wins.

Version display in Playback > Versions defaults to Plozz Standard. Server Formatting
shows only the provider description, falling back to Standard per version. This
profile setting does not change selection or remembered choices.

Version selection is one native menu row showing its label and current value,
not an expanded list. Unconfigured profiles show Choose on first play without
changing the saved preference; the three choices are inside the menu.
Automatic version selection has a shared information button beside the TV
description below the menu, beside the selected mobile value, and beside the
first-use description.
The native help dialog explains remembered series choices and metadata-based
ranking with examples; opening or dismissing it never selects a playback mode.

Disc playback lives in a dedicated Discs section near the bottom of Playback,
just before Advanced, on TV and mobile. It uses the shared labeled menu row on TV, showing the setting name
and current choice rather than an unlabeled segmented picker.
Its helper note explains HDMV-only menus, automatic video playback for BD-J,
and the watch-progress limitation once on both platforms; disc action menus
and video pickers do not repeat it.

Follow [Settings copy and placement](../../docs/swiftui-guidelines.md#settings-copy-and-placement)
when choosing between a plain control, a group footer, and `SettingsDescribedControl`.
The shared components own helper typography, spacing, and separators.
Seerr appears with its monochrome logo in the active profile's category list
on TV and mobile, not under Manage Plozz. It edits only that profile's
connections; the existing Kids-profile restrictions still apply. The full-bleed
mark is sized against the Language globe without changing the icon column.
Downloads follows Live TV under Watching on mobile and uses that profile's
existing download model. It remains hidden for Kids profiles and unavailable on tvOS.

Seerr account, server and quality choices use the visible controller in the
requesting scene, including over season sheets. `MediaRequestButton` supplies
the popover anchor on mobile. A single native popover slides between choices
without dismissing between steps. Tap outside or use Escape to cancel.
Reduce Motion switches in place. tvOS
retains native alerts. Opening Settings prepares the selected account's
request controls; see [Seerr connections](../SeerService/README.md).

TV and mobile show the active profile above Watching. On mobile, **Manage Plozz →
Profiles** keeps **Edit** and **Done** in the trailing navigation bar while the
list scrolls. In edit mode, tapping a profile opens its settings instead of
switching profiles. Long-pressing a profile still offers Edit Profile.

The last row in **Player** opens **Player tabs**. All five switches are on that
child page on TV and mobile; Settings search opens the requested switch directly.
Labels match the player tabs, Info stays always available, and
visibility preferences are independent of autoplay and Up Next behavior.

Playback's **Video upscaling** control is shared by TV and mobile and is
profile-scoped. Automatic is the default, including profiles saved before the
setting existed; Off, Standard and Animation are explicit alternatives.
Only Automatic needs a hint: it enhances 720p and below, using Animation for
titles identified as anime or tagged as animation. Keep other format limits in the
[playback reference](../../docs/playback-engines.md), not in the row.

Movie & show details and Home → Hero both link to **Trailers & theme music**.
Under **Home & details**, **Autoplay in Home hero** controls the carousel's
background trailers. **Autoplay on detail pages** independently selects
Trailer, Theme music or Off. Each autoplay control shares a connected card
with its own **Start muted** switch when trailers are enabled. **Trailer volume**
sets one level for Home and detail autoplay. It appears when either is on and
uses the same 0–100% control as theme music, with a local preview sample.
New profiles start at 25%; saved trailer preferences retain full gain on upgrade.
Theme music volume and preview stay with the detail picker. Turning **Trailer sources** off suppresses manual
trailer actions and background autoplay without erasing surface preferences,
disabling theme music or changing trailers before playback.
Server only permits local/server trailers, excluding YouTube links even when
supplied by a server or already cached. Server + YouTube preserves background
preparation of manual links; YouTube never autoplays. Each surface retains its
own mute default, and detail theme music retains its profile-scoped volume.

On iPad, selecting a different sidebar category discards the previous category's
entire pushed detail stack. The reset targets the native detail navigation
controller, not the split view, preserving sidebar scroll position and search.
Profile changes and parental relocking also invalidate the detail identity.
Mobile disclosure and action rows share `settingsActionRow()` from CoreUI;
composite controls retain separate minimum touch targets with
`settingsControlTarget()`. Use `SettingsMenuRow` for cross-platform selections
or [CoreUI's mobile menu helpers](../CoreUI/README.md) for iPhone and iPad.
Native toggles remain independent.
Do not put `SettingsFormButtonStyle` inside `settingsActionRow()`: it overrides
the mobile padding while the group omits its own insets. Grouped Live TV links
inherit the TV form style from `SettingsSectionGroup` instead.

TV label customization uses `ViewCustomizationRow` for Only show descriptions on focus,
matching the neighboring controls' sizing and focus treatment. Its live episode
preview shows descriptions under every card by default, or only the focused
example when enabled, without changing the preview's layout.

## Tracker icons

`TrackerSettingsUI.TrackerMark` uses the same rounded, untinted artwork in
tracker lists on Apple TV, iPhone, iPad and Mac, and in Mac account headers.
Bundle each icon as `Tracker-<SettingsSearchPage.rawValue>.png` regardless of
which trackers are enabled by default. The backgrounds leave space around the
marks, and Simkl's cutout stays white in both appearances.

Sources: [Trakt](https://avatars.githubusercontent.com/u/5060045?v=4),
[Simkl](https://simkl.com/apple-touch-icon.png),
[WeTrakr](https://wetrakr.com/icons/icon-192.png),
[AniList](https://anilist.co/img/icons/android-chrome-192x192.png),
[MyAnimeList](https://myanimelist.net/img/common/pwa/mal-icon-192x192.png),
[Last.fm](https://www.last.fm/static/images/lastfm_avatar_applemusic.b06eb8ad89be.png),
[MDBList](https://mdblist.com/static/android-chrome-512x512.png)
and [PublicMetaDB](https://publicmetadb.com/favicon.svg) (rasterized at 240 px).
These marks belong to their respective owners and identify compatible services.

## Settings search

Settings search is local: queries are neither saved nor sent to a service or log.
The shared `SettingsSearchCatalog` indexes profile and device preferences,
including Home/Hero, artwork and labels, playback and subtitles, libraries,
Live TV, downloads, profile appearance, sync, metadata, diagnostics and startup.
Results use the current platform's destination and retain their query on Back.
Protected destinations retain their normal profile/PIN checks; search never
selects a server, library or user, enables a prerequisite, or submits an editor.
Unavailable controls lead to their existing prerequisite or availability message.
PublicMetaDB results lead to the current profile's Connect, Retry, or **Use PublicMetaDB** row.
Search never starts pairing or grants device-local consent. **2-way sync** stays in the selected tracker:
its grant, eligible media shares, and supported categories depend on that connection.
Individual histories, transfers, contributions, and list contents are not indexed.
Source-specific results reveal an appropriate source in the current profile's
Sources list without opening or selecting an account automatically. Included
libraries prefers a source with discovered libraries; Live stream format points
to a connected Xtream source, or Add Source when none is available.
Format discovery runs only for that search request, outside view rendering, and
is scoped to the authorized profile and current account credential revisions.
Lookup failures show an error and Retry instead of claiming no source exists.
Source editors anchor the identity, library choices, and format menu itself, not its
unopened options. Connection, rename, removal, and retry actions retain their
normal authorization and confirmation flow rather than becoming search actions.
On mobile, custom quality keeps its normal modal editor: Cancel discards the draft, Apply
updates only the selected network, and either action returns to the search.

Matching prioritizes exact titles, then prefixes, related terms, and bounded
spelling corrections. This is a curated synonym index, not a general-purpose
language model. Do not promise arbitrary semantic understanding or add aliases
for capabilities a control does not provide.

The initial cross-player terminology comes from the
[Infuse settings reference](https://support.firecore.com/hc/en-us/articles/360015608854-Settings-Overview)
and Kodi's [video](https://kodi.wiki/view/Settings/Player/Videos) and
[subtitle](https://kodi.wiki/view/Settings/Player/Subtitles) references:
continuous playback, streaming cache, forward/backward skip, skip steps,
background playback, landscape lock, gesture control, poster titles, external
ratings, and subtitle position. These are discoverability terms, not claims of
feature parity. In particular, audio passthrough is not an alias for lossless
conversion; display refresh-rate matching is not an alias for transition fades;
subtitle placement is distinct from audio/subtitle timing.

iPhone on iOS 26 and later uses the system search toolbar item in the bottom
bar; iPad keeps the native search field visible in the Settings sidebar without a
redundant Settings heading. Detail pages retain their titles. Earlier iPhone
systems use SwiftUI's native search placement. Mobile results use plain native List rows,
with shared title/breadcrumb keylines and no additional result-container inset.
On iPhone, returning from a result restores the query and keyboard. Dismissing
the keyboard leaves the query visible and clearable; it does not end search.
The compact Settings root places its large heading inside the scrolling content,
below the toolbar. Scrolling past the heading shows the inline navigation title.
TV has a native search field in its own card at the top of Settings. Selecting
it opens remote text entry immediately, without pushing a search page. The
settings cards fade into suggestions/results in the same scrolling column;
Reduce Motion skips the fade. Dismissing the keyboard leaves search available,
and Back from the results clears the query and restores the settings cards and
search-field focus. Result destinations use the existing retained Settings page
stack, preserving the query and selected result on return. Native sidebar
full-screen dismissal retains the source row and restores its focus only after
the cover finishes dismissing, rather than resetting focus to the search field. Profile or
authorization changes clear search along with the page stack.
TV result buttons use `SettingsFormButtonStyle` for the standard row height and
content insets inside the focus highlight, with `SettingsIconLabelStyle` keeping
titles aligned across different symbols. Result labels add no extra padding.
`SettingsSearchLanding` and
`settingsSearchAnchor` reveal the existing control without changing its value.
On mobile, the brief landing highlight covers the complete padded row, not just
its label or picker. Grouped rows own the highlight and their corner clipping;
standalone native List/Form rows use the native row background. The searched
row installs a stable, binding-driven background before reveal: native List can
retain an initially absent background during navigation even when the row's
highlight state changes. Non-target rows retain their native background. The highlight
does not intercept touches or change the setting.
The landing cue stays invisible for 0.35 seconds after reveal, then plays its
full 3.9-second animation. It opens with a quick, soft brightness lift that blends
into two broad neutral reflections over the first 1.8 seconds. Dark appearances
use a stronger arrival, surface reflection and fine edge so the cue is visibly
brighter even without HDR display headroom; light appearances retain their
existing contrast. The brightness
lift decays throughout their movement rather than ending as a separate flash. Each reflection
drifts and changes strength independently, lighting the surface
and fine portions of its edge rather than drawing a continuously illuminated rim.
The light fields scale with the row, including wide tablet rows, and start at a
varied phase on each landing; nothing picks new random values between frames.
A shared envelope preserves the initial 2.1 seconds, then fades the entire cue out
over 1.8 seconds with a smooth, flat-ended curve. The full lifetime, including
the invisible pause, is 4.25 seconds. Its inset drawing stays within
the row's corner shape, and its 30-fps timeline stops when the cue ends.
Reduce Motion, reduced transparency/effects, and inactive scenes use a steady
outline after the same delay instead; TV continues to use native focus without this mobile effect.
On iOS/iPadOS 26 and later, animated dark-theme reflections use HDR emission at 2.25 times
SDR white in linear light. The existing alpha field masks that emission without
clipping it through the SDR Canvas. SwiftUI manages available display headroom
and tone mapping; this does not change the screen-brightness setting or guarantee a measured
125% display-output increase. Light themes, reduced effects and earlier OS versions
retain their standard-range appearance.
Grouped ownership is set before resolving SwiftUI subviews, so ScrollView rows
do not also paint a smaller control highlight. Nested anchors preserve a child's
active highlight, and nested row owners consume it without lighting up their parents.
Native lazy List cells and sections register their contained targets with
`settingsSearchGroup`; the selected control is then revealed within that container.
Ungrouped native Form rows bootstrap directly through their target ID, so a
subtitle control below the viewport can mount before its native reveal runs.
TV search anchors belong to visible menu triggers, not their unopened options.
Hero source groups register both their toggle and dependent targets, so offscreen
Collections and other sources can be created before their landing cue starts.
Every indexed entry needs an available route and a matching control anchor.
On TV, Hero and Row style have separate search destinations. Showcase sizing
and inline ratings open Row style; when Classic hides those controls, search
focuses the Showcase choice without changing it. Hidden Hero controls similarly
lead to its On preview. The standalone Discovery row leads to Hero Off when
the featured Hero is active, then to the row's enable switch when necessary.
Search labels distinguish localized app copy from verbatim provider names;
indexing resolves resources for the current locale without translating brands.
Disabled prerequisite controls can register dependent targets with `fallbackFor`;
do not register the same target on a still-mounted disabled child.
TV controls with their own focus binding pass `focusAction` to use that owner.
Search waits for native layout before requesting focus, including native menus
whose focusable view is not ready when the initial SwiftUI task begins.

Run `tools/check-settings-search.sh` when changing Settings. Its SwiftSyntax
inventory independently discovers controls in Settings/Preferences files and
reachable components, including custom input call sites and nested menus.
The checked-in `tools/settings-search-coverage.json` records individually reviewed
navigation, credential, contextual-content and preview exclusions. Exclusions
have exact control keys/counts; reusable renderer and presentation boundaries
also retain their control structure. A new control, arbitrary uncatalogued
anchor, missing destination anchor, stale exclusion or changed boundary fails.
Review a failure rather than accepting the current inventory as a new baseline.
When extracting connection-setup subviews, keep their files traversable and
update only the reviewed control keys and counts, not broad component exemptions.
When a containing input row or stack owns the search anchor, record the exact
inner control with `covered_by` pointing to that indexed destination; do not
give every child of an anchored container implicit coverage. Repository-backed
regressions keep refactored editors discoverable and reject removed row anchors.
Runtime navigation, provider access, lazy reveal and native focus still require
behavioral tests; static coverage is not proof that a screen works.

Searching for Hero, a Home banner, carousel, or spotlight opens the full Home
Hero page at **Show hero**, ahead of the incidental movie/show Background match.
This remains available when Hero is off and does not enable it automatically.
On TV with Showcase selected, search instead focuses the Hero layout choice;
changing layout still requires an explicit selection.

Mobile customization menus use `SettingsControlMenu`. Tapping anywhere in the
selection row opens the native menu from its value while the title stays in place.
Artwork by view, label customization, and Hero subpages also use the shared
mobile `SettingsPageList` surface and `SettingsSectionGroup` rows. They inherit
the same page margins, headers, separators, corner radius, theme/gradient
background, and toolbar treatment as other Settings destinations, rather than
adding native inset-grouped styling or an opaque background. Lazy grouped
artwork and label rows register their contained search targets.

Playback > **Ask to resume or start over** is per-profile and off by default, including
for existing profiles. TV and mobile resume partially watched movies and episodes
directly unless it is enabled. Enabled profiles get the shared native Resume /
Start Over dialog before user-initiated playback; explicit restart and
automatic episode advancement do not gain a confirmation. Rewind on resume
remains independent. The preference travels with the existing playback settings.

On tvOS, Everyone > Profiles keeps **Automatically Sign In** in its own
`SettingsControlGroup` above the profile list, using the shared native switch.
This is a device-wide choice, not a setting belonging to the profile being edited.
Return timing is automatic, with no separate preference or saved override.
The profile list is a separate
`SettingsControlGroup` using `SettingsRowLabel` and contained native focus.
The page omits the introductory paragraph and redundant sign-in description.
The return defaults, PIN boundaries, and playback
exemptions are documented in `FeatureProfiles/README.md`. Mobile is unchanged.

**Appearance** owns global visual styling: theme, cards, artwork, display size,
and Circadian Mode. **Ratings & spoilers** contains shared visibility preferences on every platform:
where review scores appear (**Show on Home** and **Show on details**), the shared
**Rating sources** list, Spoiler Protection and the profile-wide **Show content
ratings** switch, on by default.
Spoiler controls appear inline below content ratings on both platforms, without
another subpage.
Its label includes small, noninteractive PG-13 and R examples using the actual
classification badge style; the examples stay visible when the switch is off.
The label adapts to narrow widths and accessibility text sizes. This controls
Home/detail badges, featured-card metadata, title-information classifications,
and exported Top Shelf classifications, not review scores or parental restrictions.
On tvOS, the example lettering and outlines follow the native row's focus
foreground so they remain visible on its inverted focused surface.

Home, Libraries, and Movie & show details expose the same card-label choices as
Appearance → Cards → Customize by view. These are additional controls over the
existing profile-scoped `CardCaptionSettings`, not independent preferences.
Home exposes Home rows and Continue Watching; Libraries exposes Recommended,
Browse, collections, playlists, and the shared Continue Watching choice.
Movie & show details exposes episodes, related titles, and extras. Central presets still
replace all overrides; contextual edits preserve other views. Screen-specific
sizing stays with its screen, while overall display size stays in Appearance.

On iPhone, iPad and Mac, Movie & show details saves **Season picker** separately
for each profile on each device. The choices are scrolling **Tabs** (default),
**Menu**, or **Adaptive** based on the actual width of the season names.
**Menu** shows a plain heading when there is only one choice.
Changing presentation does not change the selected season or resume target.
Apple TV keeps its focus-driven season bar.

Collection-cover layout is a presentation setting, not a browse filter.
Libraries lists collection directories alongside video libraries and
owns each library's Auto/Posters/Landscape choice. Collection-only directories
do not request or display a Recommended-page editor. Home and Recommended rows
retain their separate cover-layout choices in their settings editors.

Live TV settings exposes TV sources and the automatic Plozz channels switch on
the root page. Sources have a regular Add source header action and reuse the
shared fading scroll container above four entries. Guide/browsing preferences
remain owned here; the shell composes them with the retained source/library
runtime through `LiveTVSettingsSources`, without a FeatureSettings/FeatureLiveTV
dependency cycle. Source authorization does not gate ordinary view preferences.
See [Live TV settings](../../docs/live-tv-prototype.md) for navigation and overflow behavior.

Server sign-ins offer **Sign In Again** without removing the saved account.
Plex, Jellyfin, Emby, and Silo share the same guarded recovery contract; IPTV
uses **Edit connection**. Failed library authentication routes to that exact
account rather than the add-another-user flow. A network failure remains Retry,
and Connection addresses stays available for managed servers that moved.

Diagnostic reporting requires an explicit device-wide choice on every build
channel. `CrashReportingConsentView` appears before first-time setup or normal
startup when the build has a reporting endpoint and the current consent version
has not been answered. Existing users, including prior opt-ins and opt-outs, are
asked once after this migration; reporting stays off until they choose to share.
Either choice continues setup and survives relaunch and profile switching.
Help & Diagnostics can change it later. Consent is not synced or transferred.
The prompt and its primary Share Diagnostics and secondary Don't Share actions
use the shared Settings card. On iPhone and iPad the two centered page actions
stack and fill the width inside the standard card insets. Apple TV retains its
adaptive arrangement, 48-point insets, and native focus sizing.
Like other first-use prompts, it supplies the palette's neutral accent to native
controls rather than inheriting the system-blue tint.
The mobile GitHub link and circular Info button use the shared regular inline
action, matching face heights and retaining a 44-point minimum tap target.
Info sits 12 points inside the card's top-trailing corner, independently of its
content insets. It opens the shared sheet with detailed disclosures, the
optional-sharing explanation and the Privacy Policy link; opening or dismissing
it does not choose consent. The footer contains only the GitHub repo link, which
opens the repository on mobile or a scannable QR sheet on Apple TV; opening it
does not grant consent.

Settings and the consent screen also expose **Privacy Policy**, opening the
public policy on mobile or its URL and QR code on Apple TV. `SettingsCopy` keeps
automatic and manual diagnostic disclosures consistent across platforms.
Automatic reports describe technical errors, app/device information, screen
categories and performance diagnostics, not a blanket anonymity guarantee.
Manual uploads disclose additional playback/connection records and the user's
required message, which is sent as written apart from surrounding whitespace.
Send shows an inline spinner until the reporting endpoint acknowledges both
the technical envelope and linked feedback by their full IDs. Only then does
the form say **Sent** and clear the message. An unconfirmed or partial send
keeps the draft for retry after a bounded wait; the SDK retains its normal
offline delivery behavior. Ingestion acknowledgment does not guarantee indexing.
Search `report.reference` for the five-character code; it is not a unique ID.
On mobile, Copy sits beside the code. A separate action opens a public GitHub
bug report draft containing only the code. Apple TV displays it for transcription.
Privacy-policy content is maintained on the website.
Manual attachments are constructed from typed activity categories/severity,
bounded technical operation timings, and structured playback/source journals.
Library browsing, recommendations and Continue Watching failures retain their
typed section, HTTP/decode route, coding-field path and paging evidence in a
bounded in-memory journal; arbitrary error descriptions are never attached.
Raw recent-activity messages and free-form persistent playback traces stay local:
they can contain server addresses, account identifiers, titles or search text.
Journal identifiers are replaced with report-local aliases and record times are
relative ages, preserving relationships and timing without exporting persistent
identity hashes or session UUIDs. Activity copy/share and prefilled issue links
use the same filtered activity projection. Filtering cannot make the user's
message anonymous or hide connection metadata from the receiving service.

On tvOS, Video buffer and Live TV buffer use the shared `SettingsMenuRow`: one
compact row showing the current value, with choices in the native menu and help
text below. Opening, focusing, or cancelling the menu does not save a choice;
Select does. Mobile retains its native pickers. These remain independent,
device-local preferences with Automatic as the default.

Playback's **Prefer lossless audio** toggle uses one short helper:
**Only applies when audio needs conversion. Turn off for surround sound over regular HDMI ARC.**
It defaults on for new and upgrading devices and is shared by Plozz
profiles on that device, not synced to other audio setups. Off selects the
ordinary compatibility-surround bridge. Height-channel conversion is disabled.

On Apple TV, **HDMI audio passthrough** uses the same Experimental badge as
tracker sync. This device-local choice defaults to **Off**. A short hint under
the speaker diagram follows the focused format, Test button or speaker test.
Match the soundtrack:
Dolby Digital Plus (E-AC-3) and Dolby TrueHD can carry Dolby Atmos; DTS-HD can
carry DTS:X. All switches are independent. With both DTS options on, Plozz
prefers DTS-HD for compatible tracks and can fall back to the DTS core.
The DTS-HD switch and its Test button both present Standard and High bitrate
together. Testing either mode leaves the saved choice alone until confirmation.
Turning DTS-HD off clears the high-bitrate choice. With DTS-HD enabled, detected
DTS:X tracks decode when eight-channel transport is unavailable.
Standard DTS-HD tests 5.1. The high-bitrate test uses a 7.1 DTS-HD MA track
with separate rear right and rear left cues and requires eight-channel transport.
The 5.1 samples test the formats, not Atmos or DTS:X. Check
the receiver's input signal, not its listening mode, as well as the sound.
Select a format to toggle it, or press Right to reach **Test** even when the format
is off. Play/Pause also opens its test. Confirming **Enable** saves the format
and offers a test. **Not now** or Back leaves the saved choice intact.
Only **Start test** pauses Music and stops theme audio. Music keeps its queue
and stays paused until you resume it. The setting applies to the next on-demand
playback. In **Speaker tests**, **Surround speakers** plays a 7.1 LPCM track
through normal Apple TV audio, even with all formats off. Listen for each cue
at the highlighted speaker. The system may combine channels, and hearing the
track does not confirm passthrough. **Height speakers** requests DTS-HD MA passthrough for
a discrete 5.1.4 track. Neither changes the saved formats or decoded fallback.
The preview and full-screen test inherit the app theme. The dome shows the
source layout, with a separate upper ring only for height tracks. The speaker
positions stay fixed as the gradient flows through the glass and halos,
including when all speakers play together. Each channel's accents light its
orb and send ribbons in both directions along its ring. Silence leaves
neutral glass. Reduce Motion keeps the channel cues without moving ribbons
or reflections.
The controls stay editable on all outputs. Passthrough requires HDMI as the only audio output.
In Apple TV Settings → Video and Audio, turn off Enhance Dialogue and Reduce Loud Sounds.
Under Audio Format, turn off Continuous Audio Connection and turn on Dolby Atmos if available.
**Troubleshooting** explains how to check the receiver's input. If passthrough
can't start, Plozz doesn't play a decoded substitute. **Try again** returns to
the start prompt without changing any switches or starting audio.
Returning to HDMI alone lets a reloadable title retry the selected format.
See [receiver requirements and limitations](../../docs/playback-engines.md#experimental-hdmi-audio-passthrough).

Title navigation uses native page opening and closing. The former
**Zoom when opening titles** setting is removed, and saved values are ignored.
The hero's staged content reveal remains, without waiting for backdrop artwork,
and still respects Reduce Motion.

Home hero, Showcase (TV), Recommended Page (TV), and Movie & show details have independent
profile-scoped **Logo size** controls. Thirteen stops span 0.5x to 1.5x, with finer
adjustments around the unchanged 1x default, marked at the center. Previously
saved intermediate sizes keep their exact scale until adjusted.
These areas also have independent **Text size** controls:
eleven stops with a centered default. Apple TV spans 0.75x to 1.5x (24pt
descriptions by default, 18–36pt overall); mobile retains 0.75x to 1.25x.
They scale title fallbacks, metadata, descriptions, and the corresponding badge
icons, padding, and borders together, not actions, cards, or menus.
On Apple TV, Detail text sizing also controls episode titles and synopses beneath
the artwork. Detail hero descriptions are capped at four lines; Home may gain
one line when enlarged. Mobile retains its existing line limits, with
scrim coverage extended upward to suit the enlarged content. Showcase and
Recommended retain their available space: if needed, logo and text fit down
together while preserving their requested proportions and saved preferences.
TV reuses the shared Settings stepper's remote/focus behavior in two single-line
rows, with short stepped tracks and a larger center tick marking the default.
Labels, ticks, and adjustment glyphs share a vertical center; there is no Default
caption or Reset button. VoiceOver still announces the default value.
Long labels can wrap rather than shrink. Home and Showcase update their existing
layout-choice previews live instead of adding a second preview to the control.
Recommended retains its 320-point-wide preview. Movie & show details uses a 400-by-300
preview showing the hero, right-side credits, and episode captions scaling
together. Both retain the shared group inset and inner corner radius.
The complete preview-and-controls group is one native tvOS focus section, so
vertical navigation reaches the size controls even from the preview's side.
Artwork shares the layout picker's backdrop: Showcase fades in from the right,
while Home and detail previews use edge-to-edge artwork.
On iPhone and iPad, the Hero preview stacks above the native size sliders.
Its top and side insets match the space below the last slider, with concentric
card and artwork corners. The wordmark, details, and actions share the center
on compact screens and the leading edge on regular-width screens.
No artwork lookup is needed for these fictional previews.

**Rating sources** selects individual header scores for Movies, TV Shows and Anime.
Home (including Showcase) and detail headers share one profile selection, order and limit,
stored with the detail settings; `HeroSettingsModel.ratingSources` edits it and
`effectiveSettings` applies it. Each surface keeps its own **Show ratings** and age
guidance switches.
**Maximum ratings shown** defaults to five. Choose 1–10 or **Unlimited**.
Movies and TV Shows prioritize Rotten Tomatoes critics and audience, IMDb,
Letterboxd, Metacritic and TMDB, in that order. TMDB fits when any of the
first five is missing. Anime starts with AniList, MyAnimeList, IMDb and TMDB.
If a title has none of its category's preferred scores, an uncustomized
selection shows other applicable scores, starting with Community and Critics.
Explicit selections never backfill. Earlier defaults adopt the new priority;
saved overrides, custom orders and empty selections carry forward.
Connected MDBList scores appear with other detail scores, not in poster menus.
Choose **Order** on mobile, **Rating order** on TV or the arrows on Mac. Named
services have separate switches and positions. Priority determines which scores
fit after merging sources. Servers that specify an order keep it for those scores.
The full Ratings section has no limit.
Spoiler protection and age guidance are independent.

Opening the picker samples recent titles from active sources, not the full catalog.
**Available** includes scores found in the sample or available through online lookups.
**Unavailable** starts collapsed. On Apple TV, its header always shows the
enabled sources with their scores, so expanding only reveals the switches.
On iPhone and iPad, the collapsed header shows only enabled missing sources,
fitting beside the title before wrapping below it.
Expanding moves the enabled icons into the preview below the title, and each
score slides out from behind its icon as the icon settles. On collapse, the
scores tuck away before the icons travel back. Expanding still exposes all
the switches, including those turned off.
The server or tracker requirement and switches follow the preview.
Reduce Motion switches states immediately. Settings search opens
the row for a missing source. Each section previews its own enabled sources
up to the shared limit for the chosen category.
Only partial coverage without an online fallback shows a count, based on distinct
servers with sampled titles in that category rather than logins or titles.
Unseen sources stay selectable because missing metadata doesn't prove lack of support.

Movie & show details theme music uses the shared `ThemeMusicVolumeControl` on TV and mobile:
0–100%, with native touch sliders and the shared remote-adjustable Settings stepper.
TV shows the current percentage instead of notches, so each 1% Left/Right press
has visible numeric feedback. This control opts into the shared fast hold-repeat:
the unchanged 0.45-second initial delay, then one percentage point every 0.03 seconds
instead of the standard 0.08 seconds. Other controls retain their existing speed.
Mobile shows the title and percentage above a full-width native slider with
1% precision. Play preview uses its own Settings action row. Saved values are not changed
merely by opening the control.
New/reset preferences start at 25%; existing saved volumes are not raised.
There is no explanatory paragraph under the preview action; playback errors
remain visible when they occur.
The player uses the selected gain directly, up to the device's full volume;
old Low/Medium/High preferences keep their exact 15/35/60% gains.
Adjusting starts a preview, with an explicit Play/Stop preview action too.
It samples up to eight recent/resume titles already admitted to the active
profile's Home content, through `MediaProvider`; without an available theme,
it loops an original locally generated instrumental sample. Errors are reported,
not presented as a successful preview. Leaving the control or app stops previews.
The Background mode owns Off. Only old string-valued silent preferences migrate
to Background Off; a new slider value of 0% remains selected and persists.
Migration does not change Home or trailer settings, with 25% ready for the next explicit opt-in.
On tvOS, the selected Background option supplies its own explanation rather than
repeating it in a section footer.

On tvOS, profile Appearance, Profile Lock setup, and Parental PIN setup use the
workspace's full-width destination layout, like subtitle styling. Their
two-column content must not be squeezed into the ordinary centered Settings
column. The stack retains the narrower parent page and its focus on return.

On tvOS, **Everyone → Top Shelf** reuses the native left/right `SettingsStepper`
for Continue Watching and Recently Added counts (4 by default, 1–20 each).
`TopShelfSettingsModel` stores preferences in the current Apple TV user's
standard defaults, shared by that user's Plozz profiles and excluded from profile transfer and sync. Household settings require an
adult profile; changing these counts never broadens the shelf's content access.
The **Show Top Shelf** label explains that the Home Screen typically shows
the shelf for the most recently used Plozz profile after an Apple TV profile switch.
See the [on-device findings](../TopShelfKit/README.md#apple-tv-profile-switching).
The default-on switch clears published media when disabled and
hides the count controls while retaining both counts for re-enabling.
The category uses a monochrome Home Screen icon with the shelf highlighted.
Posters / Full Screen reuse the shared `PreviewCard` focus and selection style
with schematic Home Screen previews. A slightly larger solid-white tile marks
the focused app, without an icon. Posters stays the default; full-screen explains
tvOS's swipe-up expansion and retains the same two item limits.

Playback > Advanced retains the device-wide external-player choice on TV,
iPhone and iPad. The experimental Dolby Vision FEL control is removed, and the
engine's dual-layer reconstruction component is disabled. Old saved or transferred
FEL preferences are ignored; normal Dolby Vision playback remains unchanged.
See [playback engines](../../docs/playback-engines.md#dolby-vision-fel) for eligibility
and output limits.

The former height-channel switch and **Rendering layout** picker are also removed,
including their Settings search results. Legacy profile flags and device layout
values cannot enable conversion.

**Remember audio per series** matches a manual pick against each episode's
language, commentary or audio-description role, track name, channel count and
codec. Stream numbers never carry between files. An untagged track needs a
distinguishable match; otherwise playback uses the usual audio defaults.
**Preferred audio language** keeps generic French, Spanish, Portuguese and
Chinese, alongside common regional dubs and explicitly identified Mandarin and
Cantonese. It does not change the app language or subtitle preference.

On TV, related control groups can share one section heading through
`SettingsConnectedControlGroups`: an 8pt gap and tighter 8pt facing corners keep
them connected, while the section's outer corners retain the standard radius.
Audio language controls share the first group; Prefer lossless audio occupies
the second, retaining its device-local preference and helper.
Autoplay switches share a group, separate from the Up Next card and its
conditional **Show at least** timing control. Credits normally trigger the card;
the selected time before the end is the latest it can appear when a successor is known.
These use the existing surfaces and native controls,
without an enclosing card or changing the independent settings.

**Skip intros, credits & more** uses one profile-scoped master switch on the
Playback page on both platforms. Enabling it reveals **Customize**, which opens
**Intros, credits & more**. Its first control, **Default behavior**, applies to
every marker and content type without an exception: Show skip button, Skip
instantly, or Skip after. Existing Off defaults remain visible until changed.
Each marker page always shows Movies, TV Shows, and Anime. Inherited choices show
the effective behavior with **(default)** in the picker value, without a helper
line. The native menu offers **Use default** to follow the shared behavior and timing.
It lists Use default, Show skip button, Skip instantly, and Skip after together,
then **Off** below a native divider on both platforms. Off uses normal styling.
An explicit Off, Show skip button, Skip instantly, or Skip after choice overrides
only that marker/content pair. There is no separate opt-in for exceptions.
Turning skipping off hides the link without clearing any saved choices.
Only an explicit **Skip after** choice reveals a timer, from 1 through 30 seconds
in one-second steps. Instant skipping is a direct choice, not a zero-second timer.
The default delayed skip remains five seconds. Movies, TV Shows, and Anime can
be enabled independently, using the existing audio/subtitle content classifier.
Disabling a category disables its controls on every marker page with a short
explanation, preserving all of its choices. It suppresses skip prompts and
automatic skips, not the independent Up Next or autoplay preferences.
Advanced per-marker choices retain
independent Off/manual/automatic behavior and timing. Existing saved modes,
including mixed immediate/delayed marker overrides, remain explicit exceptions.
Choosing **Use default** removes only the selected content rule; legacy per-marker
exceptions are preserved for the other categories. Changing the shared default
never overwrites exceptions, even if an exception currently matches the default.
Movies and episodes classified
as anime use the anime rules on either server provider. The new rules remain
profile-scoped and travel through settings transfer. Community-marker attribution
and identifier sharing appear as a short caption attached to its switch, without
a separate section footer.

Height-channel conversion is disabled in both the adapter and the engine's
package traits. Older `trueHDAtmosEnabled` values are ignored when decoding
profile preferences and omitted on the next save; other preferences and profile
transfers remain intact. Ordinary surround audio and directly compatible native
spatial audio remain available. Plozz does not override the OS's Spatial Audio
or head-tracking preferences. Track metadata, diagnostics and legal notices
retain accurate format and dependency names.
See [spatial audio](../../docs/playback-engines.md#spatial-audio) for limitations.

Playback > Advanced > External player is a device-only, default-off preference
shared by all profiles on that device. It stays inside Playback rather than
adding an Everyone category. A separate "[player] limitations" section lists only
sources that stay in Plozz and missing watch-progress return, not general playback
capabilities. It is not a footer inside the picker and is hidden for built-in playback.
On tvOS, focusing a player previews its support without changing the saved
default; only activating the row changes the selection. With focus outside the
picker, the section returns to the selected player. Mobile shows the selected
player's limitations in a separate section beneath its menu.
On tvOS, VLC lists the share protocols that stay in Plozz;
Native Player and Infuse also explain WebDAV
password-character, extra-header and certificate-pin limitations and the built-in
fallback. About external playback retains credential-sharing and progress details;
custom configuration is a separate drill-in.
Choosing an installed player redirects compatible movies, episodes, server videos,
trailers and extras:
Native Player on tvOS, Infuse 8.4.7+ on both platforms, and VLC on both platforms.
The further-nested custom player editor accepts one encoded `{url}` placeholder.
Unavailable apps, failed handoff preparation, and unsupported sources use Plozz
automatically without a confirmation prompt or changing the preference.
Cancellation and profile/authorization changes abort playback, not fall back.
IPTV movies and episodes can use a provider-owned independent handoff: the
origin HTTP(S) URL is sent directly, without starting Plozz's local proxy.
Sources requiring custom HTTP headers stay in Plozz; the app-link APIs cannot
carry those headers. Explicit unknown versions are not replaced with a default.
WebDAV files can use anonymous or password-authenticated HTTP(S) delivery with
system TLS trust. Native Player, Infuse and VLC receive the configured share
username and password in an ephemeral playback URL, including matching SRT
sidecars. Passwords containing a colon or requiring URL escapes cannot use
direct links in the tested Infuse and Native Player versions; VLC handles
escaped passwords. Custom player templates never
receive share passwords. The transport
revalidates the selected file's identity and size and proves bounded range access
before handing off. Server redirects to independently readable HTTPS delivery
URLs still use isolated anonymous requests and never receive the share's
password, bearer or cookies. A delivery URL can remain on the same HTTPS server:
Plozz checks it in a separate anonymous session against the selected file's
validator and size before sending it without share credentials. A pinned DAV
connection can also resolve a separate, system-trusted HTTPS delivery server;
the pin is still enforced on the DAV connection and is never dropped on a
direct handoff to that origin.
VLC can also receive plain FTP files and matching SRTs directly, preserving the
exact absolute server path, port and selected representation. Only anonymous or
URL-unreserved ASCII password credentials are enabled; FTPS/TLS and pinned-trust
configurations never become plaintext links. See the
[FTP transport](../MediaTransportFTP/README.md#external-playback) for the verified
receiver contract. Other direct share protocols are not enabled: an installed
player's saved-share browser does not establish support for its app-link API.
When direct network-share handoff is unsupported, iOS/iPadOS 26 can instead serve the
exact selected file and matching SRTs through an app-owned loopback endpoint.
This covers WebDAV, SMB, NFS, SFTP and FTP/FTPS through their existing transport
resolvers, retaining password/key authentication, signing, host-key and certificate
policies rather than handing those policies to an external app.
It requires actual admission of a
`BGContinuedProcessingTask` before opening the player; a denied or delayed grant
keeps playback in Plozz. The system activity reports unique file bytes served,
not watched progress. Cancellation/expiration stops the endpoint, and the next
return to Plozz presents any execution-expiration error. No server setup,
duplicate library configuration, downloaded-video export or background-audio
keepalive is involved. This fallback is unavailable on tvOS and older iOS;
those platforms retain direct handoff or built-in playback. Disc folders
remain internal. Network shares cannot satisfy
conversion requests or reduced streaming-quality limits. Matching SRT sidecars
use the same player-specific authentication policy, without copying local
subtitle files to another app. Plozz keeps playback URLs in memory, not callback
receipts or logs. Temporary server-issued delivery URLs may expire; the
external player cannot renew them through Plozz.
Silo negotiates its native
original-file or HLS plan, retaining the exact version and mobile quality limits.
Native Silo URLs require account authentication on every media request. Handoff
requires the current account token and any advertised grant expiry to cover the
full video plus five minutes for startup; otherwise playback stays internal.
Unknown-duration native streams also stay internal. External sessions use
client-owned progress: only a valid player callback updates resume/watch state.
Media requests sustain the server session, with cleanup on callback or the next
play intent, including after an app restart. Live TV always stays in Plozz,
including explicit Watch actions and preview expansion. YouTube trailers keep
their existing source-opening behavior, and background trailers/music never
launch another app.

On iPhone/iPad, downloaded movies and episodes play inside Plozz. Downloads
menus do not export files to other apps, regardless of the external-player
preference. External playback remains available for supported online sources.

Apart from VLC's plain FTP route, direct external playback requires independently accessible HTTP(S) media: original
files, remote HLS, and server remux/transcode streams are eligible. Except for
the explicitly admitted network-share file endpoint above, app-local proxies,
downloaded files, share connections requiring app-owned authentication
or trust, and separate audio streams
remain internal. DASH can open in VLC; other players retain the built-in fallback.
Mobile quality limits and forced conversion are negotiated through the same
provider streaming API, not bypassed by handing
off the original. The external player applies resume to the complete rendition
timeline; the server is not also asked to trim it to that position. Links can contain
server tokens, so the settings explain that the chosen app receives them.
Jellyfin, Emby, and Plex direct-play sources remain eligible. Native Player and
Infuse receive resume positions and up to eight SRT sidecars;
VLC receives at most one sidecar and no resume/progress promise. Track selection,
skip markers, Plozz controls, and Plozz autoplay are not available after handoff.

Server conversion sessions are retained after a successful handoff and released
on a supported return or the next playback intent. A credential-free session ID
can restore cleanup after Plozz restarts, only under the original authorized
profile, account, server user and credential revision. Failed or canceled
handoffs release their prepared session. VLC/custom players do not report
completion, so cleanup waits for another playback intent or server expiry.
Returning to Plozz without a callback is not treated as completion: the other
app may still be playing in PiP.

For independently delivered server streams, Plozz does not run a background
keepalive or local relay after handoff. The
external app's media requests must sustain the server stream; servers may expire
long-paused conversions. Silo's native session can expire after 45 seconds without
media activity (subject to its startup/proxy grace); external players cannot send
its pause reports or recreate an expired session. These paths need
external-app/device verification and do not establish universal playback compatibility.

`AppRuntime.ExternalPlaybackRuntime` correlates returns with a random session,
bundle-specific callback scheme, and media-URL digest. Its device-local receipt
contains no media URLs or tokens. Only the authorized launching profile,
account, server user, and credential revision can apply returned progress through
the existing durable watch outbox. No callback means no inferred watch progress.
Callbacks expire after 24 hours; a new playback intent supersedes older returns.
VLC/custom app links do not update Plozz watch progress. Once another app has
accepted a handoff, Plozz cannot detect arbitrary playback failures inside it;
supported error callbacks show the existing error without fabricating progress.
Native Player's optional `progress` fraction must be finite and within 0...1.
When present, it determines completion and its returned position is not clamped
to a possibly missing or inaccurate catalog runtime. Without that fraction,
existing runtime-based validation/calculation remains, including for Infuse.
The fraction survives receipt restoration; malformed or duplicate values are
rejected before watch state changes.
Supported partial returns also queue their percentage to Trakt as paused
playback; completion retains the existing watched-history reporting.
`ExternalPlayerSettingsModel` owns the unnamespaced device key, excluded from
profile transfer. The active profile's old choice migrates once; later profile
switches or sync never overwrite the device selection. `PlaybackSettings` reads
the retired field only for migration and no longer encodes it.
Protocol references: [Native Player](https://docs.google.com/document/d/e/2PACX-1vRfEYlU-LdWIAvIDXuHeoSs_d1ifydou7NBAhIUGsI5F663IlejVFQZ3UOaPPd9y9DhQcwKtM3VAKxz/pub),
[Infuse](https://support.firecore.com/hc/en-us/articles/215090997-API-for-Third-Party-Apps-Services),
and [VLC's Apple URL handler](https://github.com/videolan/vlc-ios/blob/749cf8be5f3abe0a044f1680a471999d714eb9e3/Sources/Helpers/Network/URLHandler.swift).

Trackers includes WeTrakr on both platforms, using device codes on TV and
verified HTTPS PKCE on canonical mobile builds. Its connection is profile-scoped;
watch history and planning-list behavior are documented in
[WetrakrService](../WetrakrService/README.md).

## Responsibility

- **Screen customization hierarchy** follows task boundaries on TV and mobile.
  **Watching** groups Playback, Subtitles, Trailers & theme music, Live TV and
  mobile-only Downloads. **Personalization** starts with Appearance and ends with
  Language. Between them, TV offers Customize Home and Screens & Navigation;
  mobile offers Edit Home, App navigation, Movie & show details, and Ratings & spoilers.
  **Connections** groups Sources, Trackers and Seerr. Parent-controlled Sources
  remains under Parental Controls.
  On TV, **Settings → Customize Home** opens a single column. **Add row** gets
  entry focus, followed by **Shuffle rows** and the current rows. **Home settings**
  groups Hero, Row style, Card labels, Filtering, and the row preset below them.
  On mobile, Settings and Home open the same visual **Edit Home** editor.
  Home and pinned libraries use the avatar as the native menu button's
  image, not a separate view behind the menu. Home shows only Edit Home
  and Settings. A repeated tap on the avatar leaves the menu open; a new
  selection works even during the opening animation.
  The menu starts closing before the editor lays out. Only the content
  crossfades and scales; the
  toolbar replaces the scrolling controls without animating the avatar into
  Done. Row discovery and card movement start after entry, or immediately
  with Reduce Motion.
  The sliders open **Home options**, including Hero, Card labels, shuffle,
  presets and filtering. Done returns to the entry point.
  Editing remains available for one row so it can be removed; movement does not.
  Presets and reordering never change page appearance. Showcase's fixed Discovery
  row links back to Row style rather than pretending to be reorderable.
  Shared Continue Watching settings remain accessible when its Home row is hidden.
  Home → Filtering groups two independent switches under **Hide watched content**:
  **Recently Added** (off by default) and **Hero & discovery** (on by default).
  Filtering stays available when the hero is off. These controls are moved, not
  duplicated in the row or hero editors, and retain their existing profile-scoped stores.
  Recently Added applies to combined, library, and server Recently Added rows,
  not Continue Watching, Next Up, Watchlist, collections, or the hero.
  Movie & show details keeps hero controls together and places its label editor under Cards.
  These destinations preserve the existing profile-scoped stores. See CoreUI's
  row-geometry guidance; the deprecated text-height focus strip must not return.
- **Customize labels** uses one shared, page-organized visual editor from
  Appearance's Cards page and the scoped Home, Libraries, and Detail Page links.
  Home and Recommended each show Default (On/Off/Mixed), followed by an Overrides
  section containing Continue Watching (Use default/On/Off). The short footer names
  the other page sharing that override; Use default inherits each page's own choice.
  Single-control pages retain Card labels without Default or Overrides headings.
  Detail Page keeps independent Episodes, Related titles, and Extras controls;
  Search, Watchlist, and People are also available from the full editor. Scoped
  single-page editors omit the Page selector. All entry points edit the same
  profile-scoped caption settings; navigation and preview focus never change
  saved values. Previews highlight the affected captions, not a duplicate table
  describing whether each label is on or off.
  The scoped Home destination is titled Card labels and places its live preview
  immediately below the controls and shared-scope note. Other editors retain their
  pinned contextual help. TV Page opens a native checked selection menu rather than cycling through
  pages. TV diagrams use fewer sample cards and larger row headings for viewing
  at a distance. Mixed has a visible, platform-specific explanation; Home and
  Recommended explicitly distinguish per-page inheritance from their shared
  Continue Watching On/Off override.
- **Libraries customization** on mobile separates profile-wide **Library tabs**
  and their label settings in **App navigation** from each library's collection
  covers and Recommended rows. Open **Edit library** from Sources, a library's
  toolbar or its name in App navigation. Sources includes unpinned libraries.
  On TV, Library Navigation comes first in Screens & Navigation → Libraries,
  including the first Down move from Back.
  Page appearance follows it, containing Recommended Page sizing on TV and the
  separate label editor for all library tabs. Recommended rows lists libraries
  and opens each library's Recommended Page Rows editor.
  The TV logo control reuses `HeroLogoSizeControl` with one Showcase preview.
  Customize labels is the attached lower group beneath those controls, using
  `SettingsConnectedControlGroups` rather than a prominent list of overrides.
  Its editor selects a page: Recommended, Browse, Collections, or Playlists.
  Recommended has Default and a separate Continue Watching override; the other
  pages each have one Card labels control. TV focus and mobile value changes
  highlight the affected captions on that page, without a duplicate status table.
- **App navigation** on TV automatically includes enabled, discovered library shortcuts.
  Top Bar scrolls horizontally without an item cap, beside a fixed profile
  button. Settings opens from the profile picker instead. Both sidebars retain
  all items and Settings.
  Manual hides and ordering stay
  profile-scoped. Refreshing Libraries also updates the main navigation inventory;
  unchanged results must not invalidate the navigation chrome during Settings entry.
  On mobile, **Add tab** searches hidden destinations by name or source and can
  add several at once. Drag across the More divider to move between direct
  and overflow tabs. The divider is not a separate ordering or visibility setting.
  VoiceOver retains the equivalent state description.
  Use default retains the existing inheritance; On/Off remains
  one shared override, explicitly noted as also affecting Home.
  Recommended highlights Continue Watching only while it
  follows the page. Collection/playlist covers are distinct from titles inside,
  which retain Browse's labels. No stored defaults or profile scopes change.
  Library tabs share an arrangement across the profile; each library separately
  owns its Recommended row arrangement. Both editors use `LiftableReorderList`,
  its Hidden divider, native focus/drag behavior, and scoped reset actions.
  Navigation library rows use the shared content-kind glyph, with the provider
  mark and server name below the library name rather than beside the drag handle.
  Hold any navigation item and choose Rename to change its profile-specific
  navigation label and destination heading. Empty names restore localized defaults;
  names survive arrangement resets and offline libraries without changing route,
  provider, or library identity. Watchlist shares its name with the Home row,
  so either editor updates the row, navigation label, and page together.
  `LibraryPresentationLoading` connects the settings UI to the existing browse
  and discovery pipeline through AppRuntime, without a feature-to-feature
  dependency. Identity changes cancel pending discovery and replace row editors.
  These choices never disable a library or alter its Home rows.
- **Libraries** owns profile-wide library availability. Mobile Home customization
  does not duplicate its Enabled controls: the Home editor manages section presentation,
  and Hero source selection uses the enabled library inventory. Discovering
  libraries for those controls must not restore a separate management list.
- **Home rows** share one arrangement model across TV, iPhone and iPad.
  Rows share the custom editor's **Name**, **Layout**, and applicable landscape **Logo**
  controls. **Default** restores a built-in row's native cards; Continue Watching
  keeps its dedicated artwork and playback controls. Creating and editing a custom
  row use the same full form, including content sources, sorting, and filtering.
  Saving applies a profile-specific heading,
  and clearing it restores the original heading. Names survive hiding, reordering,
  preset changes, and temporary source unavailability without renaming server content.
  Home and its row-browse pages use these headings. Watchlist also uses its shared
  name on its navigation item and dedicated page; other row names remain separate
  from navigation naming.
  Collection rows retain their existing name editor.
  On iPhone and iPad, long-press a Home row's combined title/chevron target and
  choose **Edit** to open that same row editor directly. Ordinary taps still browse;
  rows without a browse action also expose Edit. The shortcut is scoped to the
  active profile and is available through VoiceOver actions.
  On iPhone and iPad, ordinary row names, collection-row drafts, and navigation
  names share a native confirmation-toolbar checkmark instead of an in-content
  Save changes button. It enables for valid changes (or a new collection row),
  shows progress while saving, and returns to the previous page after success.
  Keyboard Done uses the same save path. Failures retain the draft and show an
  alert; leaving cancels pending work. Immediate appearance/behavior preferences
  remain immediate.
  On TV, ordinary row names, existing collection names, and navigation names save
  when native text editing ends, whether through Done or keyboard Back. Back
  closes the keyboard without also leaving the editor. There is no second Save
  action. A secondary checkmark and **Saved** appear below the field only
  after a changed name saves; the status remains until editing starts again.
  It adds no remote focus stop and announces success to VoiceOver.
  A failed name save retains the draft and shows **Couldn't save** with Retry.
  The shared name input observes its own native text-field editing lifecycle:
  remote focus can stay on the input after the keyboard closes, and Back does
  not submit the field. The observer never reacts to another input's editing.
  Existing collection layout, logo, and content choices apply on selection and
  preserve the saved name independently; failures expose Retry. New collection
  rows remain drafts until the explicit **Add to Home** action on both platforms.
  Remove from Home is a separate, full-width destructive action group below the
  row's editing controls, shared by ordinary and collection rows.
  Onboarding keeps the shared large native page actions; editor toolbar actions
  and destructive form rows retain their native sizing.
  Source-specific rows and their settings
  use the shared provider brand mark, including the transport badge for shares.
  In the editor, Add row, and reorder rows, the mark sits beside the
  library/server name on the second line rather than before the section title;
  generic row glyphs appear only during reordering.
  The preset selector uses up/down chevrons beside its current value to expose
  the native menu; mobile uses a secondary heading
  with a trailing native menu capsule and a divider, not another section card.
  It scrolls with the content and stacks at large text sizes when needed.
  In Settings, **Add row** sits above the editable rows. On iPhone and iPad,
  **Edit Home** puts **Add row** in the leading toolbar menu. Choose **Custom row**
  or **Existing row** to open the corresponding picker directly. A hidden Hero
  can also be restored here. The picker closes after adding the row.
  Hero and Row style remain separate Home settings.
  Mobile uses the shared page inset without extra gutters. Both row pickers use
  the Search page's field and the standard Settings action spacing for rows
  with library or server subtitles.
  **Upcoming** includes movies, series premieres, season premieres, and other
  episodes by default. Each Upcoming row has its own **Include** choices.
  In **Add row → Custom row**, selecting only **Upcoming** creates a
  release row with its own name, layout, and filters. Its preview uses the Home release
  rail at Home's mobile width, without a second Settings inset. Adding other sources
  uses the normal mixed-content editor instead. Hiding or reordering an Upcoming
  row doesn't affect another copy or the full calendar.
  **Existing row** previews rows not already shown and opens a searchable list.
  It is omitted when there are none. Discovery failures show source errors and
  Retry. **Custom row** opens a source picker first. One choice opens the editor
  immediately, with its name as the default. **Sources** reopens the picker to
  combine collections, video playlists, video libraries, recommendation feeds,
  Watchlist, Continue Watching, Recently Added, and [MDBList](../MDBListService)
  lists. Paste a public list link without connecting an account. Search, My Lists
  and Liked Lists require a connection. MDBList defaults to **All titles** where discovery
  is allowed; **In my libraries** limits the row to verified matches.
  Multiple sources can instead **Rotate daily**;
  previewing another source never changes the rotation or the stored order.
  **Shuffle rows** changes the order daily, independently of source rotation.
  Pinned rows retain their positions, and switching shuffle off restores manual
  order. On mobile, **Home options** exposes the row preset, shuffle, Hero visibility and both
  hide-watched switches directly. **Pinned rows** appears when shuffle is on.
  Selection order determines the interleave; duplicate titles retain their
  existing cross-source identity and playback references. Unavailable saved
  sources remain visible and removable. An existing row cannot lose its last
  source; a new empty draft cannot be saved.
  The picker uses standard grouped Settings choice rows. A separate compact
  **Selected** count opens a review of nested sources and their library/server
  context, with explicit remove buttons. Collection and
  playlist drill-ins do not repeat that summary. Done returns one level without
  saving a new row: mobile retains the editor's toolbar save, TV existing rows
  autosave, and TV new rows still require Add to Home.
  Leaving a changed new row on TV, using either the header Back button or the
  remote, asks whether to Add to Home, Discard, or Keep Editing. Add to Home
  remains unavailable without valid content, and a failed save keeps the editor
  open with its error. Untouched or fully reverted drafts leave without prompting;
  navigating into Sources does not count as leaving the editor.
  Container selections project the original sources binding through a writable
  key path, so checkmarks update immediately in retained TV destinations without
  a separate selection cache.
  The editor separates Content from Layout (see [Home terminology](../../CONTEXT.md)).
  Sources, a single-line **Name** input, **Sort**, **Filter**, and **Layout** share one Settings group.
  A single source uses a leading-aligned subtitle below **Sources**. Multiple
  sources keep the selection count. Custom layouts use the same preview cards
  as Appearance, each showing one item from the current preview at its Home
  proportions. Returning from Sources with the same authorized selection keeps
  the loaded preview. A local illustration fills in for unavailable art. Built-in rows retain
  the **Default** layout option. Mobile menus match the other editor rows' 44-point minimum
  content height before group insets, without changing unrelated Settings menus.
  Choose Posters, Landscape or Featured presentation, with **Logo** below Layout
  for landscape rows. Apple TV Showcase offers Posters and Landscape. It previews
  a synced Featured row as Posters without rewriting its Classic or mobile layout.
  Once content is selected, a live real-title preview appears
  below the controls without another enclosing card, with eight additional points
  separating it from the controls. Empty drafts omit the preview.
  The preview uses Home's actual heading, rail spacing, viewport-fitted card
  widths, captions, artwork preferences and spoiler protection through
  CoreUI's `HomeRowPreviewView`. Featured sizing and focus also share Home's
  presentation owner. On TV, the preview aligns with the settings group and
  sizes cards against the containing page stack's full content viewport, not
  the narrower editor column. The horizontal scroll viewport extends to both
  screen edges; its initial content margin keeps the first card aligned with
  the settings group while scrolled cards remain visible outside that column.
  Sizing preserves Home's navigation gutter and poster trailing-safe-area
  behavior without carrying the navigation gutter or fade into the preview.
  Mobile removes the surrounding gutter only for the rail, avoiding a second inset.
  Preview cards cannot navigate,
  play, or mutate titles; TV focus and scrolling remain usable.
  Sort defaults to Source order, preserving playlist sequence. The saved sort,
  direction and media/watch-status filters also apply to Home and the initial
  opened grid. Query changes cancel stale preview work and reuse complete
  membership within the same scoped editor session. Large sources take longer
  with an explicit query because ordering/filtering must cover the whole source,
  not just the first preview page. Errors remain visible with Retry.
  Settings presentation must forward the active Home snapshot provider for
  Continue Watching and Watchlist previews, including the mobile Settings sheet.
  Pausing Home refresh behind mobile Settings does not revoke read access to
  the authorized, current-profile snapshot; profile/account changes, revoked
  authorization and mismatched visibility still reject reads.
  Small recommendation pages reuse the traversal's pinned items. Prefix-based
  continuation requests include enough items to validate every pinned anchor,
  even when an individual source's share of a combined page is smaller.
  A failing source retains the other sources' preview titles and an explicit
  retry. Diagnostic submissions record failed preview feed kinds, provider,
  paging bounds, snapshot availability and safe HTTP route/status evidence in
  the bounded library journal, never source titles, identifiers or URLs.
  Landscape exposes **Logo: On / Off** for movie/show cards on all platforms,
  defaulting to Off. Older Automatic values migrate to Off; saved On/Off choices
  remain intact. On uses the shared background/logo treatment and is never
  suppressed by an artwork-type guess. It prefers clean backgrounds when allowed
  by the artwork settings, but still overlays the available artwork when none is
  found. Off adds no overlay; it cannot remove a logo embedded in the image.
  The preference persists
  with each row, survives layout changes and profile transfer, and previews
  without saving until the user applies the edit. Episode stills are unchanged.
  Each navigation destination explicitly forwards the active profile's card settings,
  including Add row's nested creation destination; iOS navigation does not
  inherit dependencies injected only into the preceding page.
  Save places a new independently configured row before Libraries; the ordinary
  arranger can move it anywhere among the movable rows. Editing never changes
  the collection on the server. Preview loading is bounded and retains server order;
  filtering and combining multiple sources are not yet supported. Removing a
  section hides it without erasing its configuration or disabling its libraries.
  Holding a normal row opens Reorder and Remove from Home. Reorder keeps the
  selected section as the movement target: TV lifts and focuses it immediately;
  mobile exposes native drag handles without losing its position. Collection
  subtitles resolve their server mark from the current account even without a
  discovered library. The collection chooser also shows the active account's
  provider mark beside each library's second-line server label, including personal
  collection sources. Featured previews share the live card's artwork, logo and
  metadata layout without starting playback in Settings. Reorder menus include Move to top
  and Move to bottom within the movable sections.
  On TV, picked-up rows retain native focus during rapid directional presses
  and held Up/Down; reaching an edge does not move focus out of the list.
  Home's latest section warnings also appear here with Details and Retry.
  These are transient results fenced by profile, account, effective viewer,
  credentials, and the loaded Home settings; catalog discovery is not treated
  as evidence that the actual Home content request succeeded.
  Continue Watching owns its merge and artwork controls. TV Hero owns its
  enabled state, sources, sizing, rotation, ratings, and trailers. Its On/Off
  preview cards use the shared settings selection style; Off previews the current
  Classic or Showcase rows without changing that preference. Row style has
  Showcase followed by Classic preview cards independent of Hero, with Showcase
  sizing and inline rating controls below, rather than a Ratings subpage.
  Standalone Showcase also exposes Discovery and its
  providers, respecting Kids policy. These controls map to existing persisted
  hero style/enabled fields without resetting content preferences. Mobile keeps
  its Hero controls and carousel presentation. Fresh TV profiles default to
  Hero + Showcase; existing saved choices remain unchanged.
  Continue Watching groups artwork, playback details and labels first;
  Include Next Up and selection behavior follow.
  Showcase groups Ratings and Discovery with their dependent controls.
  **Center button action** on TV and **Tap action** on iPhone/iPad
  select **Play** or **Open detail page** for Home's movie/episode cards.
  Open detail page is the default when no action has been saved. Existing saved
  choices remain unchanged. Episodes open their own detail page, not the parent
  show's page. The choice uses the existing profile-scoped Home settings store
  and profile transfer; it does not change artwork or Live TV shortcuts.
  On Apple TV this setting controls the center button only; the remote's
  Play/Pause button always starts the focused Continue Watching movie or episode.
  Helper text below the control describes Play/Pause, with its filled circular
  symbol, as an additional way to play the focused item without promising immediate
  playback. VoiceOver reads the button name without repeating the symbol.
  The section editor shows the three artwork choices first, followed by a shared
  settings group for Playback details and Labels, then a group for Merge Next Up
  and selection behavior. The shared containers own insets and separators.
  Continue Watching offers three native preview choices: Artwork + logo,
  Thumbnail, and Poster. Simple fabricated illustrations distinguish a backdrop
  with an overlaid logo, an unbranded scene, and portrait poster artwork without
  implying a fixed title position. Figures preserve their proportions; artwork
  and playback controls use a shared scale that preserves the cards' relative
  sizes, with larger compact previews, 12-point horizontal gutters, and tighter
  vertical padding. Visible artwork and optional labels are centered together,
  with no empty caption space when labels are off.
  TV examples use a taller preview area and larger playback details for viewing-distance
  legibility; this illustration-only adjustment does not change real cards or mobile previews.
  Their containers use the same `ThemeCardButtonStyle` as `PreviewCard`, including
  its shared selection and focus treatment, rather than a separate glass action-button style.
  Each choice owns its hit shape and accessibility label so scaled decorative
  artwork cannot overlap neighboring controls or expose fabricated playback text.
  They share equal choice sizes on TV and
  wide layouts, becoming preview-led rows on compact mobile layouts. The native
  Playback details control applies to all three choices: Detailed retains the
  play/progress/text overlay; Progress only uses the existing shared white bar
  without playback text on the artwork. Detailed remains the default.
  Portrait uses complete movie/show posters, with a short progressively blurred
  reflection in Detailed or standard-height posters in Progress only.
  Portrait cannot combine with thumbnails and preserves the saved landscape artwork
  preference. The presentation is profile-scoped and also applies to library
  Continue Watching rows. All three styles expose a Labels control bound to the same
  Continue Watching override in Appearance -> Cards -> Labels by view:
  Use default inherits Home or Recommended's default; On/Off controls the labels
  below any Continue Watching artwork. Each preview shows or hides its caption
  lines using the same choice. The previous portrait override is preserved.
  Caption presets/reset clear this override, and
  switching artwork presentation preserves it. Playback details is independently
  profile-scoped, survives layout changes, and does not change the Labels override.
  The Include Next Up explanation belongs to the native toggle's label, not a
  separate helper-text row.
  Preset retains the confirmed Match server and Combined rows choices and shows
  Custom for edited arrangements. Selecting a new preset still requires
  confirmation.
  Merely opening the editor, a destination, or Reorder does not freeze a preset.
  Home rows and Add row use shared `InlineErrorMessage` warnings to name affected
  sources and offer Retry; appearance-only destinations do not repeat these.
  The root and every catalog-editing destination keep discovery active while
  visible and retain loading status and local edit failures. Preset changes reload the catalog.
  Edit is available as soon as one known row can be removed, independently of
  server discovery or failures; movement requires two rows. An editing session snapshots its known rows so
  late discovery cannot move or disable a lifted row; the first actual move
  saves that arrangement, retaining unavailable saved identities. Newly discovered
  sections remain available through Add row. Known, identity-scoped sections
  remain focusable and editable while optional discovery runs; loading only
  delays choices that have not been discovered yet.
  Mobile library discovery publishes one identity-scoped snapshot, never pairing
  a previous viewer's library metadata with the newly active credentials.
  Continue Watching artwork previews remain inside equal native choices rather
  than a separate floating preview; compact mobile layouts use preview-led rows.
- `HomeSectionCatalog` owns typed choice deduplication and validated section
  edits; `HomeSectionCatalogModel` owns bounded, identity-fenced discovery.
  The UI writes through the existing profile-scoped `HomeLibraryVisibilityModel`.
  See [CoreModels](../CoreModels/README.md#home-section-editing) for ownership
  and extension boundaries. This editor does not introduce another feed engine.
- Individual profile settings expose the existing device-wide Automatically
  Sign In preference below Kids Profile, followed by a separate Delete Profile
  group. Everyone → Profiles keeps the same control and binding. Shared
  `FeatureProfiles` controls explain device scope in the description, not an
  additional heading; profile locks and parental gates still protect management.
- **Servers > Connection addresses** opens the shared address editor for each
  Jellyfin, Emby, Plex, or Silo sign-in on TV and mobile. One explicit
  **Add or manage addresses** action replaces a second list of user names.
  Multiple sign-ins get a native chooser explaining which sign-in is being
  updated; a single sign-in opens directly. The editor names both the server and
  sign-in, while address rows show URLs rather than user names. The original sign-in
  address remains visible; verified aliases can be added or removed. Saving
  updates retained providers' routes without rotating credentials or discarding
  active playback grants; unrelated sign-ins retain their providers. Address
  changes apply to subsequent work, not seamless migration of an active stream.
  Network-share aliases are a separate feature.
- `ProfileSettingsCategory` in CoreUI owns category groups, order, visibility,
  names, icons, and summaries. Compact mobile windows
  use native push navigation; regular-width windows use a sidebar and detail stack.
  Both mobile layouts share their category section and destinations. Appearance
  starts with inline theme previews and controls, followed by Music player on beta
  builds. Cards, Artwork, and Circadian Mode form the next group; Display
  Size is last inside Cards. Mobile navigation editing includes
  every enabled video library from the shared discovery inventory and Music on beta
  builds when the Music tab's library check finds music. Hiding Music removes only
  the shortcut; it stays available in Add tab.
  Refreshing Libraries updates the available shortcuts
  without resetting saved hide/order choices.
  Home, Downloads and Search are enabled by default. Upcoming appears when
  supported. Watchlist, Live TV, Settings, All Libraries, and individual libraries
  are opt-in through App navigation. Discovery never adds tabs automatically.
  Explicit Show/Hide choices and ordering stay profile-scoped; Reset app tabs
  restores the defaults without changing content availability or TV defaults.
  The mobile app shell uses native adaptive tabs and sidebar, with system More
  overflow on iPhone only above five enabled pages. The scrolling opaque tab
  bar has no More divider. Destination declarations and their navigation stacks stay mounted
  across width changes; profile-scoped ordering and visibility remain authoritative.
  Pages opened from More use their existing stack's single navigation bar: Back,
  an inline title, and page actions share one row. The outer More bar is hidden
  only while showing a destination and restored on return. Direct tabs keep their
  normal title styles; deeper pages keep their own back navigation. When a
  navigation edit moves a page out of More, it loses its More Back button
  even if UIKit's hidden More stack still holds the page.
  The bridge matches an existing controller to its native `UITab` through
  `controller.tab`. It identifies direct pages by their visible bar items and
  attached controllers, without asking tabs to create pages during layout or
  selection. It uses the legacy controller inventory only when there are no native tabs.
  Downloads composes the shared Back item inside its page toolbar so its actions
  do not displace the shell's root navigation control.
  Library tabs use the same content-kind icons as tvOS and library names without
  server suffixes. Same-named libraries remain separate destinations; the
  arrangement editor identifies their servers on a second line.
  All Libraries is also available on iPhone/iPad when the profile has more than
  one visible video library. It can be shown, moved, or hidden in App navigation, using
  the same saved key as tvOS. Hiding an individual navigation shortcut does not
  exclude that library's content from the combined grid; disabling its content does.
  Settings opens as a sheet from direct tabs or native More without replacing
  the selected page or its navigation history.
  Manage Plozz uses the TV order. Version/build,
  release notes, and community links are inline on both mobile root layouts.
  Mobile Community uses standard-height, single-line Discord and GitHub links
  with small brand icons, without subtitles or QR codes. TV keeps its scannable
  community cards.
  Mobile Version and Build rows use native labeled icons. Sign Out of All
  Accounts is a separate final section, with a red sign-out label and icon,
  retaining the existing confirmation and Kids-profile restrictions.
  The shared mobile action-row style propagates destructive roles to primary
  text and icons, instead of overriding them with the neutral settings foreground.
  The compact and regular root menus eagerly lay out their small, fixed set of
  sections. This keeps variable-height groups stable while scrolling rather
  than repeatedly revising lazy height estimates as sections enter view.
  Kids-profile gates and profile/household storage ownership are unchanged.
  `SettingsLibrarySourcesSummary` counts the same personal source IDs as the
  full list, including separate connections on one host. Mobile keeps the source icons/names on one horizontal line,
  showing up to three names when they fit and counting the rest in `+N more`.
  Narrow sidebars and larger text show fewer names; an oversized first name
  truncates beside a compact `+N` count rather than wrapping or hiding the count.
- `PlaybackReadAheadControl` — Playback's device-local **Video buffer**
  uses the shared checkable option list on TV and a native menu picker on mobile,
  including share-only profiles. Automatic, 1 minute, 5 minutes, 10 minutes and
  Maximum available share one ordered model and default. One short note explains
  the storage cost and excludes Apple's native player without naming internal
  engines or explaining when settings take effect. This is
  independent of profile preferences and metadata/artwork cache budgets.
- `LivePlaybackBufferControl` — the neighboring **Live TV buffer** uses the same
  native controls and remains independent of Video buffer. Automatic preserves
  the engine defaults; 10, 20, 30 and 45 seconds trade live delay and potentially
  slower channel changes for buffering resilience. This device-local preference
  is excluded from profile transfer and does not change scheduled library channels.
- **Local live rewind** in the same group is a profile playback setting, not a
  device buffer preset. See [Live rewind scrubbing](../FeaturePlayback/README.md#live-rewind-scrubbing).
- `HeroSettingsControls` — Hero keeps content selection, watched filtering, item
  count, and automatic changes together, shared by TV and mobile. **Ratings** and
  **Trailers** each show their current On/Off state and open their detailed
  controls; neither is hidden behind a generic Appearance label.
  The shared **Rating sources** picker previews selected badges up to the header limit.
  **Hero content sources** is the source-selection page; its link summarizes the
  currently permitted selections using the current app locale for both source
  labels and list formatting. Library, collection, Watchlist variety, and
  Discovery options use the shared `ViewPreferenceChoiceGroup` with the source
  they configure, so a source toggle and its links form one visual group.
  TV forms share row/section spacing and contained, concentric focus geometry;
  steppers focus the whole labeled row, with visible minus/plus cues and
  Left/Right adjustment. Values stay aligned to the trailing column.
  `ViewCustomizationList` varies edge-fade strength over fixed mask geometry.
  Resizing the mask while native focus scrolls can feed back into layout and
  leave long forms, including Hero content sources, unresponsive.
  `SettingsControlRows` separates controls sharing a container, keeping each
  helper with its control and omitting the divider after the last visible row.
  Hero copy uses **content** for the overall selection and **item** for one entry,
  rather than calling entries titles. **Advance automatically** and its conditional
  **Seconds per item** control share a group without a redundant section heading.
  Mobile source groups use separate native Section rows; grouped-page links
  use independent buttons with native navigation destinations so no link can
  claim a sibling switch's cell action. Each mobile destination explicitly receives
  the link's existing profile-scoped hero and trailer settings models, including
  nested source pages; page-local environment injection does not cross the native
  navigation boundary.
  **Discovery** consistently means external recommendations; its
  provider selections and **Show provider labels** attribution toggle live together.
  Ratings, trailers, and the longer source/provider/library/collection lists use subpages. TV uses
  retained detail panes with a separate nested navigation owner and returns focus
  to the originating link; mobile keeps system switches and native navigation.
- **Kids profiles** always disable external Home Discovery, including Showcase's
  Discovery row, independently of whether a Parental PIN exists. Preferences stay
  saved for later use outside Kids mode; this restriction is not synced as an
  editable setting. Connected server-user restrictions still govern library
  content—Plozz does not infer maturity from incomplete external catalog ratings.
- `CardAppearanceControls` — **Watch indicators** offers Watched, Unwatched,
  and Hidden. Hidden removes only watch marks, preserving episode counts,
  playback progress, download badges, and library/request status. The saved
  color is retained while its control is hidden. TV keeps side-by-side previews;
  iOS also shows side-by-side choices when the settings content fits three
  200-point cards plus spacing (scaled with text size). Narrow windows and
  accessibility text sizes use one compact live preview and a native menu for
  both Labels and Watch indicators. This responds to available width, including
  iPad multitasking, rather than device type. Custom label overrides leave the
  visual presets unselected and show Custom in the menu until a preset replaces them.
  The independent **Show unwatched episode count** toggle defaults on,
  persists per profile, and transfers/syncs with that profile without changing
  its watched/unwatched style. Both previews show a sample count on the
  in-progress series when enabled; toggling it updates the previews immediately
  without removing the separate watched check or unwatched flag examples.
  **Episode count style** offers Attached or Floating while counts are enabled.
  Mobile uses the same native menu picker as Watch indicators, with a trailing
  selected value and the system menu affordance.
  The choice is profile-scoped, transfers with the profile, and never changes watch marks.
  Turning counts off retains the style. Existing profiles keep their previous
  placement on upgrade; both previews then follow this independent choice.
  **Show progress bars** is a separate default-on, profile-scoped toggle below
  the count controls. It hides viewing-progress bars on media and episode cards,
  including Continue Watching and live previews, without removing episode/time
  text, download indicators, or changing player timelines and play-button progress.
  The preference transfers/syncs with the profile.
  The eight watch-mark colors appear as one horizontal swatch row below the
  indicator previews. White remains the default; changes update the previews
  immediately and persist/transfer per profile. Narrow mobile layouts scroll
  horizontally instead of wrapping or shrinking the 44pt controls.
- `SettingsView` / `SettingsWorkspace` — tvOS shows one centered page at a time.
  The root contains profile identity and the category list, without a preview pane.
  Categories and ordinary descendants share `SettingsFormMetrics.pageWidth`;
  entering and returning fades between those equally sized pages with a short
  directional movement, without resizing or sliding across the screen.
  Back from a category restores its selected row and retained scroll position;
  Back from a child returns one page. Playback initially owns focus, not a second pane.
  Home's customization shortcut opens the same Customize Home category. Back
  restores that category in Settings, even if the shortcut replaced a search.
  The remembered category only restores navigation: native focus owns the row's
  highlight and selected accessibility trait. Moving to profile actions, credits,
  or any other root control must not leave an inactive category highlighted.
  The avatar/name switches profiles; the adjacent
  Edit action uses the same `ProfileActionsList` as the profile picker.
  Profile and Everyone headers share title weight/size, icon width, label gap
  and content insets so their icons and names align. Everyone's scope glyph sits
  inside a circle the same size as the profile avatar. Category-row separators stay text-aligned.
  `SettingsFormLayout` groups related controls into one vertical form, retaining
  child pages for longer editors. Single-control preferences such as Language
  use one compact label-and-control row without an extra heading or explanatory
  paragraphs. Language is a native menu directly on the root,
  showing the current selection. A translation-feedback QR dialog remains
  available from that menu for non-English languages and restores focus on dismissal. It shares the category
  focus/return behavior without opening an intermediate General page.
  `SettingsMenuRow` gives app/audio/subtitle language, subtitle download policy,
  and Circadian location the same whole-row focus and native menu presentation.
  A setting's label and current value form one control, not a detached value pill.
  Appearance contains Theme (including gradient backgrounds and Liquid Glass),
  Cards (with Display Size last), Artwork and Circadian Mode.
  Screens & Navigation contains App navigation, Libraries,
  Movie & show details and Music player. Ratings & spoilers is its own category. Moving these controls does not change their profile-scoped stores.
  Playback groups
  audio, autoplay/Up Next, marker skipping, seeking and display fades.
  **Skip intros, credits & more** has one inline toggle and a conditional **Customize**
  link. That page contains the shared default, community markers, and one page
  per marker with Movies, TV Shows, and Anime exceptions or **Use default**.
  Subtitles is its own profile category for mode, the shared/Live TV style
  editors, language, downloading and per-series memory; downloading still
  follows the active profile's provider capabilities. On iPhone and iPad the
  subtitle language picker offers **Device Default** and the same common languages
  as Apple TV. **More languages** searches by name or code, and previously entered
  codes remain selected until the viewer changes them. **Downloading subtitles**
  keeps shared preferences on the parent page. Its **OpenSubtitles** row opens
  the provider's search permission and optional account settings.
  See [playback and download allowances](../FeaturePlayback/README.md#opensubtitles-during-playback).
  Both subtitle-style editors deliberately use the full workspace for their large
  live preview; this is the only width exception. The shared
  `SettingsPageStack` retains parents and owns typed routes, local child pages,
  and Back, including IPTV and profile editors. All use the same directional
  420ms eased fade and 64pt travel as the subtitle editor's internal panels.
  Reduce Motion changes the layout without animation.
  The incoming and outgoing style destination always lays out at the final
  workspace width; the navigation viewport reveals it without resizing the preview.
  Hidden or focus-ineligible categories also stop observing native focus, so
  an editor control cannot be mistaken for a category during the transition.
  The navigation history and profile context remain intact, including
  inside the editor's font and appearance subpages.
  Libraries, Live TV and Trackers remain profile-owned. Household setup is
  separate under Everyone. Beneath Libraries, the original signed-in strip shows
  the names and provider icons of the added sources this profile watches, grouped
  by server like the detail page. It shows up to three, then a "+N more" count.
  These are configured source names, not discovered sections such as Movies or
  Music, so they remain visible before discovery or while a server is offline.
  Appearance, Screens & Navigation and Trackers retain concise explanatory subtitles.
  Artwork remains profile-owned; Metadata Providers remains shared under Everyone.
  **Replace logos with plain text titles** uses the library's display title instead of a title logo
  throughout the app. It is off by default and independent of source presets
  and per-view overrides. It cannot remove lettering embedded in an image.
  Artwork's Metadata Providers row opens a nested page, so Back returns to Artwork and
  that row; Metadata's Artwork shortcut still replaces the stack, so moving between
  the two never grows it.
  Kids profiles retain their existing parental authorization and household restrictions.
  About uses the standard uniform panel inset around its version, description,
  release notes and Privacy Policy button. The version row shows Plozzy in blue
  on light surfaces and pastel on dark ones, including when focus inverts the
  row. Classic always keeps its original pixel colors. Community QR codes follow, then credits,
  Help & Diagnostics and the adult-only sign-out action in one group.
  `SettingsRowStyle` and `SettingsContext` provide shared controls and dependencies.
  The navigation viewport extends through the vertical safe area, keeping
  the initial top inset inside its scrollable content instead of clipping pages
  at that inset. Segmented choices share the body-sized control font; explanatory
  copy uses the smaller shared helper style.
  `SettingsFormMetrics` in CoreUI owns the centered page width, page insets, group padding and the gaps
  between sections, controls and related content, using `PlozzTheme.Spacing`.
  A legacy split-pane gap must not become large empty space between controls
  inside a workspace form. The navigation owner supplies a focus-aware Back
  control through `settingsPageBackButton`; page headers and custom editors
  host it inside ordinary pages' scrolling content. `SettingsBackButton` selects
  the same native style everywhere, and `SettingsPageHeader` places the title to
  its right, including Customize by view. Full-screen subtitle
  customization is the explicit exception: Back sits beside the stationary title,
  and only the bounded left tool pane scrolls beside the large preview.
  Preview controls below the pane expand on focus, smoothly reducing the pane's
  available height instead of scrolling the whole page. There is no redundant
  Appearance heading.
  Standalone page links use matching 28pt idle/focus corners and compact 8pt gaps.
  Their shared `.navigation` style owns the idle surface beneath the focus fill;
  `SettingsFormLinkLabel` and tvOS `HomeEditorLink` labels must not paint their own
  surface. This preserves contrast with gradients or Liquid Glass disabled.
  Controls within sections use inset rounded focus geometry instead. The shared
  `SettingsControlGroup` supplies section surfaces, row separators and insets;
  `SettingsDetailGroup` uses it for Cards and other multi-group pages. A row marked
  `groupedContent()` already owns its groups and must not gain another outer box.
  `ViewCustomizationList.hasGroupedContent` preserves the same boundary for
  editors such as Hero's source groups instead of adding a second container.
  Illustrated groups use 16pt padding on every side and a 16pt gap without a
  divider between previews and controls, including Theme, Cards and Navigation.
  Ordinary form groups share that 16pt inset and a concentric 12pt focus radius.
  Illustrated groups wrap the standard 28pt preview card in a 44pt outer corner.
  Artwork retains its 16pt radius inside the card's 12pt padding. Focus and
  selection follow the same card outline without scaling through the group inset.
  Group headings, compact labels, toggle/stepper labels, helper copy and ordinary
  separators use one 28pt leading text keyline. Static copy inherits its inset
  from the group; already-padded control labels consume it instead of doubling it.
  `illustratedContent()` selects that layout for single-group form rows. Ordinary
  row separators leave 8pt clear of focus on each side; root category separators
  align with the labels rather than extending under their icons.
  Compact About community cards keep their QR codes beside wrapping captions and
  share one equal-height row; mobile and expanded community layouts are unchanged.
- **SDH subtitles** is a profile-scoped playback preference, available even
  without a subtitle-download provider. TV uses the shared whole-row menu in Subtitles;
  mobile includes it in Subtitles > Behavior. Prefer SDH permits regular-subtitle
  fallback; Only SDH does not. The same saved preference also filters searches.
- **iCloud Sync > Sync Auto-Generated Plozz Channels** controls the generated guide
  for every profile on this device, not other devices. It defaults on under existing iCloud consent.
  Re-enabling adopts each profile's shared guide; other Live TV preferences continue syncing.
- **iCloud Sync > Troubleshooting** remains reachable with sync off. The grouped
  breakdown is an on-demand local-ledger snapshot of encoded payload bytes and
  record counts, not an iCloud quota or network-usage measurement. Pending uploads
  are included, pending deletions are counted separately, and separately managed
  iCloud Keychain/Trakt authorization data is explicitly excluded.
  **Erase Sync Data** needs no Developer Mode. A compact, single-title shared dialog
  separates iCloud data, local data, and unaffected media, with native buttons
  for its standalone actions. tvOS presents from the app root to avoid contested
  nested Settings modal hosts; mobile uses the shared sheet. Choose **Erase Sync Data…**,
  then confirm the native destructive alert. Cancellation at either
  step does nothing. Kids profiles cannot execute it, including after a profile
  switch. Erasure drains the sync engine, switches sync off, enumerates all
  configured server zones (including unmirrored and direct tracker records),
  checks every deletion and verifies emptiness before resetting local profiles
  and servers. In-flight Trakt exchanges are drained and their local replay state
  retired before remote deletion, including already-cancelled exchanges.
  Sync cannot be re-enabled while recovery is still running.
  Failures remain failures, even after a partial erase; no automatic reseed follows.
  Other devices must stop syncing to avoid republishing. Apple TV cannot remove
  server logins from iCloud Keychain; the review page directs that step to mobile.
- `ProfileDetailView` — manage the active profile: rename, recolor,
  switch / sign out of accounts, configure the Plex Home-user mapping
  (`PlexLinkedUserDetailView`).
- `ServerDetailView` + `ServersAndLibrariesDetailView` — manage stored
  household servers / accounts (`AccountStore`) and remove accounts.
  `MyLibrariesDetailView` owns the active profile's server-user and library choices.
  Membership-only edits retain unrelated providers and retire disabled sources;
  credential/account reloads still invalidate their existing provider scope.
  Mobile switches commit each choice immediately rather than queuing delayed
  writes. Both presentations avoid regrouping servers for each row, and mobile
  library rows observe visibility separately from the server list. During new
  profile setup, library-name discovery remains available, but full cross-server
  identity indexing waits until setup finishes and uses the final membership.
  Mobile also leaves the hidden tab catalogue unmounted beneath the opaque setup
  cover, without removing its presentation owner. Home content loading pauses
  during setup and ordinary Settings visits, then resumes with the final choices.
  Account/profile replacement explicitly retires the previous Home model rather
  than leaving its asynchronous fan-out running behind the selection controls.
  On mobile, enabling Plex verifies its user (and requests a PIN when required)
  inside the existing Settings presentation rather than replacing it with the
  launch profile picker. This presentation ownership applies only to the same
  active profile; source authorization remains withheld until verification.
  Settings and new-profile setup immediately reuse `LibraryInventoryStore`
  names from currently authorized accounts, while bounded live discovery refreshes
  them. Normal Home library discovery warms the same cache. Its scope includes
  the account, server connection, credential revision, and verified Plex Home
  viewer, never the Plozz profile's selection. Reissued Plex activation tokens
  can share names only for the same verified viewer and persisted login revision.
  Pending PINs and unresolved providers cannot read inventories. Offline refreshes
  retain names with an explicit failure/Retry; authentication or access refusals
  remove them, and successful empty inventories replace old names. Canceled or
  superseded answers cannot overwrite a newer completed inventory.
  This local cache is a disposable paint hint, not authorization or content:
  no artwork URLs, tokens, merged-account routes, or profile preferences are saved.
  It keeps at most 128 identities, 512 libraries per identity and 2 MiB on disk;
  larger inventories still arrive from live discovery. Unchanged inventories do
  not rewrite the disk cache on every refresh. Loading indicators belong
  only to cache misses; a successfully cached empty inventory is not a miss.
  Both Libraries presentations show one scrolling "Saved for" profile chip,
  shared with Seerr setup, rather than a fixed introduction or per-server footers.
  On TV, each enabled media-share section shows its own compact update phase,
  progress bar and known percentage. Only accounts included in the current
  profile contribute; idle, excluded and removed shares show no status. Progress
  observation stays in that small row, not the Settings workspace. Other Settings
  categories no longer carry a global scan card; mobile and browsing banners
  retain their existing behavior.
- `IntegrationsDetailView` — "Trackers" page: account controls for the
  configured tracker services, including MDBList, plus the
  Watch Status across-servers sync toggle.
- `PreferenceDetailViews` — subtitle behaviour / spoiler / diagnostics /
  Home-customization preferences. Subtitle *behaviour* (mode, language,
  auto-download) lives here; the subtitle *look* is now adjusted in the
  player while watching.
- **Send Diagnostics** on TV and mobile uses the existing crash-reporting consent.
  In error Details, **Send Diagnostics** reveals the form without submitting it.
  Confirmation asks viewers to include the code in a separate bug report.
  Sending does not file an issue.
  Mobile Settings uses equal insets around the message, send action and confirmation.
  Settings and error forms place Send and the information button at opposite ends of the action row.
  The placeholder and draft share the same alignment. Successful
  submission clears the draft on both platforms and keeps the field editable.
  Starting a new message clears the confirmation without reopening the form.
  Failure keeps the draft available for retry.
  The setting is labeled **Share Diagnostics** because it covers more than crashes.
  When sharing is off, the native **Enable Sharing** action opens the existing
  consent prompt; confirming only enables sharing, without submitting or clearing
  the message. Declining or dismissing does not enable sharing. Unconfigured builds
  explain their limitation and cannot offer an opt-in action.
  Detailed automatic/manual data disclosures and the privacy policy are behind
  the native information button, which remains available while Send is disabled.
  Send stays disabled for an empty message or a pasted Plozz `key=value` export
  without a description. The form prompts for a short description when the draft
  is invalid; a few words alongside copied diagnostics are enough. The same check
  runs before collecting or submitting diagnostics. Automatic crash reports are unchanged.
  On Apple TV, selecting a Jellyfin episode card records the latest selection in
  memory for the current profile and accounts. The manual attachment and **Report a
  Problem** QR draft include the episode number, source of the list, server episode
  count before filtering (unknown for a snapshot), library and upcoming card counts,
  and whether the selected card was an upcoming placeholder. No media titles,
  IDs, paths or server addresses are included. The QR text can be copied on a phone
  without posting the issue. Reproduce, then report before selecting another card
  or restarting the app.
  Each submission appears in Sentry's User Feedback inbox with the required message,
  linked to the diagnostic event in Issues and its `plozz-diagnostics.json`
  attachment. The playback section includes the last three independently
  preserved failed attempts, including late native evidence and numeric engine
  telemetry, in both Debug and Release. Successful retries and routine journal
  churn do not erase them; they expire after 48 hours. This is allowlisted
  structured evidence, not an upload of local free-form log files.
  No name or email is collected. The privacy filter retains only the
  feedback message, custom source,
  and valid associated event ID, not identity or arbitrary feedback fields.
  Success means SDK handoff, not server acknowledgment; inactive reporting or a
  rejected event returns failure. Feedback is not submitted when its diagnostic
  event is rejected. Both events pass through the same privacy hook before upload.
- `HeroCollectionPickerView` — Home's opt-in **Collections** hero source
  chooses multiple collections across enabled movie and TV libraries, or from accounts'
  personal collections when its provider advertises that capability. The native picker
  is shared by TV, iPhone and iPad, scopes requests to the active account and
  server viewer, and loads collection pages only while open. Errors retain
  loaded rows and expose Retry. TV reuses the settings detail-page scroll layout,
  local header, native Back and wrapping checkable source rows rather than a
  full-page List or automatic segmented Picker. Mobile retains grouped native
  navigation. Choosing a collection toggles only that selection; switching sources
  retains other selections. Selected rows show their source and can be removed
  individually, including when a source is unavailable. Choice identity includes
  account, optional library, server viewer and collection, not the display name.
  The account/optional-library/collection selections stay
  in the profile's `HeroSettings` blob and travels with existing profile
  transfer/sync; older single-selection blobs migrate to a one-element array,
  and unavailable sources do not silently erase saved choices.
- `SettingsAboutSection` — app identity / version / release notes.
- `SettingsCommunityLinks` — separate Discord-first and GitHub cards shared by
  About and mobile Settings. Apple TV shows them below the app identity.
  Mobile uses one shared Community section with full-wordmark direct links and
  expandable QR cards: directly above Support in compact iPhone Settings,
  and on the About page in regular-width layouts. The cards use
  official icon-and-wordmark lockups directly on their surfaces, without colored
  icon tiles or duplicate name labels. They follow the theme's primary text color
  and stay outside the codes' white scan margins. Narrow layouts stack without
  shrinking the codes. Public destinations are centralized in `CoreModels.AppLinks`.
  `SettingsCommunityLogo` balances both brands by visible ink area rather than
  equal height: Discord renders at 75% of GitHub's height, with each original
  aspect ratio preserved. A common layout height keeps caption baselines aligned
  on TV and mobile; hosted coverage compares the rendered areas at both sizes.
  Lockup sources are from [Discord](https://discord.com/branding) and
  [GitHub](https://brand.github.com/foundations/logo); original SVGs are in
  `docs/assets/{discord,github}-lockup.svg`. The marks and lockups live in
  `App/Resources/CommunityAssets.xcassets`, linked by both app targets and their
  presentation-test hosts; platform-only catalogs must not own shared logos.
  Their vector PDF exports use CairoSVG
  with `dpi=72` so source units map to PDF points without fractional-height
  rounding by the asset compiler:
  `python3 -c "import cairosvg; cairosvg.svg2pdf(url='docs/assets/discord-lockup.svg', dpi=72, write_to='App/Resources/CommunityAssets.xcassets/DiscordLockup.imageset/discord_lockup.pdf')"`
  (substitute `github` / `GitHubLockup` for the GitHub export).
  The Discord mark comes from [Simple Icons](https://simpleicons.org/) (CC0).
  Its original path is in `docs/assets/discord-mark.svg`; the asset catalog uses
  a vector PDF because Xcode's SVG renderer distorts this path's compact arcs.
  Regenerate it with
  `python3 -c "import cairosvg; cairosvg.svg2pdf(url='docs/assets/discord-mark.svg', write_to='App/Resources/CommunityAssets.xcassets/DiscordMark.imageset/discord_mark.pdf')"`.

## Invariants

- **Settings surfaces.** Read-only focusable panels use the same adaptive
  gradient surface as ordinary groups, including the opaque Reduce Transparency
  fallback. Their native focus behavior stays unchanged.
- **TV navigation ownership.** Focusing a category selects its row; Select
  or Right opens the equally sized category page.
  Back pops a child, then returns to categories, then focuses app navigation.
  MainTabView presents the workspace as a normal destination in all three shells.
  Categories and nested pages report their full page depth, including return
  transitions, to custom chrome. Native Sidebar uses a full-screen subpage stack
  because its indicator ignores toolbar visibility; dismissal restores category
  focus after the native presentation completes. Root categories keep navigation available.
  Changing navigation style retains the mounted shell, Settings section and typed
  child path throughout the Settings visit; the new chrome takes effect on exit.
  Settings columns remain centered and subpage headers keep their full-height
  layout; only root foreground reserves space below the top bar.
  That reservation remains constant while subpages cover the retained root, so
  its scroll viewport and offset do not change as navigation hides or returns.
  Settings pages retain their horizontal slide/fade transitions without resizing
  their scroll viewports. Parent pages retain their scroll positions and return
  focus to the originating row. Navigation chrome animates independently, only
  while visible.
  The top bar scrolls away with root content, without a foreground fade.
  Root Back restores the page top and navigation; subpage Back remains one level.
  The profile action reserves a stable 100-point height: native focus shifts the
  name upward and reveals "Switch profile" below it at the normal helper size.
  The avatar, Edit action, and following rows stay anchored; Reduce Motion
  removes the text movement animation.
  Focus requests are separate from native focus arrival: competing controls stay
  gated until `NativeFocusRegionObserver` confirms ownership.
- **Profile and parental scope.** Switching profile or changing Kids/PIN status
  resets the workspace. Parental unlock proof is tied to the active profile and
  current PIN verifier, not a persistent boolean. Route rendering enforces the
  same restrictions as category visibility, including artwork/metadata cross-links.
  A PIN unlock opens the selected protected pane in place; it must not dismiss
  Settings. Kids without a household PIN retain their simplified, unsealed setup.
  Mobile keeps its existing Settings navigation and control layouts.
- **Review capture.** `SettingsWorkspaceRemoteTests` is opt-in through
  `PLOZZ_SETTINGS_REVIEW=1` and runs only against the real app on an explicitly
  owned simulator. The DEBUG-only `PLOZZ_SHOTS_SETTINGS=1` launch fixture uses
  fictional Alex/Sam profiles. `PLOZZ_SHOTS_SETTINGS_NAVIGATION` chooses the
  initial navigation style; `PLOZZ_SHOTS_SETTINGS_KIDS` configures the test child
  as `off`, `no-pin`, or `pin`. These fixtures are never enabled on physical TVs
  or normal launches. Attachments include native screenshots and accessibility
  trees, not browser mockups.

- **Shared TV control scale.** Tri-state segments, reorder labels, compact preview-card
  captions, and form controls use `SettingsRowMetrics.titleFont`. Feature and group
  descriptions share the smaller `descriptionFont`. Segmented tracks and single-line
  reorder rows match the shared primary control height. Only the selected segment
  makes room for a checkmark; that space animates between options without padding
  unselected labels. Focus still only previews an option: Select commits it.
  Reorder lift/drop behavior and mobile sizing are unchanged.
  Checkable choices (including Artwork presets), option chips, stepper values, and
  navigation labels consume the same title token; inline explanations use the
  description token. Checklists and segments share `SettingsCheckmark`, rather than
  styling separate oversized selection indicators. Rank columns reserve the largest
  enabled number using monospaced digits, including lists with 20 or more items.
- **Artwork and label presets.** Choosing any preset, including reselecting the
  previous one, replaces the whole configuration through `applyPreset`. Editing
  a view switches to Custom: no preset is selected, and a single badge appears on
  "Customize by view". `selectedPreset` derives this status from existing stored
  overrides; the backing preference retains unedited views' behavior, including
  mixed recommended rules. Settings remain in the existing profile store and sync
  payload; artwork's `scopeVersion` migrates earlier shared choices once.
  Matching a preset's value manually stays Custom; choosing a preset replaces all
  overrides. Rows show a name and short value: Library / Metadata providers, or
  On / Off. Only title-detail artwork and Home/Recommended labels also offer
  Mixed: metadata backgrounds/logos with library posters, or labels except in
  Showcase/on series artwork, respectively. Mixed is an explicit, persisted
  per-view choice independent of the backing preset. TV Select cycles the same
  supported choices as the mobile menus, with focused explanatory artwork.
  On iPhone/iPad, a chevron-marked value control opens a native checked menu:
  opening or dismissing it never changes settings. It checks the effective
  value, without an extra default/inheritance option. Presets reset the entire
  configuration, including explicit Mixed choices. The mobile Artwork page
  places its heading outside the three-preset group and customization in its
  own group below.
  Mobile customization pages use inset grouped rows on an opaque theme-aware
  background, not the ambient gradient. Only the value opens the menu; the view
  label stays in the row while the menu shows choices without a repeated title.
  Accessibility hints retain explanations without repetitive row descriptions. Mixed labels in
  Home and library Recommended retain their Showcase/title-artwork rules until
  edited. Long values and accessibility text sizes stack instead of clipping.
  Both lists group library tabs under "Libraries". Artwork separates Home's
  Showcase/hero from other Home rows, and library Recommended's hero (TV only)
  from its rows. Browse, Collections, and Playlists have independent choices;
  titles inside collections/playlists use Browse. Continue Watching rows share
  one choice across Home and libraries, independent of the series-artwork option.
  Watchlist means the standalone page, not Home's Watchlist row. Episode browser
  means detail-page episode cards; Video player artwork covers player menus,
  Up Next, and system Now Playing. Shared view components retain these scopes
  rather than treating a common layout as a shared preference.
  Labels retain equal-height visual presets: App default uses a single split illustration with
  caption bars on only one half. Show labels everywhere and Hide labels everywhere
  govern all media captions; App default owns Showcase and title-artwork exceptions.
  Explicit per-view choices, including Episodes, last until a preset replaces them.
  Home's Libraries row has a Use default / On / Off override alongside Continue Watching.
  Use default inherits Home's label setting, including Showcase; explicit choices
  affect only the Home library-card caption, not the library directory. Library-directory
  captions continue to follow the global preset. All label editors place page defaults
  first, then the live preview, then any Overrides section on TV and mobile. Library
  names in navigation bars, sidebars, menus, and on-artwork information remain visible.
  Per-view help states whether labels are visible or hidden; Mixed explains
  the Showcase and series-artwork exceptions. It follows the focused setting
  and updates when that setting changes.
  TV customization pages share the same scrolling Back control and title.
  Their scroll content can cross the top safe-area inset without a hard crop;
  a scroll-dependent fade handles the outer edge. Neither Back nor the title
  is pinned. Pages without contextual help also draw through the bottom safe
  area to the screen edge; pages with a fixed help footer retain its clearance.
- **Scoped TV detail navigation.** `SettingsDetailPages` and `SettingsDetailLink`
  in `SettingsDetailNavigation.swift` are reusable across settings, independent of
  artwork and labels. A `SettingsSplitRow` opts in with `SettingsDetailSubpage`;
  use `SettingsDetailLink` inside its root content to open that child. Outside a
  scoped pane, the link uses ordinary navigation. Both pages slide by the pane's
  full width: the root leaves toward the leading edge as the child enters from
  the trailing edge, and Back reverses both motions. The root stays mounted to
  preserve state and scroll position; it becomes ineligible for input while away.
  The sidebar stays stationary. Entry transfers native focus to the first row;
  Back restores the originating link after removal completes. Stale completions
  are invalidated when changing the selected sidebar page. Left remains available
  for sidebar navigation, RTL mirrors the motion, and Reduce Motion disables it.
  The slide mask contains horizontal overflow but extends through the vertical
  safe area, preserving native scroll rendering at the pane's top and bottom.
  Do not clip the safe-area frame on both axes: it cuts preview cards off above
  the panel's lower edge.
  Child content chooses its initial native focus target and calls
  `SettingsDetailNavigation.focusArrived()` when that control receives focus.
  Customization lists and their inset contextual cards occupy separate regions.
  Larger 16:9 illustrations highlight only the affected artwork, beside one sentence
  of help; full-page outlines sit inside the preview's rounded corners rather than
  being clipped by its mask. Scoped label illustrations show tightly packed media
  rows or a two-row grid, using the live card sizes, spacing, frame insets, and
  Continue Watching aspect ratios. Row headings stay native text, including in RTL;
  grid pages do not repeat invented section headings. Hidden labels disappear rather
  than leaving dashed bars, and framing ends at the artwork when labels are off.
  The all-page label presets retain the single-card comparison swatch. Navigation follows the active
  profile, including native sidebar, pinned rail, and top-tab differences. Ordinary
  title rows use 2:3 posters; episode/player thumbnails use their landscape ratios.
  Home follows the active Fullscreen Hero/Showcase layout, including disabled heroes;
  Continue Watching uses its actual thumbnail or extended series-artwork shape.
  The shared title-detail choice shows separate movie and show layouts: show episodes
  stay muted because the episode choice owns those images. Extras and cast photos
  are not promised a title-level source replacement. Keep the card and viewport
  stable as focus or values change, with no extra focus stop or content behind
  the card. A smooth 40-point bottom fade and matching scroll clearance keep focused
  rows above the fade. Lists without help reserve no footer. Horizontal pane-level
  transition clipping remains. Artwork values use "Library" and "Metadata providers", with "Mixed" for
  Recommended title details (metadata-provider heroes and library-first related posters); narrow/mobile
  and accessibility layouts stack the complete value rather than abbreviating it.
- **Profile Seerr setup uses page gutters, not artwork padding.** On iPhone/iPad,
  `ProfileSeerrSetupView` uses `SettingsPageScroll` and a centered, at-most
  720-point column. Its noninteractive profile chip uses `ProfileAvatarView`
  for the real photo, emoji, or symbol and wraps below the heading when needed.
  Panel rows and footers share one inner inset. Actions fill
  the column and stack at accessibility text sizes; long profile/user names
  wrap without widening the scroll content. TV retains its bounded settings
  layout with contained row focus.
  The shared connections page offers account sign-in or an explicit API key.
  It lists only this profile's saved connections, never the whole Seerr user
  directory. Defaults, request choice, and migration rules are documented in
  [SeerService](../SeerService/README.md).
- **Mobile Settings is a presentation action.** The profile button is the default
  entry point. Its navigation shortcut starts hidden on iPhone and iPad, keeping
  the default navigation at Home, Downloads, and Search.
  The arranger can explicitly Show it; this profile-scoped override survives
  relaunches, while Reset Navigation restores the hidden default. Automatic
  hiding is not saved as a manual preference and does not hide Settings on TV.
  Its optional tab or More entry opens
  the drawer over the current page without selecting a replacement destination.
  Keep the active content stack and overflow navigation intact on dismissal;
  destination normalization still retains the Settings-only recovery screen.
  The native tab delegate must reject the Settings transition before UIKit
  changes navigation insets; declining only the SwiftUI selection binding can
  move a scrolled page. Forward other delegate callbacks and restore the prior
  delegate when the action bridge is removed.
  Replacement bridges take over the original delegate directly rather than
  chaining through an older bridge; overlapping SwiftUI lifetimes must not
  create a forwarding cycle or let a removed bridge uninstall its replacement.
- **Automatic iCloud sync.** The main sync page does not show a separate Live TV
  explanation panel. Recovery lives in Troubleshooting, with a warning above
  Reload and Reset explaining that neither is normally needed. Both platforms
  use the shared transient-status presenter for progress and the actual result,
  and disable both actions while either is running. Reset still requires
  confirmation. Pending Live TV source repair rows remain in Troubleshooting.
  Both platforms describe supported sign-in syncing consistently with onboarding.
  Only confirmed iCloud account absence prompts sign-in; account lookup and
  identity-verification failures retain an error diagnostic. Cancelled or
  superseded account checks must not overwrite the current sync status.
  Temporary account unavailability (CloudKit error 36) retries account and identity
  verification after 2, 5 and 15 seconds, including before the engine first starts.
  Retries stop on cancellation, revoked consent, deactivation or a newer check;
  other failures are not retried by this account-check policy. Persistent
  unavailability uses a readable status while retaining the original diagnostic.
  Recovery still requires verified account ownership, and later foreground or
  manual sync can try again after the bounded retries finish.
  Local snapshot cancellations caused by concurrent changes are recaptured up to
  four times; cancellation of the caller or a superseded lifecycle never publishes
  stale data or errors. A genuine preparation failure remains tied to its channel
  until that channel captures and persists successfully. Unrelated network
  completions cannot clear it or advance the successful-sync time. Retryable
  CloudKit conflicts stay in Syncing during a bounded 30-second recovery window;
  repeated failures cannot extend that window indefinitely.
- **Profile-namespaced settings.** Per-user prefs (theme, captions,
  diagnostics, spoiler) are namespaced by the active profile id; the
  default profile uses no suffix so an upgrading install keeps existing
  values (`migrateLegacyIfNeeded` in `ProfileStore`).
- **No tokens here.** Account & Trakt token management is delegated to
  `FeatureAuth.AccountStore` / `TraktService.TraktTokenStore`.
- **Multi-source.** Account/library management must preserve all
  [supported sources](../../.github/CONTRIBUTING.md#supported-sources) and their
  capability differences. Plex Home-user mapping remains Plex-specific; the UI
  must clearly say so.
- **No persistence schema duplication.** Persistence lives in
  `CoreModels` / `FeatureAuth` / `TraktService`; this module only
  **edits** what they store.

## Where to look first

- `SettingsView.swift` — the row composition (the tree of detail pages).
- `ProfileDetailView.swift` — profile-scoped editing.
- `PreferenceDetailViews.swift` — caption / spoiler / diagnostics prefs.
