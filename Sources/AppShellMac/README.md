# Native Mac app

`PlozzMac` targets macOS 15 and later. Store, TestFlight and Preview builds
use Apple silicon. [Direct DMGs](../../docs/release-versioning.md#direct-mac-downloads)
support Apple silicon and Intel with their own sandbox and Sparkle updates.
Generate the standard project with
`tools/generate-project.sh`, select **PlozzMac** and run on **My Mac**. It has
its own sandbox. Sign in locally, pair another device, or opt into iCloud Sync.
For a standalone **Plozz Mac Preview**, use `tools/deploy-mac-preview.sh`
(or `tools/build-mac-preview.sh` to compile without installing). They build the
app and widget with the separate `com.thatcube.Plozz.Mac` identity and check
their embedded dependencies; `tools/deploy-mac-preview.sh` then stops any
running `Plozz Mac Preview` / widget process, atomically replaces
`~/Applications/Plozz Mac Preview.app`, and relaunches the new binary. Keep
Debug builds in Xcode: their Swift package runpaths
can load a later build's playback engine instead of the bundled copy.
Normal Release builds use `com.thatcube.Plozz` for the existing App Store Connect record.
Use the [Mac-only TestFlight path](../../docs/release-versioning.md#native-mac-testflight)
for the native app. The standard iOS/tvOS lanes do not distribute this target.

Direct builds check for updates without a startup prompt. **Settings > General >
Software Updates** shows the last check and lets you turn on automatic downloads
and installation when Plozz quits. Turning off checks disables installation
without forgetting your choice. **Plozz > Check for Updates…** remains available.
Sparkle stores these preferences for the installation, not the viewer.

`AppShellMac` owns the sidebar, navigation paths, media presentation and native
menus. It uses the shared sign-in models, account store, provider APIs and
authenticated HTTP resolver. `EnginePlozzigenMac` hosts the pinned engine's
AppKit surface. The iOS and tvOS `FeaturePlayback` presentation stack is not
linked into the Mac app.

Video, live TV and cinema previews keep the browser mounted for navigation
continuity but move its native hover regions outside the window. Disabling
buttons alone does not suppress AppKit tooltips. Music keeps browsing available.

The native target uses the [shared localization pipeline](../../docs/localization.md),
including profile and music resources and the iOS local-network permission prompt.

On a fresh installation with CloudKit, onboarding offers **iCloud Sync** before
the server chooser. **Not now** keeps setup local. Existing Mac installations
stay local until you enable **Settings > iCloud Sync**.

Each Mac installation uses its own Keychain namespace. Setup never probes
unscoped items from older Mac builds, even if they use the same profile ID.
When an existing iCloud-enabled installation switches namespaces it fetches
the household and supported sign-ins before publishing, with a fresh local
sync cursor. If a remembered PIN-protected Plex Home profile is waiting for
its server sign-in, the profile picker stays available without opening the
owner's libraries. Previously unsynced credentials may need to be reconnected or
transferred using **Import Setup**. Production Direct builds use the same
CloudKit container and opt-in flow as TestFlight, but retain separate local
storage and Sparkle updates. The original 80 and 80.1 DMGs and unsigned
development configurations have no CloudKit access.

The first released build sets a baseline without interrupting setup. Later
updates show unseen Mac changes after setup and unlock. A pending setup request
or playback takes priority. **Don’t Show Again** turns off startup notes on
this Mac after confirmation. Re-enable them in **Settings > Help & Diagnostics**,
where **Release Notes** keeps the Mac, iPhone & iPad and Apple TV history.

The launch picker uses the same round profile grid and lock labels as iPad.
The onboarding logo is shown during setup, not when choosing a profile.
The server chooser starts with a default profile created silently.
Use **Add Profile** to choose which accounts to share. New selections start
empty. **Manage Profiles** controls server and library access, Kids profiles,
the household PIN and adding Plex Home viewers. Pick the profile beside the
title. Click the picture to change it or click the name below it to rename
the profile. **Save** (Command-S) applies the draft even when edited rows
are out of view. Close, Escape or choosing a different profile discards
unsaved changes.

Connect a server and choose libraries, or choose **Not Now** to use local files, then select an appearance
and optionally set a profile PIN. Local files and all connected servers share
the current profile's playback and subtitle preferences.
Back keeps the connected source. When available, Close returns to profile selection. Reopening
a profile or restarting resumes the furthest unfinished step on this Mac.
Library choices affect browsing, search and Recently Added, not watch history.
**Connect Seerr** is optional on the library step. Add or change accounts later
in **Settings > Seerr**. Each profile has its own connections and request defaults.
The default request account opens expanded. Click anywhere on an account row
to show or hide its controls without changing where requests go. With multiple
accounts, choose a default or **Ask each time** under **Requests**.
If a saved user, server or quality is no longer available, it stays checked
but disabled until you choose a replacement. Changing servers clears a
fixed quality for that media type. Changing the request user resets both
movie and TV defaults for that connection.
Settings can change those choices and the gradient. The Mac's **Plozz logo**
preference changes the single onboarding mark (the default wordmark, Plozzy
or the Classic pixel TV), not the installed Finder icon. All platforms use
the same theme palettes, mesh, preview swatches and onboarding renderer.
Setup and Settings preview gradients in the swatches and page background,
not behind the switch. Logo previews stay in the logo picker.
Theme, logo and Continue Watching choices share `MacPreviewPicker`. Its card
and inset preview use the same `CardGeometry` as mobile Settings. Artwork
clips, player rollovers and selection borders use the same continuous shape.
Profile pictures can use categorized symbols, emoji, colors or photos from
eligible connected accounts. Account photos are stored as local thumbnails.
The profile chooser restores local thumbnails and refreshes server photos
at launch and on foreground return without switching viewers. A
Plex Home member uses their own portrait, not the server owner's. Profile
photos carry through to the PIN prompt; a missing picture never blocks selection.
In the profile chooser, the selected picture and name move above the PIN field.
Back or Escape returns them to their place in the grid. Reduce Motion skips
the animation. A locked profile opens directly to PIN entry at launch.
The top-right X dismisses that prompt to the profile grid without unlocking.
After choosing a profile from the grid, use the top-left Back button instead.
Switching profiles from a menu still uses a separate sheet.
On first run, choose a source, use **Set up from another device** to import
a setup, or choose **Not Now**. Open local media with **File > Open File…** (⌘O).
An existing profile without a local library shows **Sign In** beside each
pending server for that profile, or **Add Source** if none are pending.
**More** holds profile management, setup invitations and local file access.
Plex Home shows the server name when choosing a user. The unlock prompt
keeps the portrait and name above the PIN slots.
PIN prompts focus the first field automatically. When changing a PIN, type
the current PIN first, then press Tab for the new PIN. Profile, parental
and Plex Home PINs use four masked slots in one secure field. Unlock prompts
check the PIN automatically on the fourth digit. The insertion
point blinks inside the active slot. Silo doesn't
report a PIN length, so its field expands as you type and
switches to standard secure entry beyond eight characters. Choose **Unlock**
to submit a Silo PIN.
Nested sign-in screens use the top-left Back button. From a PIN prompt it
returns to the server profile picker; from the picker it returns to server
selection. Close cancels a standalone unlock. Escape follows the same path.
Creating or changing a PIN keeps explicit Save and Cancel buttons.

On Continue Watching cards, **Details** opens the episode's series, just like
**Go to Show**. **Play** and **Start Over** still target the episode.

Add **Continue Watching** or **Upcoming** from **Edit Widgets** after opening
Home. The widgets use the same layouts and card rules as iPad. Continue Watching
follows the profile's play or details preference. Upcoming opens the selected
release. Hidden libraries and titles, offline mode, Kids profiles and PIN
challenges restrict what can appear. The extension reads expiring snapshots,
not server credentials. Each click is checked against the current viewer.

`PlozzMac` embeds `PlozzMacWidgets.appex`, whose bundle ID adds `.Widgets` to
the app ID. Both use `$(DEVELOPMENT_TEAM).$(PLOZZ_MAC_APP_ID)` for the native
Mac App Group. Preview and Release never share snapshots with each other or
with the iPad app's `group.com.thatcube.Plozz` container.
The widget needs the sandbox and group, not the app's network, iCloud or push
entitlements. Verify both signed bundles when changing the target configuration.

Plex and Silo offer browser and QR sign-in alongside the manual code. Plex
can add several owned or shared servers from one sign-in. Choosing Jellyfin,
Emby or Silo automatically looks for nearby servers. Select a result to
continue, or enter an address while discovery runs. [Silo discovery](../ProviderSilo/README.md)
uses port 8090; enter a custom port or reverse proxy path manually.
Jellyfin offers Quick Connect or a password. Quick Connect, Plex and Silo
show the time left in a ring beside the sign-in code. Emby Connect opens the PIN
page in a browser or by QR; enter the code there, then choose a linked server.

Home uses the shared Home row loading state. Pending rails reserve the same
card widths and artwork shapes as loaded rails. Refreshes keep existing cards
visible, and confirmed empty rows do not leave placeholders behind.

Home and Details use the same Play or Resume button, with native Liquid
Glass on macOS 26 and later. For a catalog-only Watchlist slide, Mac checks
the visible title against enabled libraries using the shared HeroKit resolver.
Play needs a live, matching movie or show on an authorized server. A saved
title alone is not a playback source. For a show or season, Play resolves an episode
on the selected server; it never sends the container to the player. Detail
badges reflect the selected file when available. Watch state, Watchlist,
downloads, show navigation and trailers appear as supported. Use **More
actions** for Start Over, Version and Quality. On Home, the circular info
button opens Details. Pulling past the top of Home or Details extends the
artwork behind the toolbar without scaling the controls.

The backdrop stays aligned to the top and grows with the window, leaving
the next section visible. Home and Details use the same controls, with
Play and Resume sized to their labels. The year, runtime, ratings and
available format badges share a line below the synopsis and wrap in narrow windows.
Hover over a format for its full name.

**Settings > Movie & show details** adjusts logo and text size, ratings and age guidance.
The featured area has its own controls under **Settings > Edit Home**. Both keep their
**Show ratings** switch; their **Rating sources** row opens **Settings > Ratings & spoilers**,
which holds the source list and **Maximum ratings shown** setting Home and details
share. The default is five; choose 1–10 or **Unlimited**. **Available** includes sampled scores
and online lookups. **Unavailable** previews only selected missing sources. Expand it
to reveal scores beside the enabled icons on the same line; each score slides out
from behind its icon and tucks away before the icons return. The preview wraps
below the title only when needed. Reduce Motion skips the disclosure animation.
Source priority determines which scores fit. Server-ordered scores keep their display order.
Card labels in Related and Known for can be set separately.
**Settings > Ratings & spoilers > Show content ratings** controls classifications
such as PG-13 on Home, featured cards and Details for the current profile.
It doesn't change review scores, age guidance or parental controls.
Scroll past the cast to read the full synopsis, review scores, title and
crew details and selected file information. Header limits don't hide full
scores, but **Hide ratings until watched** does.
For movies and series with Common Sense guidance, select **Common Sense**
alongside the other scores in **Ratings**. The sheet shows the recommended age and summary, then loads
available topics, review scores and discussion prompts for the viewing account.
The wider topic column keeps common labels on one line and aligns longer labels to the leading edge.
Detailed guidance may require Plex Pass. The age recommendation is independent
of the quality score and the movie or series classification.
Select a tag to browse matching movies and shows across enabled libraries.
Sort or filter the grid without changing the original page. Back returns
to the same tag and filters. If marking a title watched removes it from
the grid, keyboard focus moves to the next result or the previous one at
the end. Providers without tag browsing keep tags as text.

**Related titles** is off by default per profile. When enabled, movie and
series pages use public catalog IDs for TMDB (when configured) and AniList
(anime), not filename or title searches on those services. Only verified
library matches appear. Mac uses the shared bounded search fallback, not
a background library index. Disabling a library removes its matches.

Browse pages use `MacPageHeader` inside their scroll view. `MacPageLayout`
aligns titles, grids, lists and rail artwork to the same 48-point inset,
leaving room for the previous-page arrow. Use `macPageControl()` for main
actions and navigation, including setup, sign-in and profile prompts. They
share the hero's 36-point control size. Use `MacSettingsIconButton` for
compact icon actions in Settings rows and editors. It sizes the label inside
the native button so changing symbols doesn't resize the button.
The header keeps actions together and moves them below
the title when space is tight. Use `macRailHeading()` for
sections within a page. Full-bleed heroes keep their artwork edge to edge.
Hero facts and badges use the available width independently of the synopsis.
When a Home or Details synopsis is cut short, **More** opens the full text
without moving the hero controls.
Wide detail heroes place cast and director credits beside the actions, with
studio and source information for anime. Narrow windows keep the actions and
let badges wrap rather than shrinking them. Home and detail actions use the
same six-point gap between visible controls, including the More menu.
When multiple versions are available, the native **Play** or **Resume**
button extends to the right for a version picker without changing the label
or glass style. The arrow stays available in narrow windows. The main button plays as
usual. **More actions** contains personal ratings, **Check Versions** when
needed, and secondary actions that no longer fit. For titles on multiple
servers, choose **More actions > Server** beside Play to switch copies
without changing the app-wide server. Each account appears once.

Press Escape to go back in the current stack. An open prompt or editor
handles Escape first. Opening a page and going back blend the whole page,
including the hero and its reflection, without zooming or sliding. Server
updates replace hero facts and actions without animating their layout. Home
and Details, Continue Watching, Upcoming and title-logo cards use one logo
resolver with iPhone, iPad and Apple TV. Each area follows the viewer's artwork preference and tries the other
source if the preferred logo is missing, unreadable or blank. The shared
renderer removes background plates and fits the visible ink. Continue Watching
samples the center of the card and adjusts dimming separately from the hero;
compact captions use a gentler shadow over the gradient. On Home and in
the player, spoiler protection keeps series logos visible on Continue Watching
cards while masking episode titles and protecting unwatched stills.
Cast & Crew fades in when the server replies. Seasons,
episodes and related titles use the same fade as each row arrives.
Click the Home artwork or the Details button to open
the title. The artwork and its reflection scroll with the text and controls.
When the pages share a hero, they line up for the dissolve, then move together
to the top of Details or back to your place on Home. If the positions already
match, only the page content changes. This includes seasons and episodes
showing their series artwork. If Details selects another backdrop, it fades
in with its reflection.
Sidebar and Settings selections crossfade the content pane. Each sidebar
destination keeps its own navigation history. You can leave an album or a
See All grid and return to it without pressing Back first. Reduce Motion
switches pages immediately and holds the artwork in place during a pull
instead of zooming it.

On Jellyfin and Emby, **Check Versions** requests the file inventory when
the detail page has no alternate versions. Jellyfin can start that lookup for
the current movie or known episode while its detail page is open. Scrolling
Home does not start it. For Jellyfin, Emby, Plex and Silo, Play and episode
advance use the same `PlaybackSelectionKit` inventory and version chooser as
mobile and TV. Set **Version selection** in Settings > Playback or choose on
first play. Explicit file picks override automatic selection. Remembered choices
are scoped to the profile and account; series can match similar files across
episodes. **Playback options** (the ellipsis on the bottom bar) can switch files or change the server’s quality
limit at the current position, including while paused. **Quality > Custom**
sets maximum resolution and total bitrate independently on Details or during
playback. Changing quality keeps the same file without asking again. A limit
can still use direct playback if the file fits. For Emby conversions the Mac
requests H.264 because the URL player cannot apply the mobile player's HEVC
initialization repair. The player keeps its speed, pause state and subtitle delay.
Both subtitle lines follow the selected server files across quality changes,
even when URLs or track numbers change. A missing named file stays off rather
than switching to another file in the same language. Embedded tracks match by
language and role. Manually imported files stay with the original player. Local files,
downloads and share playback keep their own routes.

Settings > Playback saves separate local and remote quality limits for each
profile. Both menus offer supported presets and a custom limit. Playback uses
the selected server's current connection to choose the limit. An explicit
quality choice, including Maximum, overrides it for that play. Codec preference
and Force transcoding also follow the profile on compatible servers.
When Silo is the only compatible server, unsupported saved limits and codecs
stay checked but disabled until you choose a replacement. Adding a compatible
server with standard options restores the full menu without changing saved choices.
Video buffer and Prefer lossless audio belong to the Mac. Video upscaling,
the resume prompt, skip modes, Up Next and track choices belong to the profile.

**Default player** applies to everyone on this Mac. Choose Plozz, Infuse, VLC
or a custom player. An unavailable saved player stays checked but disabled until you choose
a replacement. Use **Play With** on Details to choose an app for one video.
Direct Jellyfin, Emby and Plex links can include a server access token. Only
choose an app you trust. External apps do not return watch progress on Mac;
VLC and custom players open the file without a resume position. Unsupported sources, conversions
and unavailable apps keep using the built-in player.

In **Playback > Advanced > Custom player**, enter the app's URL template with
exactly one `{url}` placeholder, such as `myplayer://play?url={url}`. Plozz
encodes the entire video URL as one value. Don't include credentials in the
template. Saving selects the custom player. Choosing Plozz again keeps the
template available in **Play With** when its app is installed.

**Preferred audio language** in Settings > Playback uses the same title and
profile rules as mobile and TV. Original uses known title metadata, then the
shared original-language lookup; if unknown, the file default applies.
Manual movie selections are remembered. With **Remember audio per series** on,
the next episode matches the chosen language, role and mix instead of reusing
a stream number. Only manual changes update the preference.

Audio language and subtitle mode can be set separately for movies, TV shows
and anime. Turning off separate settings clears only that profile's overrides
for audio or subtitles. The **Everything else** choice becomes the default
for all categories. Subtitle language and SDH preference apply across categories.
**Remember subtitles per series** in Settings > Subtitles saves a manual
primary language or Off for the current profile. Forced selections stay off
when the next episode has no matching forced track. Changing secondary
subtitles does not replace the primary choice.

**Subtitles > Customize subtitle style** edits the active profile while the
video continues playing or stays paused. The trailing inspector hides the
transport and shows edits on the video itself. When paused between lines
or when subtitles are off, a sample appears on the picture. Settings > Subtitles
keeps a separate preview with the same controls. **Font** lists the built-in
choices and **System Fonts** lists installed families. Selecting a built-in font replaces the installed
font choice for that profile. Live TV edits create or update a separate appearance.
Image subtitles retain their original artwork and offer positioning only.
Burned-in and system-rendered captions cannot be restyled by the overlay.

| Area | Current scope |
| --- | --- |
| Sources | Multiple accounts, profile switching and local PIN management. Jellyfin, Emby, Plex, Silo, network shares, IPTV playlists and Xtream; Subsonic sign-in in Debug. |
| Browse | Server-grouped libraries, provider-supported sorting and filters, merged Home, search and Watchlist, source selection, details, episodes, cast and extras. Search and Watchlist identify the source account when multiple accounts are connected. |
| Music | Search for artists, albums, playlists and songs. **Continue Searching** loads more pages. Playlists may be account-wide. Right-click a song to play it alone, play it next or add it to the current account’s queue without interrupting playback. |
| Player | Files and managed streams, resume, watch progress, quality and version selection, speed, skip markers, chapters, disc title selection, autoplay, audio tracks, dual subtitles, sidecars and timing. |
| Live TV | Browse and search channels by account, including imported playlists. Command-R refreshes channels and available listings. Selecting a channel uses its own account without switching servers. |
| Downloads | Save movies, episodes, seasons and shows from eligible accounts. Choose individual files and supported quality, pause, resume, retry, or remove selections. Offline Mode browses local titles without a server fallback. |
| Desktop | Command-O opens files. F or double-click toggles fullscreen, Space toggles pause, arrows skip by the configured intervals. Escape closes the open drawer, then leaves fullscreen before closing playback. Picture in Picture uses AVKit on supported native and software video routes. Settings includes playback and subtitle preferences. |

Settings > Live TV controls Live TV sources per profile. Choose **Edit Home >
Add row > Live TV** to show channels from those sources. Use the guide's star
to change favorites, or the channel menu to hide a channel. Choose **Hidden**
to restore it. Favorites, hidden channels and the three most recent channels
belong to the profile. Browsing never tunes a channel. A video joins Recent
only after a frame appears and playback advances.

While watching Live TV, choose **Multiview** to add channels from the guide.
Watch up to four at once. Click a picture to switch audio, or use its menu to
replace, expand, promote or remove it. **Layout** switches between the grid,
main picture and corner arrangements. The star saves the layout and channels
for this profile. Reopen it from **Multiviews** in the channel picker.
The saved main picture gets audio even if another channel is already playing.
If the main picture fails to open, audio falls back to an available picture.
Closing Multiview keeps the selected channel playing without reopening its tuner.

Settings > Live TV sets the live buffer for this Mac. Channel order, cleaned
playlist names and saved-guide refresh intervals follow the profile. Automatic
updates run only for eligible playlists while the app is active. Home shows ready
channels without waiting for slower sources. The Home row and guide use the same
source-qualified channel IDs and recheck access before playback.
The shared Live TV catalog owns guide requests, search and saved channel order.
Filtering one account does not change the combined guide's saved filters.
The Mac and mobile players share stream detection and routing, including
MPEG-TS and native HLS. Hosted tests stream local fixtures, including fragmented
MP4 with and without an HLS extension, and check tuner cleanup on cancellation
and loss of access. Retiring a library releases its secondary accounts so their
playlist catalogs can close even if a toolbar still holds the old root.
These tests do not exercise a physical tuner.

**Add Share** is available during setup and in the server picker. Use **Find
Servers** or enter an SMB, NFS, WebDAV, SFTP or FTP address. Manual WebDAV
addresses need an HTTP or HTTPS URL. Choose the folder and library type.
**Browse Files** opens the live folder tree from an indexed library or title.
The shared catalog keeps progress separate for each profile and share.

Files and decrypted Blu-ray folders stream through the shared range readers.
Disc playback follows the playlist across clips, without interactive menus.
Matching text subtitles beside the video or in Subs or Subtitles are available
in the player. The Mac tests use simulated discovery and protocol probes plus
loopback WebDAV for browsing, subtitles, seeking, resume and profile isolation.
They do not verify LAN discovery or live SMB, NFS, SFTP or FTP servers.

**Settings > Trackers** connects Trakt, Simkl, WeTrakr (when configured),
MDBList (when configured), PublicMetaDB, AniList, MyAnimeList and Last.fm for the unlocked profile. Mac
uses device codes for Trakt, Simkl, WeTrakr and MDBList, the shared code-entry forms for
anime accounts, manual API key entry for PublicMetaDB and browser approval
for Last.fm. Tracker credentials use the profile’s local Keychain. When enabled,
iCloud Sync transfers supported sign-ins through encrypted CloudKit records.
Pausing tracking keeps the connection. Last.fm reports music,
not video, and does not supply Continue Watching.

Closing Settings does not cancel a pending MDBList approval.
MDBList list browsing and refresh work independently of playback tracking and
Watchlist sync. Enabling Watchlist sync requires confirmation. With tracking
enabled and server history available, compare history or preview an export
before confirming changes. Switching profiles retires the open account and its lists.

Use the star on a movie, show or episode detail page to set or remove your
MDBList rating. This also works for identified Discover titles outside your
library. The same menu lets you change the MDBList Watchlist for movies and
shows without enabling sync. Scores follow the profile’s selected sources
and spoiler settings.

Mac tracker rows and account headers use the same [tracker icons](../FeatureSettings/README.md#tracker-icons)
as Apple TV, iPhone and iPad.

**Use only trackers for watch history** replaces server watch history, not
the library or the Watchlist. Only matched playable titles can resume.
**2-way sync** is optional and can import history only to selected media
shares. One-time transfers, PublicMetaDB account tools and browsing Last.fm
history follow the [same exposure rules](../FeatureSettings/README.md) as
the other apps. Mac keeps watch and Watchlist retry state locally. Tracker
Watchlists are reconciled with the profile’s enabled native lists; a saved
catalog entry alone never grants playback.

`TrackerRuntime` owns service registration, watch delivery, history sessions,
the identity index and universal Watchlist policy. `TrackerSettingsUI` shares
the iPad account controls and the sync controls used on TV. Add tracker
capabilities there, not in a separate Mac service list. `MacTrackerRuntime`
binds those modules to one viewer activation and retires on lock or switch.

**Settings > iCloud Sync** uses the same CloudKit container and `CloudSyncRuntime`
as iPhone, iPad and Apple TV. It syncs profiles, explicit source membership,
transferable settings, Watchlist, media aliases, Live TV and supported sign-ins.
Credentials use separate encrypted channels, not the profile records. Existing
sign-ins need permission to upload. Local files, downloads, device preferences,
and generated SSH private keys stay on the Mac. Plex Home grants are resolved
locally. Turning sync off does not erase the household.

To restore Seerr, enable iCloud Sync on both devices and approve the
Seerr sign-in on the source device. Both devices need a build that supports
Seerr sync. API keys follow the matching non-Kids profile. Browser sessions
stay on the device where you signed in.

In **Device Setup**, choose **Import Setup** or **Send Setup** and scan the
displayed QR code on the other device. Nearby devices and manual codes also
work. On Mac, **Open Setup Invitation** accepts a pasted Plozz link or a saved
QR image, including during first run. Links and images require a code comparison
before sending. Confirm **Import** before applying a received setup.

The Mac registers `plozz-pair://`. Automatic handling of `https://plozz.app/pair`
requires Associated Domains and a matching website association for the Mac app.
The Preview uses image files rather than camera access. Local pairing does not
require CloudKit or opt the Mac into ongoing sync. Servers
that still need access appear under **Servers to Set Up**. **Sync Now** fetches
before publishing. **Reload From iCloud** fetches a fresh copy; **Reset Sync**
replaces cloud data from this device. **Erase Sync Data** deletes shared data
and resets local accounts and profiles. Builds without the entitlement and
hosted tests never construct a CloudKit container.

**Appearance** stores artwork overrides, card presentation and Circadian Mode
per profile. **Metadata Providers** controls household provider order, the
optional Keychain-backed TMDB key and cache budgets. Library artwork remains
the fallback when an online lookup fails. **App Navigation** lets each viewer,
including Kids and Plex Home viewers, customize their own sidebar without
changing library access or other profiles. Library rows show the server and
user only when more than one account contributes libraries.

Drag the handle beside a shortcut, Home row, custom row source, rating source,
metadata provider or enabled trailer library to reorder it. Rows move aside
as you drag. Press Escape to cancel. With the handle focused, use Option-Up
or Option-Down. **Move Up** and **Move Down** are also available in the row's
context menu and as VoiceOver actions. These commands stay within the current
section. Use the switch or drag a metadata provider across **Disabled** to
turn it off or back on.

Libraries open in Browse unless a saved tab order selects another mode.
Recommended uses the same library-scoped history, recommendations and recent
titles as iPad. Collections and Playlists appear where the provider supports
them. Their contents keep server order and use Browse artwork preferences.
Playback artwork is independent of Home. Download artwork preferences apply
to newly saved images, not images already stored offline.

Cinema previews can play before a fresh movie or episode start without
updating the feature's watch history. Scrubbing across clips preserves pause.
Watchlist and Seerr actions target only a verified advertised movie, never a
bumper, trailer file or the feature. Request choices pause the preview and
restore playback only if it was playing.

Home and Details can autoplay a server trailer behind the visible hero, muted by default.
Both use the viewer's **Trailer volume** slider and preview in **Trailers & theme music**.
Reduce Motion suppresses automatic video. Details can play theme music instead.
The speaker button at the right of the toolbar affects the current preview,
not the saved defaults. Starting
regular playback, switching viewers or leaving the page stops ambient playback.

**Help & Diagnostics** and **About** stay at the bottom of the Settings
sidebar for unlocked, non-Kids profiles. About shows version, build, release
notes, attributions and privacy. Household managers can opt into **Share
Diagnostics** and send a description with a filtered report. Copy the
five-character report code into a bug report. Opening the GitHub draft
includes the code, not the message or diagnostic attachment.
The Home and playback overlays are off by default and saved per profile on this
Mac. Home measures display-link callbacks, not GPU presentation. The video
overlay uses the playing rendition's telemetry, not names or source URLs.

Kids profiles disable Discovery. Content restrictions come from the server user,
not an age filter.
Leaving a protected Kids profile requires the household PIN before the
destination profile's own lock. Plex Home activation checks the current roster,
any required Plex PIN and the viewer's grant to each mapped server before
switching. If Plex confirms a server has no shares for that viewer, Home skips
its server feeds without blocking other sources or widgets. The viewer keeps
their cloud watchlist, but that server cannot supply cached Home rows or
downloads. A failed lookup is not an empty share.

If the saved Plex sign-in is missing or rejected when loading the roster,
**Sign In Again** reconnects only the original login and server. Linking
restarts profile verification, including any required PIN. Use **Retry** for a
temporary connection failure or **Go Online** to leave Offline Mode.
Cancelling discards the pending approvals. Unresolved identity setup remains
blocked. Downloads remain unavailable to Kids and restricted Plex
Home viewers. Other Plex Home viewers need a fresh verified server grant on
activation, including after relaunch. A saved file cannot bypass a PIN or
authorize opening an arbitrary local file.
**All Libraries** uses the same combined catalog as iPad and Apple TV. Matching
titles share one card with their available sources. Individual library
shortcuts stay separate, even when two servers both call a library Movies.
Provider and format support must be checked independently.

Incoming `plozz://` title links use the shared exact-copy and catalog resolver.
Add `?play` to request playback. Links wait for sign-in and unlock, respect
library visibility and open in the current sidebar stack. Back returns to the
previous page. A profile switch or change of access invalidates an active lookup.

### Siri and Shortcuts

Try “Play a title in Plozz,” “Play a trailer in Plozz,” “Search Plozz,”
or “Watch live TV in Plozz.” Supply the name when prompted. Video uses the
same title, source and resume choices as a link. Add and Remove target the
current viewer’s Watchlist. Live TV accepts a channel name or number.

“Play music in Plozz” defaults to a song. In Shortcuts, choose a song,
artist, album or playlist, optionally specify the source or recording artist,
and choose Play Now, Shuffle, Play Next or Add to Queue. Queue additions must
belong to the playing account. On macOS 27 and later, Siri can also look up
music through the system audio schema. Saved selections are checked again
against the current viewer and visible library before playback. Playlists
can be account-wide. No background library indexing is required.

Try “Pause in Plozz,” “Next song in Plozz,” or “Show lyrics in Plozz.”
Control Playback also offers repeat, shuffle, interval skips and queue
controls. Seek takes seconds; Set Volume takes a percentage and changes
only Plozz. Live TV doesn’t support seeking. Unlock the profile in Plozz
before making a request.

Picture in Picture starts manually from the video controls once the media
clock advances and AVKit reports readiness. Native video uses system subtitle
renditions where available; overlay-only captions may not carry over. Closing
playback ends Picture in Picture rather than keeping a second player alive.

Home and search publish results as servers respond. `HomeBrowseKit` owns
the shared feed scheduler, history and discovery merging, row presentation,
snapshot store and See All browser. `MacHomeFeeds` binds those results to
the active viewer. Home requests global
Continue Watching and Recently Added only when a row or featured titles use
them. A server with hidden libraries waits only for its own inventory before
fetching Recently Added. Recently Added interleaves servers before merging
copies. Continue Watching uses the played server's position and membership
where known. Play uses the shared source selector to prefer an eligible local
copy without replacing that position. Choosing a server or file overrides
automatic routing. A temporary failure can retain the played server's last confirmed
history in memory; an empty response or lost access cannot.

At launch the Mac can restore library tiles and Recently Added from a
credential-free snapshot for the same profile, authorized accounts and
library selection. Continue Watching always starts from live history.
During refresh, each server's existing titles stay visible until that
server responds, unless access is revoked.
Use the heading chevron on longer rows to browse, sort or filter the row.
Settings > Edit Home controls featured titles separately from the rows below.
Choose specific libraries for Random, or select one or more collections.
Watchlist rotation can favor less recently shown titles. Discovery sources and
provider labels are available outside Kids profiles. A catalog title needs
a verified server copy to play.

Repeated checks during Upcoming, browsing and download maintenance use the
account store's current session roster. Credential changes invalidate the
roster across stores, and returning to the app reloads it from secure storage.
The active profile, membership and connection scope are still checked while
work is in flight.
Automatic sign-in sync filters out accounts already on this device in one
background pass, then rechecks current access before restoring a missing sign-in.

The **Upcoming** row shows the next matching release per title. Default cards
put the title or logo, release cue and calendar day on the artwork. Featured
cards use a release line instead of ordinary metadata. Posters and Landscape
follow Home's card label preferences. Select the row's
heading chevron or **View > Upcoming** on Home to browse dates, filter
the agenda, or restore hidden titles. Edit the row to choose movies, series
premieres, season premieres or other episodes. Adding Upcoming alone creates
an independent row with its own categories, name and layout. Existing custom
rows using Upcoming or Coming Soon retain their media cards and saved filters.

**View > Upcoming** is available from Home even without that row. Each profile
remembers its choice of Timeline, Week or Month. Select a date
in Month to see its releases, or use the arrow keys with the calendar focused.

On Home, use the **View** menu or right-click the background to choose
**Edit Home**, browse **Upcoming**, or **Refresh** (Command-R).
The profile menu and **Settings > Edit Home > Customize Home** also open the
editor in the main window.

Edit directly on Home. Click the hero or a row to change its settings instead
of opening a title. Drag a row by its handle, focus the handle and press
Option-Up or Option-Down, or use the **Move Up** and **Move Down** actions
in the row menu or VoiceOver. Escape cancels a drag. Choose **Done** or
press Return or Escape to leave edit mode.

Under **Home options**, choose **Match server** to follow supported server rows or
**Combined rows** for shared rows across libraries. Confirm to replace the
current arrangement. New profiles start with Match server. Multiple servers
combine common rows and keep their own recommendations. Servers without
a Home layout use provider defaults. Manually moving or hiding rows switches
the profile to **Custom**; names and card styles survive preset changes.

Click the minus in the top-left corner to hide the hero or a row. You can
also choose **Hide** from a row's **…** menu. **Undo hide** (Command-Z)
restores the last item to its previous position. Use **Add row** to bring
back any hidden row or the hero.

Click a row to rename it or preview Posters, Landscape (with optional logo)
or Featured using loaded items. Save applies the draft to this profile.
Featured cards share the mobile and TV hero artwork selection. They overlay
the title on a backdrop or online portrait rather than a titled landscape thumbnail.
Clear the name and choose Default to restore the original presentation.
Libraries uses landscape-width tiles by default, with the same 5:3 artwork
shape as iPad.

**Shuffle rows** in Home options changes the displayed order
each day. Editing always shows the saved order. Choose **Pin** in a row's menu
to keep its slot when shuffling. Continue Watching has its own
artwork controls. Optional recommendations
are discovered when the editor opens. A missing section keeps its saved
position. Retry an unavailable source, or dismiss an empty message without
hiding future titles. Restore the message in Edit Home.
Turning off **Include Next Up** in
Home settings makes separate Next Up rows available for supported series
libraries. Hiding watched titles in Recently Added keeps in-progress rewatches.

Choose **Edit Home > Add row > Custom row**. Select
**Choose Sources** to combine supported video libraries, collections,
playlists, server recommendations, Continue Watching, Watchlist, Upcoming,
Recently Added and MDBList lists. Paste a public MDBList link without connecting
an account. Connect for My Lists, Liked Lists and public search where permitted.
Home refreshes list rows every 12 hours while visible. Where discovery is allowed, choose
**All titles** or **In my libraries** for MDBList. A catalog match alone never
grants playback. Combine multiple sources or rotate them daily.
Reorder sources to change how their titles interleave. You can also sort the
whole row or filter by media and watch status. Done in the picker returns to
the draft; Save adds it to this profile. Hiding a row keeps its configuration.
Server sources stay tied to their original account and viewer.
In a default-order row, **Load more** continues the available sources while
**Retry** resumes the failed ones without replacing cards already shown.
A sorted or filtered row waits for every source before showing results.
Changing the sort or filters in See All doesn't edit the saved row.

Settings > Edit Home and the Continue Watching row editor use the shared
iPad and TV artwork for Artwork + logo, Thumbnail and Poster. Settings changes apply
immediately; the row editor keeps changes local until Save. Detailed cards
show compact playback information. Progress only removes the playback text.
Labels follow Home by default, with an independent override for this row.
Settings > Appearance > Cards controls progress bars, labels, watch marks and
Display Size. Choose a colored check for watched titles, a corner flag for
unwatched titles, or neither. Series and seasons can show an attached or
floating unwatched count instead. Hiding watch marks leaves counts and progress
independent. Display Size changes card widths, spacing and grid columns for
this profile on this Mac. Grids fit whole cards. When more titles are
available, Home rows show a quarter of a poster's width at the trailing edge,
even for wider cards. Other rows show a quarter of their own next card.
Settings > Libraries edits Browse and supported Playlist labels.
In **Settings > Sources**, choose **Add Source** to connect a server or
**Manage Profiles** to change which accounts a profile can use. Expand a
source to rename it or choose its included libraries. Hiding a sidebar
shortcut does not disable its library.
**Rename source** changes the name for the current profile, even before
libraries load. It doesn't rename the server, change access or override a
custom sidebar shortcut. Profiles and iCloud Sync have separate pages.
Settings rows with a leading chevron expand in place. Click anywhere on
**Card labels** to show or hide the individual pickers.
These preferences belong to the current profile.

Continue Watching opens details by default, or plays directly if selected.
Right-click for playback, details and supported show, Watchlist, watched
state and removal actions. Actions target the card's own server account;
Jellyfin asks before clearing a saved position. Recommendation rows do not
offer history removal just because they use landscape artwork.
In Settings > Ratings & spoilers, spoiler protection hides episode titles and summaries
until completion, including in Downloads and the player. Blur mode uses a
separately cached, softened bitmap. Placeholder mode uses series artwork
without requesting the episode still. In-progress episodes keep their thumbnails.
Hiding external scores until watched is independent of episode protection
and never hides age classifications.
Mac uses the shared HeroKit selection, watch-history and identity rules for
Continue Watching, Recently Added, Watchlist and random picks from enabled
libraries. The selected title stays in place while it remains in the lineup.
Home resolves the preferred backdrop or its fallback before sliding and keeps
the same image when the slide lands.
Close, minimize and fullscreen stay in the top-left corner and show their
colors on hover. Use **Toggle Sidebar** beside them or Control-Command-S
to hide or pin the sidebar. The native split view moves the page and sidebar
together. A second press during the slide reverses it once it finishes, even
when the available page width differs from the estimate. Home rows fit their
cards to the destination width once per toggle.
On title pages, the hero follows the divider while episode and cast cards
keep their size until the divider lands, then fit the new width once.
Dragging the divider or resizing the window still uses the live width.
When hidden, move the pointer to the left edge of the window to reveal
the sidebar over the current page at its last pinned width. The rounded
panel sits 3 points from the window edges. Move away to
dismiss it without resizing the page, or pin it in place. The panel stays
visible as the page moves aside, unless Reduce Motion skips the transition.
The native Search field stays centered as the sidebar opens and closes.
Back follows the pinned sidebar and sits beside Toggle Sidebar when collapsed.
The floating sidebar slides over Back without removing it; it is revealed
again as the panel slides away.
While browsing details, only the open page scrolls. Back restores the
underlying page at its previous scroll position.
The window buttons show their colors on hover. Use Filter to the right
of Search to narrow Discover.
Drag shortcuts in the sidebar to change their order for the current profile.
Here and in **Settings > App Navigation**, rows move aside as you drag.
Supported trackpads give a tick when the insertion position changes.
Release to save or press Escape to cancel. Music libraries appear as separate
rows without a section heading and move together. Live TV sources also move together.
In fullscreen, move the pointer to the top edge to reveal the toolbar.
Below the sidebar divider, the gear opens Settings (Command-comma) and
the profile picture opens profile and server actions.
The sidebar, profile footer and content share one window background that
extends behind the native window controls. **Gradient Backgrounds** uses
the theme mesh across the whole window. Smaller windows and sheets show
the center of the same Home-sized mesh. Pushed pages inherit the window
background instead of drawing a new one. Turn it off for a solid color.
On macOS 26 and later, Home and detail artwork extends behind the
translucent sidebar as each image loads. Reducing transparency turns off
the reflection.
Other pages keep interactive rows clear of the window controls.
The titlebar accessory handles Search first and forwards empty space to the
sidebar controls. If AppKit visits the accessory again during that lookup,
it passes the hit through instead of restarting the lookup.
Home shares the iPad-on-Mac top alignment, responsive height and mirrored
slide motion, leaving the first row visible. Reduce Motion switches titles
without sliding. The artwork and shading dissolve together into the page.
Home and Details use the same landscape artwork picker as iPad and Apple TV.
With multiple online backdrops, Details prefers the second. A matching
Home image stays visible until the detail selection resolves. A different
image blends in without dimming the reflection. Late artwork fades in once;
cached artwork appears immediately. Reduce Motion skips these fades.
Use the arrow keys, click either edge arrow or click a dot to jump directly;
smaller edge dots reveal more titles. Each manual slide and its title reveal
finish before the next move starts. Automatic paging waits for the last
manual move to finish before starting a fresh countdown. It uses
the shared Core Animation fill. Pointer movement pauses progress; playback,
inactive windows, keyboard focus, Reduce Motion and VoiceOver stop rotation.
Click a row title or its chevron to open the full row when available.
Hover over a browse row to reveal paging arrows centered on the artwork,
not the captions. Poster rows fit around a 144-point preferred width at
the default display size, with 20 points between posters.
Click an arrow to move one page, or scroll horizontally with the trackpad.
Rows snap to the leading card after scrolling. Movie
and episode cards in Continue Watching reserve the same artwork and caption
space. Select a Live TV channel and press Return to watch it. Right-click
a download for the actions available at its current stage.

Search shows **Discover** before typing for eligible online profiles. Browse
Trending, Popular and Upcoming movies and shows, filter by library availability
or hide watched titles. Discover loads more titles as you approach the end
of a row or grid. If a request fails, choose **Try again**.
**Settings > App navigation > Show Discover in Search**
turns off both these feeds and Seerr search, leaving library search and Recently
Added. `DiscoveryBrowseKit` shares paging, filtering, public metadata fallback
and live library matching with iPhone, iPad and Apple TV. Only verified copies
open library playback. A title's Seerr status alone cannot authorize playback.

Catalog cards keep their availability mark when labels or watch indicators
are hidden. Binoculars mean the title isn't in your library, a plus means
you can request it, and a clock means it's already requested. The card
announces the same status. Rendering a row doesn't make per-title permission
requests; Seerr checks permissions again before submission.

With Seerr connected, open an individual result to check
status or request a title. Beside Play, **Season Requests**
opens a list of missing, requested and available seasons. Open a library
season to check for missing episodes. **Downloads** opens a separate list
of seasons you can save on this Mac. Choose **Download All** for the show,
or open a season to download that season or individual episodes.
Both sheets use the top-left button or Escape to return from a season
to the list, then close the sheet. Refresh stays at the top right of Requests.
The request icon disappears when there’s nothing left to request or track.
Expand an account in Settings to sign in again, remove it or choose available
movie and TV defaults. Server permissions determine the choices. Multiple
accounts prompt for a destination unless you select a default.

**Recently Searched**
saves only titles and people opened from results on this Mac, not typed queries.
It follows the current profile, accounts, library access and discovery identity. Reopening a selection
moves it to the top. **Clear** removes the profile's recent selections and
returns keyboard focus to Search. Search keeps the query,
results and open detail when changing sidebar destinations, and rechecks access
when a library is hidden. A studio name finds credited movies in enabled
libraries, even if the name isn't in the title. Indexed share results can
appear immediately while remote searches wait for a pause in typing.
Mac ranks each completed source with the same rules as iPhone, iPad and
Apple TV while slower sources finish. For missing spaces and typos, Mac uses
visible Recently Added and Continue Watching titles as hints, not a full library scan. The system
dictionary can also suggest a spelling. Only server-confirmed matches appear.
Filter mixed results by media type or **Cast & Crew**
without repeating the search. Select a portrait in Search or on a detail page to see
**Known for** and any biography the server supplies. Select **More** to read
a long biography. Library credits also appear in role rows, such as Writer
or Producer, when the server identifies a distinct set of titles. Credits use each
server's own person IDs, not a name-only match across accounts. Credits
without a person link keep the same portrait and text contrast but aren't
buttons.
A series opens on the season from Continue Watching
when available. Click an episode to play or resume it. Use its ellipsis menu
for **Start Over**, episode and season details, and download actions.
Episode captions sit below the widescreen still. Returning from playback
keeps the selected season and row position while watch progress refreshes.
Right-click a season tab to download that season without switching tabs.
For eligible movies and episodes, right-click a card to start, pause,
resume or remove the selected download.
**Movie & show details > Season picker** is saved per profile on this Mac
without changing other devices. **Tabs**
scroll across the page by default. **Menu** lists all seasons, and **Adaptive**
switches to the menu when the tabs don't fit. With only one choice, **Menu**
shows a plain season heading. Right-click it for season actions.
Season tabs match the hero Play button's height and font. The season
menu shares the media row heading style and spacing. Detail
content starts at the rail inset.
Right-click an episode for **Mark Watched Up to Here**.
This updates unwatched episodes through that card on the selected server only.
It isn't available with tracker-only history. **Refresh Metadata** queues a
server refresh from the context menu of a supported library title or episode.

The Watchlist remembers its sort order and media filter
for each profile. Renaming the Watchlist row in Edit Home also changes
the sidebar label and page heading. Clear the row name to restore Watchlist.
Settings shares one background across its sidebar and controls. The
active profile appears below search. Use its menu to switch profiles.
Watching, Personalization and Connections follow the shared category order.
Manage Plozz groups Profiles, iCloud Sync and Metadata Providers. Only available
pages appear. Playback follows the same section order as iPad and Apple TV:
resume options are separate from seeking, and audio includes song identification
and the device's lossless audio preference. Control-Tab and
Control-Shift-Tab cycle through them. Back and Forward (Command-[ and
Command-]) revisit pages and tracker accounts. Press Command-F to focus
sidebar search. Use the arrow keys and Return to reveal a control without
changing its value. Command-[ returns to the same results.
Queries stay in memory and are discarded when leaving search or switching
profiles. Only controls available to the current viewer are indexed.
Enabled switches follow the Mac system accent. Buttons retain the app theme.
The Watchlist row, See All grid and sidebar share the viewer's live list.
When a saved movie or series has no artwork, Mac can look up a poster by
catalog ID or title and year. The binoculars still mean no library copy was found.
Returning from Details refreshes the grid after a confirmed change without
resetting its sort or filters. The list and hero actions share one request
per account until refresh. When both Watchlist sources are off, non-Plex heroes use
the individual title instead of downloading all favorites.
Hosted tests use isolated accounts. Use `offscreenWindow(size:)` for bitmap
captures and pointer checks. Reserve visible windows for focus, fullscreen
and compositing. Window-chrome tests mount the real SwiftUI scene.
Subtitle settings preview the same primary and secondary lanes as video;
Live TV inherits the library style unless a separate style is enabled.
On macOS 26 and later the video controls use native Liquid Glass. Earlier systems
use material, with an opaque alternative for Reduce Transparency. Transport,
subtitles, audio and playback options share a centered bar up to 624 points wide.
The 120-point volume slider stays at the top, collapsing to a speaker button when space is tight.
Dragging anywhere in the volume control, including the speaker and padding,
adjusts the volume without moving the window. Once a drag reaches the slider,
moving past either end holds the volume at that limit until the pointer returns.
The entire sound capsule, including Picture in Picture, is excluded from title-bar dragging.
Drag the video or its black bars to move the window. Click to play or pause,
or double-click to toggle full screen. Controls and open drawers keep their own gestures.
Windowed playback uses the selected video's display aspect ratio when you press
Play, falling back to its pixel dimensions. If neither is known, the window
waits for the stream's geometry. The first display size is applied immediately;
later changes and the return to browsing animate unless Reduce Motion is on.
Turn off **View > Lock Window to Video Aspect Ratio** to resize freely.
The choice is saved per profile. Closing playback restores the browsing window.
The top-left **×** closes playback, not the window. Windowed video keeps the
standard window controls beside it. Full screen uses the system's top-edge reveal.
Click the title for Info and the available Chapters, Cast, Episodes, Playlist
and Continue Watching tabs. Info stays visible even when all five optional
tabs are off. The header and Info use the same spoiler-aware 16:9
image without a progress overlay. If the first image fails, both try the
remaining artwork for the playing source. Cast uses larger portraits with tighter
spacing and up to two lines for names. The player loads library details on demand, not on every playback
start. Select a Cast portrait for a biography and other playable credits.
Opening a person does not switch playback. Continue Watching uses the same cards, artwork, labels and playback
details as Home, fitted to the drawer. The open drawer follows Home as each
server responds and removes unavailable copies. It loads history separately
when Home does not supply it. Choosing a card here always plays it.
Episode and resume choices go through the owning account and the usual
version picker. Settings > Playback controls which tabs are shown.
The drawer keeps the same height and margins across tabs. The Info image
fills the content height, with playback actions aligned to its bottom edge.
Continue Watching fills that same height with artwork and any enabled labels.
Only the hovered, pressed or selected label is highlighted. A menu replaces
the tabs when their labels don't fit.
With no other tabs, Info is a heading. Only the shelf contents crossfade.
Reduce Motion switches immediately. Hover highlights interactive controls
and playable cards without moving the click targets. The pointer hides with
the controls over the active video and returns on movement or window change.

In a supported movie or TV library, choose **Playlists** in the toolbar,
open a playlist and play a member from its detail page. The player keeps
server order, including repeated entries, and loads additional slots as
needed. Playlist order takes precedence over episode order. **Autoplay next
playlist item** is independent of both episode autoplay and tab visibility.
Cancelling a version choice when switching titles keeps the current video,
playlist position and open drawer intact.

With auto-hide enabled, video starts with the controls hidden. Move the
pointer to show them. The delay applies on resume and, if enabled, on
pause. Reopening or using the controls gives at least
four seconds after the last interaction. An open drawer or menu keeps
the controls visible.

When **Identify songs** is enabled, a confirmed match on an eligible
decoded video stream adds a separate album cover beside the title. Click
it and use the external-link menu to open the matched Apple Music track
when available or search other music services. The player uses decoded audio, never the
microphone. Downloads, local files, Live TV and remote-bypass streams do
not start recognition. See [song identification](../FeaturePlayback/README.md#responsibility)
for the shared matching lifecycle and Mac App ID service requirement.

Repeated skips update the timeline immediately and combine pending requests
behind one engine seek. On macOS 26 and later, a seek that reveals hidden
controls starts before they redraw. On the native AVPlayer path, the first
clock update after the command reveals the transport without waiting for
the seek to finish. Other input can reveal it immediately. After first use,
auto-hide keeps the header and menus mounted but removes the timeline
and its clock subscription. The video timeline and volume use the small
native slider style. The dock's seek target is 32 points tall; the expanded and video
timelines keep a 28-point target. Dragging seeks on release. When the timeline has
focus, arrows and accessibility adjustments move one second at a time.
Album and playlist headers use the same button styles as the Home hero.
Play keeps its label when space is tight; Shuffle switches to an icon.
Each music library opens on **Home**. Recently Played combines songs, albums
and playlists in listening order, newest first, when the server supplies
history. Click a song to play it or an album or playlist to browse its tracks.
The shared Music landing model also loads Playlists, Albums and Artists.
Reopening the last music library for an active account shows its previous
rows while they refresh. This snapshot stays in memory and is dropped when
the viewer changes or the account is retired.
The other tabs open the full catalog, and Search stays scoped to this library.

The music player floats above the bottom of the content pane, clear of the
sidebar. Playback buttons respond to a press, not a hover, using the iPad
player's spring animation. Hover over the thin line below the song or focus it with the keyboard
to see elapsed and remaining time. Press or drag anywhere on the line to
enlarge it and preview a position. Use Option-Command-Left or Right for the previous or next song.
Previous restarts the current song after three seconds; earlier it steps back
without wrapping past the first song. Repeat cycles through All, One and Off.
Repeat One replays the same song when it ends but still allows manual skips.
Repeat All starts a fresh pass at the end, reshuffling if Shuffle is on.
With Repeat off, the final song stays ready to replay with the edited queue.
Selecting the current song opens Now Playing without restarting it.
Choose **Playback options > Appearance** in either player, or go to
**Settings > Music player**. Match App Theme uses album
colors when Gradient Backgrounds is on and the app's solid background otherwise.
Artwork, Black, Dark and Light override that choice for Now Playing only.
The dock keeps the app theme. Each profile remembers its own choice.
Click the speaker for volume or
**AirPlay** beside it to choose an output in the macOS route picker. For songs
that use the software decoder, select the Mac's output in Control Center > Sound.
**Playback options** (the ellipsis) lets you open the linked album or artist,
clear upcoming songs or close the player. Interval skips remain available for video.
In narrow windows, Shuffle, Repeat and Lyrics move into that menu.
Click the artwork to open **Now Playing** (Option-Command-N). Click the song
title in either player for **Go to Album** or **Go to Artist** when the
server provides those links. Browsing does not interrupt playback.
Use the bottom-right buttons to show Queue or Lyrics. Switching between them
crossfades the panel without moving the artwork or playback controls. Select
the same button again to center the artwork. Press Space to play or pause and F to toggle
full screen. Pausing shrinks the cover without moving the controls.
The top-left X returns to browsing without stopping music. If Lyrics was
open, expanding the dock restores it. Closing Lyrics or choosing Queue
turns that off for the current profile.
The cover travels between the dock and Now Playing using the iPad player's
spring and fades. Previous and Next use the same arrow animation as iPad.
Reduce Motion skips these animations.

Music, videos, local files and Live TV also use macOS **Now Playing** for
system media controls. macOS decides where these appear. The card follows
the current title, playback position and artwork when available. Music
offers Previous and Next according to the queue and Repeat. Live TV has no
seek controls. Closing playback clears the card.

**Lyrics** (Option-Command-L) follows the current line using the same timing
as iPad. Nearby lines stay sharp; hover or focus a distant line to read it,
then click to seek. Plain lyrics scroll manually. The Mac
requests lyrics from the song's own server only while the panel is open.
If the server lacks timed lyrics and **Look up synced lyrics** is enabled, it can
send the song's title, artist, album and duration to LRCLIB. The setting applies
to all profiles on this Mac. Plain server lyrics remain available if no synced copy is found.

While a song loads, the list stays interactive. Selecting another song stops
the previous one immediately and replaces the pending request. The dock stays in
place, slides changed metadata into view and keeps the last cover from the same
account until the new artwork resolves. If a playlist omits a cover, the player
checks the song's playback details. The cover and background share that image.
Use **Playback options > Cancel** to cancel a pending selection.
Open **Queue** (Option-Command-U) to jump to a song, clear History or Up Next
independently, or toggle Shuffle. Use the arrow keys to select a song, Return
to play it, and drag or use Option-Up or Option-Down to reorder upcoming songs. Escape
closes the popover. Turning off Shuffle restores the original order, including
insertions but excluding cleared songs. Moving a song while shuffled only
changes that shuffle. Edits keep the current song, position and pause state.
Starting video or Live TV stops music but keeps the edited queue and position
in memory. Choose **Resume Music** after leaving video to continue the same
song. Music never restarts automatically. Closing the music bar, switching
profiles or losing access to a queued library discards the queue.
Video playback prevents display sleep until paused or stopped. Original-file
downloads show progress when the server supplies a length. Downloaded episodes
follow spoiler changes during playback. With tracker-only history on, a download
uses the current profile's matching tracker progress or starts at the beginning.
Turning it off restores the saved local position. Resume rewind applies after
that choice. With local history active, finishing a download clears its local
resume point and marks it watched. The current viewer's durable watch queue
reconciles playback with eligible sources and trackers when online; a local
write does not confirm delivery. Autoplay from a download stays in the same
account's downloaded episodes, skips missing files and alternative versions,
and never falls back to streaming.

In Downloads, click a show once to see all its saved episodes under season
headings. **Edit** on that page selects files across seasons of that show.
Click a movie or episode to open its details. **Play** uses the selected
saved copy when complete, including in Offline Mode. The **…** menu and
right-click offer playback and transfer actions without opening the title.
Opening a page and going back use the same transition as title pages.

The gear opens **Download Settings**, even when the library is empty.
The transfer summary uses the iPad group surface over the page background.
It shows the speed limit, measured speed and estimated time remaining when
known. Use **Pause All** or **Resume All** there.
The page’s **More actions** menu contains **Cancel Active** and **Remove All**. The download
picker groups episodes by season and initially selects one version per
episode. Use the checkbox to include or skip an episode, or open its row
to choose individual versions. Each selected version is a separate file.
The picker shows the file count, estimated size and available space when known.

**Settings → Downloads** controls confirmation, quality, metered connections,
Low Data Mode, speed and notifications for the current profile. Speed limits
apply per account. Mac file transfers can continue while the window is inactive.
On a movie or episode page, open the completed download's checkmark menu
and choose **Remove Download** to remove just that version after confirmation.
Artwork can appear while a transfer is queued or running. Opening Downloads
rechecks saved images. When online and allowed by the download network policy,
Plozz repairs missing or damaged artwork without downloading the media again.
Clicking a completion notification opens the saved item, season or show in
Downloads, even in Offline Mode or when the sidebar shortcut is hidden.
It uses the normal profile unlock flow and never starts playback.
After a pause or relaunch, HTTP files resume only when the server validates the
saved representation and byte range. Otherwise the transfer must restart.
Network shares use the transport cursor and support Original only. Managed
servers use the [shared quality and track rules](../MediaDownloads/README.md#download-quality-and-tracks).
Offline Mode is device-local. It pauses transfers and sync and limits browsing,
search and playback to completed local files. **Go Online** restores server access.

The active library owns a memory-only artwork cache with a 128 MiB decoded
cost limit. Requests share work by URL and pixel size. Up to six loads run
concurrently; ImageIO prepares thumbnails off the main actor. Switching
profiles or servers retires the cache and cancels outstanding requests.
Network-share cards read catalogued image files through the shared artwork
loader, without opening playback or stopping a scan. Local posters precede
remote fallbacks unless the viewer prefers online artwork. Removing a share
or replacing its credentials cancels its reads and clears its cached images.
Search and other media grids reserve poster slots at the selected density
while the first results load. Partial results stay visible as more arrive.
Cards use the shared neutral loading surface until artwork resolves. Only a
missing or failed image shows a fallback, with a spoiler-safe title when
the card has no other label. Newly decoded, visible posters fade in over
their placeholders. Warm cache
hits and Reduce Motion skip the fade. Only the picture transitions, not the
playback overlay or a loaded Home hero. Continue Watching measures contrast
off the main thread using the already decoded logo and background.
Libraries without a cover use the shared poster collage layout. Two covers
can be prepared concurrently, using up to six posters from the first 18
items per library. The result is a single bitmap scoped to the profile,
account, credentials, server user and library.

## Testing

`MacCustomRowEditorTests` drags mounted Home rows and their sources, cancels a
drag with Escape and checks saved order after a profile switch. It also checks
the shuffle switch, pin controls and source preview. `MacSettingsPolishTests`
exercises the native reorder handle and its VoiceOver actions.

`MacTrackerTests` drives the MDBList review sheets with an in-memory tracker
and a loopback Jellyfin server. It checks confirmation and readback in both
directions, including cancellation and switching viewers before approval.

Run the **PlozzMac** scheme's tests on My Mac. `MacLibraryTests` exercises
managed adapters against fixture responses without contacting a server.
`MacSetupPresentationTests` captures AppKit-hosted onboarding, Home, library
grids, details, Watchlist and search at 760×480 and 1240×800 in both appearances,
plus the native Settings window. It opens identically named libraries from
two accounts, types into native search, measures card widths and the trailing
preview in each rail style and checks the hero fade, pointer pause and automatic paging. Inspect the
XCTest image attachments for layout and contrast. The tests decode the
fixture QR and measure the combined action bounds. Never use genuine pairing
data, server addresses or account details in these attachments.
The Home and Detail hero geometry checks use Reduce Transparency and wait
for the rendered Play button at 760×480, 1240×800 and 2300×900 in both
appearances. Play and Resume contrast and menu hit targets are checked in
key panels using composited captures. AppKit's cached bitmaps can omit
Liquid Glass, and forcing SwiftUI's active appearance does not activate
the window's glass. For additional player
captures set `PLOZZ_CAPTURE_PLAYER_GLASS=1` in the `MacPlayerChromeTests`
host. Only the test process's own synthetic fixture windows are captured.
`MacHomeBrowseTests/testCompositedMultiviewDisplaysEveryPictureThroughLayoutChangesAndExit`
checks the video bars in every pane, including after expanding, restoring
the grid and returning to one channel. It needs an active display.
`MacSetupPresentationTests/testLiveGuideTunesSecondaryServerAndImportedPlaylistWithoutChangingAccounts`
also runs a Jellyfin channel and an imported IPTV channel together. Both muted
players must advance before switching control and closing the server tuner.
The hosted media-link and setup tests deliver synthetic URLs through AppKit
to the SwiftUI main scene. They check the widget's actual playback account,
PIN admission and pairing consent, not which installed app macOS opens by default.
`testWidgetPreemptsUnreadStartupNotesAndRejectsRetiredViewerLinks` starts muted
playback over synthetic startup notes and checks that the unread sheet returns
after playback. It also checks a pending resume decision after PIN protection
and an old link when another viewer has the same Continue Watching card.
`testSignedWidgetSnapshotQueuesBeforeRestoreAndRevokesOnPIN` requires a signed
Mac test host. It resolves the app and embedded widget's signed App Groups,
publishes into a unique test directory there and reads it with the widget
timeline code in the host. It checks a tap queued before session restoration
and rejects stale writes and taps after PIN protection. It never replaces
the installed viewer's snapshot or requires a desktop widget.
`MacHeroBadgeTests` clicks each family guidance row after retry and verifies
the selected section's text. `MacSeriesTests` checks the rendered Watched
badges and plays from the saved position when a server rejects one episode
in a batch. `MacMediaLinkPlaybackTests` checks paused seeks
in both directions across preview clips using the decoded frame's source
timestamp, not just the requested offset.

`MacHeroPlaybackTests` checks decoded frame timestamps and advancement after
resuming a verified catalog match. It also holds verification across a slide
change to check that the old Resume action cannot appear on the new title.
It opens Quality on Details, plays a muted local fixture
at a custom limit, then checks that a fresh request uses the profile limit.
`MacSetupPresentationTests` changes quality while paused and checks that
canceling an invalid bitrate or applying a valid one preserves the saved defaults.

`MacPlaybackTests` mounts the player in an AppKit window and sends key events,
waiting for actual fullscreen notifications. Its five-cycle workload uses the
silent 1080p fixture, zero volume, engine first-frame readiness, clock advance,
a ten-second seek and player release. These are in-process measurements,
not launch times, display latency, or an iPad comparison. Peak RSS includes the
entire test host. Use the same optimization level and hardware when comparing.

For a real download restart, build **PlozzMac** for testing. In a copy of the
`.xctestrun` beside the original, set `PlozzMacTests.EnvironmentVariables.PLOZZ_MAC_DOWNLOAD_RUN`
to a fresh UUID. Run each `PlozzMacTests/MacPlaybackTests` selector alone with
`xcodebuild test-without-building`, parallel testing off and separate result bundles:

1. `testPrepareActiveAndPausedDownloadsForProcessExit` leaves a loopback transfer
   in flight and another manually paused. Let the test host exit.
2. With the same manifest, run `testRecoverDownloadsAfterProcessExitAndPlayOffline`
   or `testOfflineRestartDefersInterruptedDownloadsUntilOnline`. Use a new UUID
   and repeat step 1 to check the other startup mode.

Recovery rejects the producer PID. It checks validated byte ranges, explicit
resume for the paused item, file contents, muted offline playback with the
listener stopped, and isolation from a second profile on the same account.
Only synthetic catalog data crosses processes through the shared
[disk fixture](../MediaDownloads/README.md#restart-and-offline-playback-validation);
each host recreates the account in memory. This does not test Keychain or a
forced system termination. Without the UUID the selectors skip.

`MacSetupPresentationTests/testDownloadedEpisodeKeepsSelectedVersionAndHidesSpoilersOffline`
checks subtitle retrieval for the selected file when another version appears
first. With the server stopped, it switches between two saved languages and
checks the rendered lines and gaps across paused seeks.

`MacPlaybackTests` also checks Hebrew text and primary PGS subtitles without
pausing or seeking. The silent `caption-changes.mkv` is a synthetic black
640×360 video with a yellow 128×36 bitmap on the left at 2 seconds, right at
4, clear at 6, left at 8 and clear at 12. Both tests sample the mounted
overlay at 3, 5, 7 and 9 seconds, then turn subtitles off during the last
cue and check again at 10 seconds. These captures verify caption pixels,
not the underlying hardware video layer.

`PlaybackComparisonTests` uses the same muted 1080p file in five fresh players
on Mac, iOS and tvOS. Run `testMutedHDPlaybackAndBidirectionalSeeks` in the
hosted Debug tests with `SWIFT_OPTIMIZATION_LEVEL=-O` and parallel testing off.
For the Mac control, run `testMutedHDPlaybackWithDirectEngineSeeks` in a separate
test process. Both mount the full player offscreen and log the auto-hide delay;
only the control bypasses `MacPlayer.seek` and its controls reveal. Mobile uses
the engine adapter, not the touch transport's 200 ms coalescing window.

Each HD cycle seeks to 11, 3, 24 and 7 seconds. Compare only runs with matching
`fixture`, `decoder` and `route` on every cycle. A software presentation path
can still use a hardware decoder. For a separate libavcodec control, run
`testMutedSoftwarePlaybackAndBidirectionalSeeks` on both targets. It uses
the eight-second 160×90 MPEG-2 fixture and seeks to 4, 1, 6 and 2 seconds.
Both comparisons turn off upscaling. Never pool the two workloads.

`PLAYBACK_COMPARE` reports `frame`
at the first ready decoded picture, `seek` at a decoded picture within half a
second of the target, and `advancing` from the command through another quarter
second of decoded video. `returned` measures the seek call, and `frameWait`
measures the remaining wait for the target picture. Neither alone represents
the user-visible seek. The transport clock must also land and advance. Native
samples use AVPlayer video output mapped to source time. Software samples use
frames queued after the renderer flush and due on the presentation timebase.
Neither measures physical display latency. Keep first and warm starts separate,
report unavailable counters as such, and distinguish Designed for iPad on Mac,
iPad Simulator and physical iPad results.

### Live Mac playback

Use only dedicated test accounts authorized for playback history updates.
Under the [shared build lease](../../docs/apple-maintenance-windows.md), build
`PlozzMac` for testing on My Mac. Have the authorized loopback launcher supply
`LIVE_RUN`, a temporary copy of that build's `.xctestrun` with the broker
environment set. Use a fresh private result path:

```sh
set -eo pipefail
xcodebuild test-without-building -xctestrun "$LIVE_RUN" \
-destination 'platform=macOS' -resultBundlePath "$RESULT" \
-parallel-testing-enabled NO -collect-test-diagnostics never \
-only-testing:PlozzMacTests/MacPlaybackTests/testLiveJellyfin \
-only-testing:PlozzMacTests/MacPlaybackTests/testLiveEmby \
-only-testing:PlozzMacTests/MacPlaybackTests/testLivePlex \
-only-testing:PlozzMacTests/MacPlaybackTests/testLiveCombinedHomeSearchAndSecondaryPlayback \
2>&1 | awk '/^MAC_LIVE /'
xcrun xcresulttool get test-results summary --path "$RESULT" |
  jq -e '{result, passedTests, failedTests, skippedTests},
         (.result == "Passed" and .passedTests == 4 and .failedTests == 0 and .skippedTests == 0)'
```

The launcher supplies `PLOZZ_MAC_TEST_BROKER` to the test host for one run,
with separate single and `combined/` routes for each provider. Without it all
four tests skip. Never put credentials in a scheme, log or source file.
Keep the result bundle private. Check its four verdicts and report only
`MAC_LIVE` summaries, not raw logs, account identifiers or media details.

Expect 12 muted, offscreen video cases: MP4 and MKV on each server alone
and with all three connected. Each server needs both formats among the first
120 titles of its first three movie libraries. Each case verifies the decoder,
pause, seeks to 22 and 5 seconds, resume, then a 480p limit and return to
Original. Both changes must keep the account, file and position and advance
video. `converted` reports actual transcoding, not just a quality selection.

`skipped=` identifies unavailable music or automatic routing samples without
skipping the required video checks. A same-server resume does not prove a
server switch. For deterministic cross-server history coverage, run
`MacHeroPlaybackTests/testMergedHomePlaysLocalCopyAtRemoteHistoryPosition`.
These tests do not replace visible fullscreen, input or scrolling checks.

`MacPlaybackTests/testLiveScopedSources` checks a comma-separated selection
in `PLOZZ_MAC_TEST_SOURCES`. Run each source alone and repeat with all connected.
Set `PLOZZ_MAC_TEST_FORMAT` to `mp4` (default) or `mkv`. Each video must use the
selected account, play through the expected demuxer and advance after seeking.
Subsonic plays a track instead. This is sequential playback in one viewer, not
simultaneous live tuners or a quality-switch test.

Run `MacPlaybackTests/testLiveJellyfinAndEmbyAdvanceTogetherAndStopIndependently`
separately with the broker's single-server routes. It mounts two muted, offscreen
Mac sessions on distinct servers and checks advancing decoded pictures in three
common intervals. It closes the MP4 player, checks two more intervals on the MKV
player, then repeats with the servers swapped. Both fixtures need native video
output. This checks concurrent on-demand playback, not live TV tuners or a
multi-window feature in the app.

Use the same one-run broker. Jellyfin, Emby and Plex use their `combined/`
routes. For `smb`, `nfs`, `webdav`, `ftp`, `ftps` and `sftp`, return the
[scoped share configuration](../../docs/provider-playback-tests.md#private-broker-contract)
at the source name, rooted at a small read-only fixture folder. The test browses
up to twelve folders without indexing them. `subsonic` requires a base URL and
test login. `silo` requires a base URL, device ID, username, profile name and
fresh test token pair; the broker must revoke its session after the run.
Never reuse a household session. Missing fixtures are not passing coverage.

For a read-only combined search, run `MacPlaybackTests/testLiveCombinedIndexedShareSearch`
with `PLOZZ_MAC_INDEXED_SEARCH=1` and the one-run broker. Supply `webdav`
rooted at a single approved movie folder (at most 12 directories, 30 entries
per directory) and `combined/` routes for Jellyfin, Emby and Plex that contain
the same movie. This authorizes searching those test servers by the indexed
title. The test checks the local result before remote completion, cancels,
then repeats and verifies each server's copy by ID. It runs without a window
or playback. Disable log mirroring and keep only the `MAC_LIVE scoped`
timings and verdicts; never export the query, title, paths or account details.

### Separate music and scrolling workloads

`testLiveRapidJellyfinMusic` and `testLiveRapidPlexMusic` use the first six
songs of a twelve-track request. After starting song index 2, they select
3, 0 and 5 with 50 ms between requests. As in the
[mobile music workload](../../docs/performance-lab.md#authorized-real-music-transitions),
discard the warm-up and compare five samples. Timings start at the first
selection. Mac checks the outgoing rate immediately, rather than polling
it after all three selections. Readiness requires the correct native item;
playback must advance past 200 ms and another 300 ms over the next 500 ms.
The mounted Songs regression separately holds the first two lookups and the
outgoing stop acknowledgement. The new song can start while reports remain
ordered on the server.

The scroll test needs a Jellyfin movie library with at
least 90 posters. It drives a mounted grid and Home rail, reporting travel,
decoded artwork, cache lookups, process CPU and display-link callback gaps.
These gaps do not measure GPU presentation or guarantee a frame rate.
