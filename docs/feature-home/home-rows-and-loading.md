# Home rows and loading

[Home task map](../../Sources/FeatureHome/README.md#where-to-look-first)

On iPhone and iPad, the hero and rows replace their placeholders in place.
There is no page-wide content fade. A profile switch can still reveal Home
from behind the picker, and individual artwork can arrive independently.

Both shells construct Home from prepared memory only. If the profile's files
are cold, the existing Home load prepares the rows, hero and exposure history
off the main actor before fetching providers. It checks authorization and load
ownership again before publishing. The active reader retains its prepared values
if another profile evicts them from the shared cache, but respects later writes
and clears for its own profile. Both shells seed the hero from the prepared
lineup before live curation. If the first refresh fails, restored discovery rows
remain visible; Continue Watching still waits for live data.

On tvOS the shell owns the Home model. Replacing it restarts the screen's tasks
even when the new profile has identical row settings. If tracker history changes
during the first load, its observer retries the request under the new history
revision, subject to the same authorization and cancellation checks.

## Upcoming

`UpcomingFeedLoader` builds the personal release agenda from the active profile's
authorized accounts, resolved universal watchlist and own Seerr requests. It reads
watched series across paged provider libraries, including caught-up shows, and
uses the complete Resume/Next Up feed to include a first unfinished episode and
history missing from a series container. It omits optional parent-recency reads,
not feed membership; Upcoming orders by release date rather than playback recency.
Ordinary Continue Watching keeps its existing recency enrichment. Shows qualify
through viewing history, watchlisting, or a personal request; untouched library
shows do not qualify. Movies come from Continue Watching, the watchlist, and
personal requests. Overlapping interests merge into one release and remain
independently filterable. The household request list is never used. Seerr is optional.
Sources with no movie, series, or mixed video libraries do not contribute viewing
history or history failures. Live-only IPTV and music-only catalogues can still
contribute watchlisted or personally requested titles. Library discovery failures
remain failures rather than being mistaken for a successfully empty catalogue.

### Dropped shows

Drop Show (in every title menu for a series, season or episode) hides that
show from Continue Watching, Next Up, Upcoming, the Home hero, Top Shelf and
widgets. It stays in the library, search and watch history. `DroppedShowsModel`
owns the profile's decisions; Home filters at read time, so Undrop Show restores
the cards immediately. Finishing an episode of a dropped show undrops it, as
does a server-reported watch (from any app) well after the drop.

Decisions sync across the profile's devices (`droppedShowsV1`, its own zone)
and to every connected tracker with a Dropped list: Trakt, Simkl, AniList and
MyAnimeList. When records disagree, the newest decision wins.
`DroppedShowTrackerSync` reads each tracker's list, takes in changes made there
since the last pass, then makes the tracker match. Simkl gives no dates, so its
changes count from the last pass. PublicMetaDB's tracker connection only
reports playback, so it is not synced.

Upcoming hides automatically when the active profile has no eligible movie or
series library, saved show/movie, or configured Seerr connection. This is a navigation
default, not a content restriction: explicitly showing Upcoming in the navigation
arranger overrides it, including for live-TV-only profiles. Library discovery
failures retain remembered libraries; an unresolved media server keeps the tab
available rather than treating an outage as an empty catalogue. Empty release
results never determine navigation visibility.

On iPhone and iPad, each enabled Upcoming Home row with an eligible source and
selected categories reserves its own card layout while the feed loads. A row
can fill from partial results without turning the other filters into empty
messages. A completed row with no matches shows **No upcoming releases** in the
same space. Dismiss applies to that row's empty message only. A failed feed
with no matching cards offers Retry for Upcoming, not a reload of all Home rows.

An empty agenda briefly explains which shows and movies appear, mentioning requests
only when Seerr is connected. A failed initial refresh offers Retry instead of
claiming there are no releases. Filters and hidden titles have their own empty state with the
corresponding reset or restore actions. These states are shared by TV and mobile.
Feed scope versioning invalidates older movie-only watchlist/request snapshots.

Dates come through the existing metadata providers: TVmaze/TheTVDB episode
listings, AniList's next episode, and regional TMDB movie release events. A
calendar query has a separate cache identity and cannot replace the detail
page's next-episode record with yesterday's episode. No announcement is treated
as proof of library ownership or playability; cards open existing title details.
Movies have one entry, on their first announced digital release date in the
device region. Theatrical, premiere, broadcast, and physical-disc dates neither
create cards nor substitute for an unknown digital date. Later digital entries
do not reintroduce an already-released movie. Movie dates are omitted when no
device region is available. There are no release-type filters or repetitive
movie-release labels; episode cards retain season/episode information.

The current window is 30 days back through 90 days ahead. TV displays Today
onward, omitting past days from both the agenda and calendar selection. It starts at Today
on the month grid. Today-onward
eligibility also determines TV empty and retry states, so historical releases
cannot suppress them.
Date headings use Today, Tomorrow, and (in mobile history) Yesterday; other dates
include the weekday and month, adding the year when it differs from the current year.
Phone and tablet retain scrollable history, with
native date-target scroll positioning keeping Today in place when progressive
results insert older dates. The final date occupies at least
the viewport height so any selected date can align below the native toolbar without
being clamped to the bottom of its history.
On mobile, Today holds entry into history until a deliberate 432-point pull,
capped at 85% of the usable scroll viewport height so release stays reachable
on phones and smaller windows. The elastic curve requires 1.2 times the original
finger travel for the same deflection.
A continuous rubber-band curve gives the agenda visible initial movement and
progressively stronger resistance, reaching up to about 75 points before release.
The entire agenda moves together; artwork, row spacing and date geometry are
not distorted. Seven distance milestones deliver increasingly strong weighted
haptics, followed by one distinct pop at the release threshold. Holding still
or retreating within that pull does not repeat the milestones; returning fully
to Today rearms the next pull. Feedback follows distance, not touch pressure.
After the pop, a short spring releases another 24 points of stored tension while
finger tracking continues 1:1, including reversals. Neither resistance nor
snapping reattaches mid-gesture. A shorter pull springs back to Today, and
momentum cannot bypass the unreleased boundary from the future side.
An approach from later dates stops at Today, including while the finger remains
down and during fast momentum. That gesture cannot unlock history: lift and
start a new deliberate pull from Today. Further travel against the stop is
discarded so reversing back toward later dates responds immediately. Arrival
feedback fires once, without repeating when the native target later settles.
Releasing within 48 points of Today also settles there unless it is a fast
pass-through fling. `ScrollTargetBehavior`
selects Today before native deceleration begins, using the actual release position
even when its projected destination is farther away. A moderate approach whose
projected destination is within the same range also catches Today.
Layout may query the behavior while the finger is down,
so movement invalidates that provisional choice. Only the release decision stays
fixed during deceleration; a swipe after tab reselection must remain free to leave Today.
There is no second per-frame scroll driver racing the scroll view's release. Native release velocity is
converted from points/ms to the policy's points/s.
Deliberate released pulls, ordinary future scrolling, existing history scrolling,
and calendar jumps remain available. Native outer-edge bounce is unchanged.
Mobile date sections keep their headers mounted in one stable date list, including
an empty Today, so changing the selection does not reparent sections or remove
the detent while scrolling through history or future dates. The final date reserves
enough height to align it at the top, including dates with no releases.
Poster grids remain lazy. Initial alignment
uses the selected date rather than an interim scroll-position report from layout.
The typed `ScrollPosition` relinquishes programmatic positioning when interaction
begins; an older date command must not move the viewport during the drag.
The page-scoped adapter observes native content-offset changes without replacing
SwiftUI's scroll delegate; VoiceOver and Switch Control scrolling bypass it.
Target selection exchanges locked value snapshots with the native adapter rather
than accessing UIKit from the nonisolated behavior. A held pull's return commits
that native target once, stopping deceleration, and animates an equal-and-opposite
additive translation of the agenda's content host back to zero. The viewport
bounds, native scroll-edge blur and scroll indicators are not animated with the
content. The compositor owns the spring, without per-frame SwiftUI updates or
moving the layout's Today anchor. A new touch converts the content host's current
presentation translation back into the native offset; navigation, relayout, detach
and app deactivation cancel the owned animation. Regrabbing a return preserves
its unbroken hold. Gesture setup recovers the touch-down position from native
translation when SwiftUI's interaction phase arrives after the first movement;
those initial points must not incorrectly classify a Today pull as history.
Lifting a re-touch without dragging resumes the interrupted return silently.
Every new interacting phase owns a fresh gesture, even when a touch interrupts
deceleration without a tracking callback. Tracking saves the visible origin,
not the recognizer's still-stale translation from the previous gesture. Released
displacements and targets never carry into the next touch.
A single shared selection
haptic fires when the return actually finishes, not when its model offset is
committed and not after a deliberate pop.
Positioning, calendar jumps, cancelled catches, and repeated layout callbacks do
not emit feedback.
Ordinary approach deceleration remains system-owned. Reduce Motion skips the
elastic animations and makes explicit date navigation nonanimated.
Reselecting Upcoming in native or opaque navigation animates its visible agenda
back to Today from either direction, including repeated taps after scrolling away.
The page issues one animated typed date-position command, not a competing native
offset animation or a second unanimated selection observer. Calendar input uses
the same animated handoff, including taps on the already-selected date after
scrolling away. A cancellable, latest-request-only task lets a newly inserted
empty date mount before issuing its scroll command. New user gestures cancel
pending date commands, and initial width alignment cannot overwrite navigation.
The latest selection replaces the previous scroll destination.
Interrupted
elastic motion is picked up at its rendered position before navigation begins.
The shell resolves the visible scroll owner before invoking this page-local reset; detail pages and
other tabs retain their usual scroll-to-top behavior.
Same-day, same-season episodes form one card without episode-title spoilers.
Filters are page-local; hidden titles persist per profile and also affect Home.
Media type lives inside Filters, rather than in a separate segmented control.
On the mobile Timeline, Calendar
and Filters remain in the native navigation toolbar while the agenda scrolls,
without a duplicate page title. The shared
active-profile Settings control sits separately to their right, both in the
Upcoming tab and when opened from a Home row.

On Apple TV, Upcoming pairs a fixed month grid with a
full-height list of portrait posters grouped by week. Each date appears once
in a separate column outside the focus highlight. Releases on the same day
sit closer together and share the same poster alignment. Rows scroll to the
screen edges while focused releases stay inside the safe area. The grid keeps every date in place;
the list skips empty days except the selected one. Select a date to focus its
first release or the next available release. Moving up or down the list updates
the selected date, and Left returns to it. When the month changes, the title
and dates fade in from below for a later month or above for an earlier one.
Weekday labels and controls stay put. Reduce Motion switches months instantly.
Filters sit beside the first week heading.

Mobile and Mac remember Timeline (the default), Week or Month per profile.
Mobile uses a leading toolbar menu and Mac uses a segmented picker. Month lists
every release as a compact portrait row with its title, release cue and known air
time. On iPad, portrait windows put the full-width month above the selected
day's releases. Wide landscape windows show them side by side. Week columns
never enlarge posters beyond the current card size.
Calendar dates use translucent fills over the page's normal gradient or flat
background on all platforms. All layouts use
the same filtered feed. On TV and mobile, calendar artwork follows the Home rows
preference, not Browse. Month days show one dot per release, up to five.

The partial-refresh footer applies to the entire feed, not the final date:
it preserves Retry when history, requests, or release-date lookups fail, even
when other sources supplied usable releases.
The tab shell keeps its appearance bridge inside `NavigationStack`, so UIKit can recognize the
stack and merge its inline-large toolbar into the iPad tab-bar line. Wrapping the
stack in that bridge's background breaks the merge even when the bridge is inactive.
Content insets belong to the agenda, not the scroll viewport. Content scrolls
behind the native toolbar using the system's soft scroll-edge effect on iOS 26+.
There is no additional material, gradient mask, or full-width background overlay:
stacking one over the native edge obscures rows and tints the page background.
The system owns the transition's blur and opacity; reduced transparency retains
the shell's existing fallback. On wide, regular-size mobile layouts with enough
height, a native month calendar sits beside the agenda and stays fixed while it
scrolls. Calendar in the toolbar minimizes or reopens it, returning the space to
the poster grid; this is page-local presentation state, not a saved preference.
Selecting a date scrolls the agenda without dismissing the side calendar.
The inline picker has no additional leading padding, so the visible poster-to-calendar
gutter matches the agenda's outer page inset rather than stacking both paddings.
Phone and narrow iPad layouts use the same native picker in a content-sized
popover anchored to Calendar; selecting a date closes that popover. Resizing
preserves the selected date and manual minimization, and widening dismisses any
open popover. TV uses native secondary glass controls
below the selected navigation chrome.
Upcoming date headings use the shared rail typography. Each date uses standard
poster cards with shared captions, artwork, and focus behavior. Mobile fits whole
columns to the actual agenda width after the calendar and shared page insets,
resizing the artwork itself while retaining the normal visible card gaps.
Compact layouts use Home's responsive poster sizes as the grid's starting point,
fitting three whole posters across standard-width phones instead of two oversized
cards. Smaller phones, density preferences, and wider windows retain responsive sizing.
Every date uses the same column widths, including sparse dates and partial final
rows. Release IDs remain the card
identity, preserving separate releases of the same title, episode captions, and
Hide title actions. Episode numbers or grouped episode counts appear in the
poster's subtitle, without extra containers or changes to the underlying
detail-navigation item. The Upcoming Home row uses the artwork cards
described below.

The TV test fixture retains the old timeline under `--capture-standard-agenda`.
In that fixture, a seven-day calendar sits above the date rails and scrolls away with them.
Initial entry focuses the selected day so the strip remains visible.
Week arrows browse across month/year boundaries without changing the agenda.
Choosing a date jumps to that date without filtering other releases, handing
native focus to the first release on or after it. If no later release exists,
the page returns to its header and focuses Calendar, with the chosen week visible.
The full month picker remains available and synchronizes the displayed week.
Week starts follow the system calendar; unavailable dates and week directions
are disabled. Calendar arithmetic preserves local dates across daylight-saving changes.
Both TV calendars mark selection with a subtle neutral background. The week
strip labels the current date Today instead of placing a dot against its lower
edge; the month picker retains its bold date and dot. Week arrows use the same
native secondary Liquid Glass style at rest and in focus, without a borderless
style overriding it. Their regular-weight SF chevrons use a tall, narrow profile.
The buttons trim spacing on the pointed side for optical balance, mirrored in
right-to-left layouts.
The selection background sits beneath the native control;
actual focus retains the much stronger native highlight and contrasting text.

The presentation hosts support `--upcoming-capture-fixture` (Upcoming) and
`--upcoming-capture-fixture --capture-home` (the production Home screen with
Continue Watching, Upcoming and Recently Added). These previews use sample
dates/history and public artwork, not a signed-in account; Home's hero is disabled.
Mobile previews mount the production `PlozziOSTabShell`, including its navigation
and appearance bridges, with a seeded feed loader rather than live release lookup.
`--capture-dense` puts five shows on one date and checks rendered poster spacing,
phone wrapping, and single/grouped episode captions.
`--capture-progressive` exercises centered initial loading, first publication,
and subsequent insertion of thirty days of history; Today must remain immediately
below the toolbar. Explicit phase gates separate loading, first-publication, and
completed renders, including when a shell refresh coalesces.
`--capture-thirty` instead places thirty uniquely numbered sample cards on Today,
reusing the fixture artwork. Its scrolled capture reaches the last card and the
following date; its minimized capture retains Today to compare the same date.
On TV, combine it with `--capture-many-days` to exercise horizontal traversal on
a busy date followed by Down/Up traversal through seventeen offscreen dates.
They also support
`--capture-scrolled`, `--capture-calendar` and
`--capture-selection` to exercise pinned controls, the real calendar presentation
and the appropriate inline/popover behavior after choosing a date.
`--capture-calendar-collapsed` checks hide/reopen, recovered poster width and date
retention, ending minimized. `--capture-calendar-resize` additionally checks the
narrow popover and its dismissal when returning to a wide layout.
Add `--capture-opaque` to the scrolled capture
to check the app's reduced-transparency fallback. Add `--capture-edge-comparison`
to save same-position native-window renders with only the system's top edge effect
enabled and disabled (`tmp/upcoming-edge-enabled.png` and `tmp/upcoming-edge-disabled.png`).
Add `--capture-landscape` to an
action capture to render a 1194-by-834 native test window with the sidebar collapsed;
this checks wide layout, not device rotation. That render is saved to
`tmp/upcoming-landscape.png` in the presentation host's data container.
`--capture-narrow` instead renders a 700-by-900 iPad window to
`tmp/upcoming-narrow.png`, exercising the compact-calendar fallback.

`HomeViewModel.upcoming` owns the shared feed. Profile, account, credential and
request-connection changes invalidate in-flight results. Viewing/watchlist
mutations and request attempts refresh the feed; foreground entry checks freshness
instead of invalidating a fresh result. The retained feed model observes watchlist
changes, cache restoration and request completion even when its tab is absent.
Request completion from a disconnected service is ignored. tvOS gates network
refreshes, not invalidation, on tab visibility. Opening
Upcoming reuses Home's existing work and data, checking freshness rather than
unconditionally restarting it.
An off-main, bounded disk snapshot restores releases across model recreation and
app relaunch before network work. Cache identity includes the profile, accounts,
credential revisions, server users, request identity/server, language and region;
process-local request-connection revisions remain runtime fences, not disk keys.
Authorization is checked before and after hydration. Artwork credentials are
removed before persistence and rebuilt through the current action handler.
Snapshots older than seven days are ignored; stale usable data remains visible
while refreshing, and successful empty responses replace prior records.
Initial loading is centered in the agenda viewport. Once cards are available,
refreshing does not add a spinner; recoverable source errors follow the cards
rather than displacing the first date.
Episode calendars and personal-movie loading run independently, publishing each
completed title while the rest continue. Calendar concurrency remains bounded;
returning and recently watched series are checked first without omitting older
or ended series. Same-scope changes finish useful in-flight work and coalesce
into a follow-up refresh using the latest inputs. Successful unchanged feeds
remain fresh for six hours; partial/error results have a one-minute automatic-retry
cooldown, with a new local day also requiring refresh, while explicit Retry bypasses it.
Calendar provider results also expire within six hours, rather than retaining the
longer artwork/text cache lifetime.
A failed source is reported and its
previous same-scope entries remain available rather than turning an outage into
a successful empty agenda.
Successful empty full-calendar listings retain their completeness in the provider
cache and stop unnecessary fallback; a single-next-episode source still permits
full-calendar fallback. A successful single-next response cannot mask a failed
full-calendar request; complete listings, including empty ones, replace partial
next-episode answers. TVmaze reuses a known show ID and does not fetch unused
cadence metadata for calendar requests. An authoritative unmatched title means
no announced dates, not a source outage. Transport, decoding, listing, and
fallback failures remain distinguishable from that result.
Unavailable listings are not cached as authoritative negatives, so Retry
can recover subject to the provider's existing outage cooldown.

Home has one Upcoming row by default. It shows the next matching event for each
title, ordered by date: digital movie releases, series premieres, season premieres,
and other episodes. In Home rows, edit Upcoming to choose which categories it
includes. In **Add row → Custom row → Content**, choosing **Upcoming** alone creates another independently named and
positioned row; for example, keep movies and premieres together and put weekly
episodes in their own row. Each row filters before taking its first 20 titles.
All copies skip episodes the active viewer has watched. While a playable episode
is in the viewer's visible Continue Watching row, Home omits that show's next date.
Home uses the current history row for that decision, even if the calendar was
loaded earlier. Once the viewer catches up, the next announced release can return.
A visible Home rechecks provider history at a listed episode's air time, or at the
local day boundary for a date-only listing. If Home was covered, it catches up on
return. If an older history read is still running, Home fetches again after it finishes.
A release date alone never creates a
playable card or overrides the viewer's Next Up settings. An episode with
a known air time drops out at that time; a date-only episode stays eligible through
its local air date unless the viewer's episode history rules it out. A batch shows
only its remaining episodes and counts as a premiere while it includes the opener.
The full calendar keeps the original release dates and complete batches.
Upcoming rows default to artwork cards. On iPhone and iPad their
artwork matches landscape Continue Watching's series-artwork width, height,
and gaps at the same density and text size. Apple TV retains its 4:3 layout. Like Continue Watching,
they mirror the bottom edge of the picture beneath the logo (or text title),
release cue, and date. The mirror starts at the same height proportion as on
landscape Continue Watching cards, regardless of footer text size. The join stays
sharp; the reflection gradually softens near its foot. Reduce Transparency keeps
the whole reflection sharp. The release cue sits 12 pt below the logo or
fallback title. It uses the same text size as Continue Watching's episode
label, but with medium rather than semibold weight.
A subtle gradient replaces a solid text background.
On iPhone and iPad, Home remembers each artwork row's leading release while the
page is open. If a refresh temporarily removes the row, it reopens on that
release when it is still present, without retaining the old feed.
The date has two lines: an abbreviated weekday for the viewer’s current calendar
week, or an abbreviated month otherwise, above the day number. The lines align
at their visible trailing edges, including for narrow digits. The number always
shares its baseline with the release cue. The footer uses the same inset for that
baseline and both sides: 24 pt on Apple TV at standard density and text size,
and the Continue Watching inset (normally 12 pt) on iPhone and iPad. These are part of the card,
not optional captions. Editing a row can restore Posters or Landscape independently,
or select Featured; saved overrides are not migrated. Poster and Landscape keep
their usual caption policy. Showcase still reports the focused release to the hero.
The calendar keeps its date headings
even with labels off; its poster captions describe the episode or premiere without
repeating the heading date.
Each row respects hidden titles but not agenda filters. Removing the built-in
Coming Soon row doesn't combine saved preferences or change the calendar.
See All on any Upcoming row opens the full Upcoming
agenda even when that destination is hidden from primary navigation.
The destination participates in all TV navigation styles and mobile's existing
tab/More/sidebar arrangement. The TV Home row uses the shared native media rail,
including Showcase card-focus reporting and the standard browse action.

`UpcomingScheduleTests` includes an opt-in public TVmaze listing comparison
(`PLOZZ_UPCOMING_LIVE=1`). It checks the production calendar path against the full
episode listing, including the history window, without media-server credentials.
The deterministic runtime tests separately cover provider paging, first-episode
history, personal interests, progressive publication, scope cancellation,
coalesced refreshes and partial-source retention. `UpcomingLivePerformanceTests`
uses an explicitly authorized ephemeral internal-server broker to measure first
content, first upcoming content, full completion, repeat visits, disk restoration and real request
counts against production Jellyfin/Plex providers and metadata. These are
data-publication timings, not rendered-frame or physical-device measurements.
Both dedicated identities must have watched returning shows with announced
future episodes: an empty future feed cannot pass as fast loading. Repeat
visits must preserve the feed without additional server requests.

## History diagnostics

Home history completion records returned, curated and visible item counts plus
failed-account counts in the existing bounded recent-activity log. This separates
an empty provider feed from local curation without recording media or account IDs.

## Mobile Home loading geometry

Idle, preparing, and progressively loaded Home share one scroll/presentation tree.
The initial frame uses the same configured row plan as the first publication,
including custom ordering, hidden rows, and permitted server/collection sections;
there is no separate fixed three-rail loading screen. Match Server restores
only the active viewer's saved layout before the network check. Without a
matching layout, mobile shows one unlabeled placeholder until the server
responds, rather than displaying the provider's fallback headings first. The content
snapshot omits server and collection rows, so hydration rebuilds their slots
from that same plan. Known navigation libraries can reserve per-library rows
while Home prepares its inventory, but never supply cards or authorize reads.
Unknown libraries are not invented. An eligible durable hero paints immediately
even without a row snapshot; otherwise the configured hero reserves its normal placeholder.
On mobile, only requests for MDBList rows wait for the profile's catalog reader.
Attaching that reader does not restart the server requests or replace Home.
Full curation waits for preparation and its selected Home sources, not unrelated
rows. A [live opening slide](hero-and-trailers.md) can appear earlier.
A pending empty source is not a completed empty hero. Source readiness is
part of the curation task identity so a genuinely empty response still finishes
curation and removes its placeholder. Existing profile, visibility, and
resume-snapshot restrictions continue to govern cached heroes.

On mobile, when the profile picker hands off to Home, the authorized viewer's
ordinary Home loads behind the picker. The selected avatar and the name below
it move to the center together as the other profiles fade away. Once the pair
has landed and Home is ready (or its wait has timed out), the picker holds for
another 600 ms before fading. With Reduce Motion, the pair appears at the
center without travel and the picker dismisses without the hold or fade. Loading never
waits for an animation. Home reports readiness from the same presentation it
draws: a configured hero with a usable item, media in the
first ordered shelf, or the final empty/error screen. A lower shelf arriving
first does not count. This signal does not request artwork or rows, and it does
not mean every image has finished decoding. The entrance can end early and
cannot wait indefinitely for a slow source. Measure from the **profile tap**,
including the transition, rather than starting the clock when Home is revealed.

Mobile Home evaluates its `HOMEFRAME` diagnostic key only when fan-out tracing
is enabled. Its snapshot flag reports prepared content; checking it never opens
a cold profile's snapshot file.

Home shares its measured viewport width with loaded and skeleton rails.
`PlozziOSHomeRowSlot` reserves each row's footprint using the real card sizing
primitives, heading, captions, and current layout settings. Loading, populated,
and failed content occupy that space rather than determining its height. The
invisible sizing content does not shimmer or enter the accessibility tree.
Long status messages can scroll inside the reserved row instead of expanding
the page. Browse headings reserve chevron space before their action is available;
only actionable headings are buttons, with the native 44-point touch target.
Library, featured, Continue Watching, and Live TV rows use their own geometry.

Ordinary Home cards open detail and do not observe the page's Play handler.
The detail page computes its own unscaled layout metrics when opened; browsing
the rail does not calculate a detail layout for every card.
Direct-play cards still open detail if no handler is installed. Download badges
read the active profile's selected-version download index; mounting a card does
not start a registry task or scan unrelated downloads for a source ID. Detail-art prewarming validates the current viewer
once and uses that same scope for both the snapshot cache and bitmap replay.

Home rows show a quarter of the next poster when more titles are available.
Landscape rows and library tiles use the same visible width in points. On
Apple TV, Mac and iPad with at least 600 points of usable width, Featured,
Continue Watching and Upcoming also match the poster peek. The reference
comes from the fitted poster, even when no poster row is visible. Matching
the peek must not add a Featured column. If the cards reach their size
limit, the extra width goes into the gaps. Loading placeholders and artwork
use the same edges and reserve the same row height.

On iPhone (including Duo) and narrower iPad windows, Featured shows just
8 points of the next card. On iPhone, landscape Continue Watching and the
default Upcoming rows show one full picture and half the next at Default
density and standard text size. The fit
excludes the leading inset and the gap between pictures, including frame insets.
Compact densities retain their smaller widths; larger density or text settings
can show less of the next picture.
On iPad, those two layouts keep a quarter of the next wide card in narrow
windows and match the poster peek in wider ones. Standard density uses
four cards in wide windows, three at intermediate widths, and two in narrow
windows. Density and larger text can change that count to retain readable cards.
Series-artwork and episode-thumbnail modes share this width policy, including
their loading and reserved footprints. Poster-layout Continue Watching uses the
ordinary poster fit.

Mobile landscape playback chips give up the play glyph before compressing their
progress gauge. Narrow cards retain a readable shorter gauge alongside episode
and time text; text remains the final fallback when neither fits. Portrait cards
and TV keep their existing fitting policies, and hidden progress stays hidden.
The card's text-only fallback retains both episode and time, wrapping when needed;
duration-only fitting remains limited to the player's fixed-height artwork.

Hero previews are retained under their own resolution keys as soon as they paint,
before full-quality decoding completes. This lets a newly mounted idle backdrop
reuse the incoming slide's image without a loading-background frame. Sliding,
idle, and reflected hero layers use the same artwork preference and resolution
identity; the full-quality image can still replace its preview when ready.

On iPadOS 26 and later, Home observes the native tab controller's
`contentLayoutGuide` from inside the Home destination. Its laid-out frame supplies
the sidebar's actual covered width, including after visibility and window-size
changes; no fixed sidebar width or replacement sidebar delegate is used. Home's
landscape artwork fits its 16:9 picture beside the sidebar, with reflected artwork
under the sidebar and below the picture where needed. Idle and sliding artwork
share that framing. Top navigation restores the existing full-width treatment.
Mac's artwork sizing and foreground placement remain unchanged.

The first progressive Home publication includes configured server and collection
rows before provider responses arrive. Planning and fetching share the same
active-account, server-user, enabled-library, and row-visibility filters.
Matching cached content remains usable while refreshing; an unavailable response
is not treated as an empty row. A failed global row with no usable cards regains
its loading reservation when an interrupted load resumes or an explicit retry
starts. Only content surviving library/tile visibility and the Recently Added
watched filter counts as usable. Successfully empty global media rows stay absent; retained
cards stay visible.

Mobile Home reserves explicitly saved sections of enabled libraries even before
inventory arrives. It keeps their slots, server rows and custom rows (including
MDBList) through the handoff to final section status. A custom row sourcing
Upcoming can still be waiting for that feed after the server finishes. Live TV
reserves a slot while checking cached channels for the active viewer, without
showing channel information before approval.

The vertical stack remains eager to avoid estimated-height changes. Loading-rail
geometry is retained offscreen; its horizontal stack is lazy, like the loaded
rail, so clipped placeholder cards are not all constructed at startup.
The mobile rail's native scroll
visibility controls its shared shimmer animation. Only visible loading rows
animate; scrolling a row into view resumes its shimmer without delaying loading.
Server/library/collection rows have a scoped, equatable presentation boundary,
so another server's response does not reconstruct their unchanged content and
browse closures. Each library boundary stores one `HomeRowChoice` and one
complete `HomeLibrarySectionGroup.Row`, not a presentation plus a second copy
of its embedded row. Equality compares the complete row once, including deep
metadata, alongside the choice, Home model and controller identities, and
featured playback activity. Browse actions reconstruct `HomePresentationRow`
from those same inputs. Profile settings and
environment changes remain observable inside the row; browsing/customization
bindings retain the owning Home's presentation state.
Scrolling is native: there is no per-row frame tracking, anchor preservation, or
compensating scroll command. Confirmed-empty rows follow the existing empty-message
and dismissal policy; removing one is a real document change. Newly discovered
inventory, hero availability, viewport/settings changes, and an Auto collection
cover shape resolved from new metadata can also change the document. Reserving
known row layouts does not promise immutable whole-page geometry or prove
physical-device frame pacing.

### Opt-in live-data row verification

`HomeLoadingLayoutTests.testLiveJellyfinLibraryRows`,
`testLivePlexLibraryRows`, and `testLiveCombinedLibraryRows` run in the
`PlozziOSPresentationTests` hosted target. They load real provider Home data,
resolve and mount the production library-row/slot/scroll components, browse up
to three shelves through the production browse model, and refresh the loaded
rows. The mounted sample is bounded to eight nonempty library rows; it is not
a full-library scan or the complete signed-in app shell.

The checks cover independently decoded equivalent inputs, deep metadata
invalidation, account attribution, native horizontal/vertical scrolling,
caption observation, and loading/error/recovery geometry. Metadata edits and
failure transitions are local controls over real rows, not server mutations or
simulated network outages. Persistence decoding normalizes some fields and omits
transient selection state, so equivalence compares two independent decodes,
not a persisted snapshot against every live in-memory field.

Without `PLOZZ_LIVE_HOME_ROWS_BROKER`, these tests explicitly skip. An authorized
local broker supplies an in-memory configuration from `GET <broker>/jellyfin`
and `GET <broker>/plex`: `baseURL`, `serverID`, `userID`, `username`, `deviceID`,
and `token`. The broker must use `http://127.0.0.1:<port>/<unguessable-route>`;
the tests reject URL credentials, queries and fragments. Pass only that loopback
address into the hosted test environment. Keep real credentials, authenticated
responses, and account inventories out of source, arguments, logs and attachments.
Use dedicated internal accounts, not personal owner or external review identities.
The test HTTP adapter rejects non-GET, Plex action, playback-info, session and
transcoding requests. No playback or watched/resume writes are required.

Use the existing leased, bounded simulator build/test procedure with these
three explicit selectors and inspect structured results: all three must pass,
with zero skips, on each selected device. A shelf that fits in the viewport
does not require vertical scrolling; horizontal movement is always required
and completed target counts are reported. This verifies row behavior, not
physical-device FPS, actual playback, artwork fidelity, or a button-driven
browse-navigation journey.

## Recently Added watched filtering

Jellyfin and Emby library Recently Added rows and See All use the user's
library-scoped Latest feed in server order. A new episode can move an existing
show to the front without changing its series creation date. The library grid's
explicit Date Added sort still uses the item's own date.

**Filtering** in Customize Home on Apple TV or **Edit Home > Home options**
on iPhone and iPad offers **Recently Added** under
**Hide watched content**, off by default and saved per profile. The shared presentation policy covers combined,
per-library, and typed server-authored Recently Added rows on TV and mobile. It leaves
Continue Watching, Next Up, Watchlist, collections, hero, and Top Shelf unchanged.
Movies/episodes use current completion (rewatches remain resumable). Series and
seasons stay visible with unfinished episodes; unknown completion is not inferred
from progress percentages. A selected alternate copy with unfinished episodes
keeps a merged show visible.

Enabled loads request a bounded 100-candidate window instead of the normal 20,
then filter before taking 20 cards. This is not a full-library scan or a promise
to fill every row: a server's shorter native feed, or an entirely watched window,
can still leave a short/empty row. Raw candidates are retained for live mutations,
toggle reversal, and credential-sanitized launch snapshots; hero/Top Shelf retain
their original feed. Server row batching remains shared, with non-Recent results
trimmed to their original budget.

Plex, Jellyfin/Emby, and Silo supply mapped server watch state. SMB, WebDAV, NFS,
SFTP, and FTP use the same ShareProvider/account/profile watch store; Home rolls
up share series from indexed logical episodes, counting alternate files once,
without walking the remote filesystem. Account/profile changes and the existing
post-write refresh path remain authoritative.

Emby's native `latestmedia` sections are classified using the machine-readable
contract verified against an Emby 4.10.2 server, including custom-named rows.
Unknown native sections remain unchanged; display titles and sort order are
never used to guess a row's purpose. Server-side watch filters remain authoritative
even when this additional client-side filter is off.

`JellyfinRecentlyAddedLiveTests` exercises the native Emby contract and mapped
watch policy against an explicitly approved passwordless test account. Set
`TEST_RUNNER_PLOZZ_TEST_EMBY_URL` and `TEST_RUNNER_PLOZZ_TEST_EMBY_USER` when
invoking Xcode tests; without them it skips. The check reads bounded native/latest
feeds and simulates watch changes only on in-memory copies, never server history.
Provider fixtures cover the other mappings; shared policy and Home model tests
cover candidate replenishment, identity reenrichment, and profile persistence.

## History scope

Global Continue Watching and account-wide server Next Up are the active accounts'
viewing history, independent of library/catalog visibility. This applies to
combined and individual-row layouts, detail resume hints, and Top Shelf. Hiding
catalogs must not empty history or fan it out into catalog-scoped requests.
Library-specific rows, discovery, account selection, server-user permissions,
and parental authorization retain their existing boundaries. A catalog-load
failure does not replace a successful history response with that failure.

## History failures

In tracker-only mode, Plozz reads enabled trackers concurrently and publishes
one combined history. A failed reader can retain its last snapshot for the same
grant, but a disconnected tracker's history is withdrawn. Without trackers,
the row stays empty; Plozz does not substitute the server's history.
`TrackerHistoryFeed` verifies playable matches against
the viewer's libraries. A failed title batch or show lookup does not discard
other verified matches. If the bulk episode lookup times out, the feed discards
partial pages and tries individual shows within the same failure budget.
Jellyfin and Emby read up to eight verified shows at once when every match supports
targeted reads, or four when any show needs a full roster. For compatible
numbered history from any combination of trackers,
the feed requests the paused or last watched episode and nearby episodes, continuing
only as needed to find an eligible successor. Refreshes batch-check known IDs
against the live server; a gap or finale always gets a fresh successor lookup.
If the newest watched episode is missing or unplayable, the feed tries the
previous watch, then uses the full roster for longer gaps. A verified finale
does not revive earlier episodes. If a server ignores the season or continuation
cursor, the feed discards that window and reads the show's full roster.

On an empty single-account row with targeted reads, Home can show verified
cards before the scan finishes. It waits for the leading shows and withholds
cards that an unresolved show could tie or outrank. This preview does not
settle the row or replace the final result. Cancellation, lost access or a
change of viewer withdraws it.

AniList and MyAnimeList counts and verified season ranges can locate a window,
but only library episodes can become cards. An unresolved range, ambiguous
numbering or a provider without targeted reads requires full roster resolution.
Unranked shows settle before a preview can appear. Verified parents fill missing
series posters, backdrops and logos without replacing episode stills.
The scan stops issuing reads on a rate limit or a second recoverable failure.
If the requested shelf has no usable matches after a failure, it reports the
error rather than showing an empty shelf. Cancellation and access denials
never commit partial results. No failure falls back to server watch history.

Home Continue Watching failures use the existing Details / Try Again actions on
TV (including focus-following layouts), iPhone and iPad. The report follows the
same failed source as the visible error and retains bounded, task-scoped HTTP,
decoding, paging and transport evidence. Retry/success clears stale reports;
cancelled or superseded requests cannot publish diagnostics into another load.
Reports contain provider and route categories, never account identifiers,
server addresses, credentials, media IDs/titles or response bodies.

## Row customization

- **Edit Home on iPhone and iPad** — Open the profile menu on Home and choose
  **Edit Home**. **Settings** still opens the whole app’s settings. Tap a preview
  to configure it, hold and drag a row to reorder it, or use the accessibility
  actions to move it up or down. Dragging lifts a single solid card and its
  minus button, leaving an empty slot. Hold near an edge to scroll. The order
  is saved only on drop. The minus removes a row or the fixed hero;
  **Undo** restores the last removal. Preview cards have 16-point inner insets
  and 20-point gaps matching the page margins. Each movable row tilts and
  drifts on both axes with independent phases. The fixed Hero stays still and
  previews the current slide across the card, without playback controls or
  trailers. Home shrinks into the editor and expands back on **Done**.
  Continue Watching stays editable when empty. Its empty message stays visible
  through reorder refreshes until a live result supplies titles or reports a failure.
  The top-left **Add row** menu is text-only: **Custom row**, **Existing row**
  when available, and **Hero** when disabled. If only **Custom row** is available,
  it opens directly. As the sheet closes, the visible row preview or selected
  entry moves into its slot in Edit Home. Adjacent rows give way and spring back.
  The editor keeps the saved preview until Home publishes the row, including
  an empty or failed result, or its source or viewer changes. The sample never
  enters the persisted Home snapshot. Reduce Motion skips the
  rocking, arrival animation and zoom. **Home options** lets you choose a row
  preset, shuffle rows, show or hide the Hero and hide watched content without
  opening another page. **Pinned rows** appears when shuffle is on.
  **Customize hero** and **Card labels** open their detailed settings.
  Editing uses the saved order even when Home shuffles daily. **Done** returns
  to the same row when it has content.
- **Home row customization** — Settings > Customize Home on Apple TV and
  Settings > Edit Home on iPhone and iPad edit the same profile arrangement.
  On mobile, Settings opens the same visual editor as Home without creating
  a second feed. Tap a row to configure it, hold and drag to reorder it,
  or use Add row to choose a collection or another existing feed.
  Layout/Hero and Card labels have separate destinations. Rows from different
  libraries can be interleaved, reordered or hidden, including the Libraries
  tiles. `HomeRowCustomization` stores typed identity, order and explicit
  visibility inside the profile's existing Home settings blob; profile transfer
  carries it to other devices. Editing available rows preserves offline keys.
  `HomePresentationRow` resolves the one list consumed by standard, carousel,
  Showcase and mobile Home. Hiding every row retains an escapable TV notice.
  Fresh profiles select **Match server**: one server follows its available Home
  arrangement; multiple servers combine common rows while retaining their other
  native default rows. Unsupported sources keep their provider-style library rows.
  It adapts to source changes until a manual row edit freezes a **Custom arrangement**. Choosing Match server
  again resumes adaptation. **Combined rows** starts with cross-library rows
  regardless of source count. Existing legacy arrangements remain unchanged.
  Both presets put **Libraries** last among visible rows, after Live TV and any
  newly discovered default rows, even when the server lists Libraries first.
  Custom row positions and hidden Libraries choices remain unchanged.
  Global rows say **All libraries**; native server and library rows identify their
  source. All can be freely interleaved. Changing presets requires confirmation;
  selecting the already active preset does nothing.
  **Include Next Up** is a profile-scoped setting inside the **Continue Watching**
  section's configuration on every platform, alongside its artwork choice.
  Visible Continue Watching labels show the episode number and name beneath
  the series title (`S1 E2 · Episode name`). Spoiler protection omits the name
  for unfinished episodes, including those already in progress.
  **Continue Watching action** chooses **Open details** (the default) or **Play**
  for movie/episode cards on Home, including merged Next Up entries and every TV
  Home layout. Existing saved choices are preserved; profiles without a saved
  action open details. The choice persists and transfers with the profile.
  Opening an episode from Continue Watching uses the normal series detail page,
  with that specific episode's information and playback target in the hero and
  its season selected. Only the explicit **Go to Episode** action opens the
  standalone episode page.
  Artwork, progress overlays, context menus and Live TV tuning are unchanged.
  Library Recommended rows retain their existing detail navigation.
  On Apple TV, the remote's center button follows this choice, while Play/Pause
  always starts the focused Continue Watching item through the normal playback
  path. Play/Pause never opens details, including when **Open details** is selected.
  Normal resume/restart and version-choice prompts still apply.
  It uses the provider's combined resume/next-episode feed without changing the
  preset, library exclusions, or other row choices. Separate Next Up rows are
  neither requested nor presented while merged; the arranger omits them rather
  than treating them as explicitly hidden. Their previous visibility and positions
  survive other row edits and return when merging is turned off. Hiding Continue
  Watching suspends the merge so Next Up does not disappear with it. Preset changes
  retain the merge preference, and older profiles keep their existing behavior.
  Providers whose native feed already combines next episodes retain that behavior
  when the override is off. Indexed network shares derive the next numbered
  episode from the active profile's completed episodes. An in-progress episode
  takes precedence. Personal Videos and unindexed files have no inferred Next Up.
  Jellyfin uses its saved web Home preferences, Emby its native Home sections
  with an older-server fallback, and Plex its promoted hubs—not another client's
  private sidebar pins. Unsupported providers retain their normal default rows.
  Matching excludes music and reading. Derived layouts are cached locally by
  account/server/viewer (including the selected Plex Home user), separate from
  profile-synced arrangement intent. Effective credentials fence in-flight discovery
  without putting ephemeral revisions or tokens in the durable cache. A real
  refresh or opening the arranger can refresh them; there is no polling timer.
  If the arranger recovers a server layout after Home has finished loading,
  Home fetches the newly matched rows when visible, without a preset change
  or relaunch. An in-flight load handles layout changes itself.
  Native content requests batch by account and library so several Plex rows
  reuse one promoted-hub response. Sharing lasts only for that refresh; it never
  leaves Next Up stale behind a cross-refresh item cache.
  Plex, Jellyfin, Emby and Silo decide membership in their own Continue Watching
  and Next Up feeds. Plozz keeps the reported position, even after a few seconds.
  A local or unconfirmed resume earns a card at 5% of duration, bounded between
  5 and 60 seconds (60 seconds when duration is unknown). Detail and card progress
  indicators use that minimum independently, so brief plays still look unstarted. A
  percentage-only item uses its runtime when available; without either a position
  or duration, its reported progress is retained. Unstarted Next Up episodes
  remain eligible; trailers never enter the row or propagate watch state to their
  parent title. The same policy covers optimistic updates, queued-write overlays,
  cached content, library/server rows, and their browse grids. Grid filtering
  preserves raw provider continuation offsets.
  Native Continue Watching reads the feed through bounded pages, applying
  eligibility and library exclusions before a presentation limit. Retained native rows immediately
  honor current library visibility while discovery is pending or offline.
  Connection failures identify the affected server. The Home row arranger names
  each failed server, distinguishing offline, sign-in, and Home-loading problems
  instead of showing a blanket warning about server arrangements. Recovery clears
  that server's status; failures never reset saved row choices.
  Enabled sections with failed or unavailable content retain a compact warning
  on Home with source, Details, and Retry. Confirmed-empty sections instead show
  a centered, icon-free empty state with source attribution and vertical padding
  sized near a normal media row, without error details or retry controls.
  A native secondary Customize Home button opens the active profile's existing
  Home editor so viewers can keep or hide the row. It uses the shared secondary
  button surface, not a bare text link. Its text uses the theme's
  neutral primary ink, not an inherited system accent. The editor's own empty-state
  previews omit this action, and opening it does not change row preferences.
  Empty-state actions sit side by side, falling back to a vertical layout only
  when the available width or accessibility text size requires it.
  Dismiss hides only that row's confirmed-empty Home message, persisted per
  profile without disabling or reordering the row. Titles appear automatically
  when available; loading placeholders and real failures remain visible. New
  row identities retain their messages, and the row's editor can restore a
  dismissed message. tvOS Showcase omits confirmed-empty rows automatically,
  without saving dismissals or changing other Home layouts.
  Customize Home shares the same completed-load
  evidence, distinguishing typed failures, empty results, and saved sections
  absent from the latest refresh. Missing sections do not prove a server error:
  dynamic recommendations may be empty or changed. Normal empty default library
  feeds remain quiet unless explicitly added. Existing usable cached/partial
  cards remain visible, with any load warning available in the editor.
  Empty and failed Home rows use the same header and keyline as populated rows,
  including pinned-navigation clearance. Status/source and native recovery
  actions for failures stay compact; empty states reserve a modest minimum
  height rather than an empty poster wall and grow for larger text. Mobile uses
  its ordinary media-section heading and insets.
  Warnings are runtime-only, scoped to the current profile, accounts, server
  users, credentials, and settings; cancellation is not a failure and successful
  recovery clears the warning. Details expose safe error categories, not URLs,
  credentials, or response bodies.
  Mobile library discovery follows the effective credential and Plex Home viewer,
  and cancelled lookups cannot restore another viewer's library choices.
  The section catalog enumerates optional recommendations only while the editor
  is open. Authored custom rows have independent stable section identities,
  names and poster, landscape or Featured presentation. `CollectionSection`
  migrates its former singular collection reference to an ordered array of
  `HomeContentSource` values. Sources can be collections, video playlists, video
  libraries, recommendations, or shared Home feeds. Server sources retain their
  account and exact viewer; provider requests always use native IDs.
  `HomeContentPager` interleaves source order across uneven pages and merges
  duplicates through `MediaItemMerger`. It serializes competing browse advances,
  bounds provider fan-out to three, adapts page sizes for overlap, and caps scans
  instead of draining a library to fill a default preview. Cancellation commits no cursor
  changes; partial source failures retain usable cards and remain retryable.
  Custom Home rows that access a server share one three-request lane and reuse
  identical preview pages during a Home load. Rows built entirely from Home
  snapshots don't wait for that lane or issue their own server requests.
  Each custom row waits only for the shared feeds it reads. A Watchlist-only
  row can appear while Recently Added is loading; a row combining the two waits
  for both. Each shared feed still settles across all participating accounts.
  Release rows use the supplied calendar snapshot, and an explicitly sorted or
  filtered Recently Added source reads its own inventory, not the global preview.
  **See all** uses the same composition in the poster grid. Recently Added
  retains native full-feed paging rather than stopping at the Home preview;
  Watchlist and Continue Watching use profile-curated runtime snapshots.
  Custom rows persist a shared `HomeContentQuery`: Source order (the default),
  Name, Date Added, Release Date or Runtime with a direction, plus movie/show and
  Unwatched/In Progress filters. Preview, Home and the initial grid use the same
  query. Source order preserves curated playlists; the TV Shows filter includes
  seasons and episodes in feeds that admit them. Name sorts those cards under
  their show when known; the item's own sort name orders cards within the same
  show. This does not change library Browse or the shelf's default order.
  A Watchlist-only row uses its
  saved-added dates rather than library-added dates.
  Explicit queries read complete membership before projecting results, not just
  the first page. Large sources consequently cost more network I/O and memory.
  Full traversal uses bounded pages and at most three source requests, merges
  once after collection, supports cancellation and fails visibly if any source
  cannot complete. Changing queries in one editor reuses its scoped inventory;
  Retry or changing credentials, sources or visibility starts a new traversal.
  Recently Added queries expand the native feed beyond the Home preview.
  For indexed file shares, an explicit sort or filter reads the visible
  libraries in one grouped catalog snapshot; later pages don't reread earlier
  titles. **Date Added** uses the first discovery of the movie or series.
  **Source order** still lets a newly indexed episode move its series forward.
  Browse Files and Personal Videos enumerate the selected directory once per
  traversal, not once per page. Their Date Added is the file creation time
  (modification time when unavailable); a personal file is not a movie or a
  TV show. Library Next Up pages reuse the same earned successors and their
  indexed discovery dates. A grouped movie in Continue Watching retains the
  earliest discovery date across its versions, just like its library card.
  Starting the first episode qualifies a show for
  In Progress even when no episode has been completed.
  If a provider cancels the current preview, the editor offers Retry. Cancelling
  a superseded preview does not change the replacement's state.
  Watch mutations reproject retained candidates and collection refreshes retain
  full membership for queried rows. Durable Home snapshots keep only the
  already-projected preview, never a truncated inventory posing as complete.
  Grid changes remain temporary and do not overwrite the saved row query.
  Browse watch-mutation projection, like ordinary sorting, runs off the main
  actor and fences publication by scope, query generation and mutation revision.
  Raw candidates stay unchanged so later filters can restore excluded titles.
  Local query sorting normalizes names once and sorts indices rather than
  repeatedly moving whole media records. Empty filters avoid building library
  query records; filtering and ordinary sorting periodically check cancellation.
  A traversal pins snapshots to prevent offset shifts, while Home presentation
  reflects current shared-feed membership. All card styles open title details.
  Recommendations from the same account/library/kind share one bounded discovery
  response per traversal, including concurrent requests. Its shelves remain in
  memory until the traversal ends; there is no cross-profile or global cache.
  Failed or cancelled discovery is not cached, and unrelated libraries retain
  independent request lanes.
  Jellyfin additionally reuses exact recommendation responses across Home,
  Settings discovery, previews, and browsing for up to one minute within the
  same Home/profile owner. The authenticated provider bounds this transient
  cache to 16 entries and 2,000 item records. Home reloads and watched/watchlist
  mutations advance its generation; profile retirement invalidates it. Pausing
  Home behind Settings does not retire authorized snapshot access. Detached Home
  aggregation explicitly installs the scope, while previews and browse sessions
  capture it. Missing-shelf and explicit editor Retry request fresh discovery
  without replacing already pinned healthy shelves. This does not change
  recommendation limits, cold server latency, or Emby's fixed-snapshot behavior.
  This member-row layout is separate from collection **covers**. Lists and Home
  or Recommended rows containing only collection containers use a uniform
  Auto/Posters/Landscape cover layout. Overrides are profile-scoped and keyed
  independently by Home row or account/library/browser/Recommended row. Browsers
  resolve Auto from the initial page and retain that shape through later pages.
  Edit library on mobile and Libraries customization on TV own each library's
  collection browser and Recommended rows. Home rows keep their own cover choices.
  Landscape collection covers still open the collection, never direct playback.
  Collection definitions persist with the profile separately from arrangement:
  removing a row or choosing a preset retains its configuration in Add row.
  Disabled libraries and a different server viewer prevent collection requests;
  failures remain distinct from empty collections.
  Successful Watchlist server writes (add **and** remove, including retries or
  reconciliation that actually writes) quietly refresh the affected profile/viewer's
  configured collections, including those inside mixed-source rows. Refreshing
  one collection preserves the other sources' contents, failures and continuation.
  Read-only reconciliation, unchanged confirmations,
  optimistic local intent, and navigation do not schedule this extra pass; normal
  Home loads retain their existing behavior. Watchlist/Watch Later/My List-like
  names are prioritized, not used to exclude custom names. Changes coalesce for 750 ms; one utility task
  reads at most 20 members per collection, with 250 ms between previews and one
  follow-up after three seconds for server automation. Duplicate collection sources
  share a request. A new confirmation wakes a pending deadline without cancelling
  an active preview or skipping the pacing delay. Unrelated accounts/feeds, library inventories, artwork caches,
  and Top Shelf are untouched. Navigation postpones requests/publication; full Home
  loads cancel and supersede in-flight previews. Unchanged rows are not published,
  failures keep prior items with diagnostics, and snapshot writes are coalesced.
  This bounds client work by configured rows, not server size; external automation
  may still take longer than the follow-up window.
  Naming evidence includes Kometa's
  [My Watchlist example](https://kometa.wiki/en/latest/files/builders/plex/watchlist/),
  [community collection configurations](https://github.com/Kometa-Team/Community-Configs/blob/ca959423cd75f49397311eac865901096f7ac609/ladywhiskers/movies/movies_watchlist.yml),
  YouTube's [Watch Later](https://support.google.com/youtube/answer/56101?hl=en),
  and Netflix's [My List](https://help.netflix.com/en/node/10523).
  These are observed conventions, not a prevalence survey or an exhaustive
  multilingual dictionary. Names do not establish that a collection is a watchlist,
  and this does not add support for third-party plugins with separate watchlist storage.
  Except for Continue Watching, each row can override its native layout with
  Posters, Landscape, or Featured. Select Default on a built-in row to restore
  its native presentation without changing its name, feed, or position.
  Libraries still open libraries, Live TV tunes channels without video previews,
  and Upcoming retains its release dates. Large media artwork cards
  place the title logo (or text fallback) and real metadata at the lower left.
  On tvOS, Classic shows three full Featured cards and a peek of the fourth
  across all three navigation styles, with or without the Home hero.
  Showcase and Hero + Showcase instead render standard poster cards, leaving
  the focused title's artwork and metadata to Showcase. This presentation-only
  adaptation preserves the saved Featured preference, row order, and contents;
  iPhone and iPad continue to use large Featured cards.
  TV rows reuse the standard media-row heading and See all action, with the same
  pinned-navigation keyline, leading fade and card-slot parking as ordinary rows.
  System-focus Featured cards share the image-based native poster renderer.
  Physical comparisons reproduced the exposed edge with SwiftUI card buttons,
  including a flattened label, but not with the native image renderer. Do not
  restore that card surface or the generic hosted `TVCardView` bridge, which can
  retain enlarged artwork after held directional navigation. One artwork
  resolution supplies the native image and its live composition. Artwork,
  video, scrim and metadata use the public image overlay surface with its shared
  outer clip; do not add individual image/video clips or rasterize live video.
  Featured and Upcoming disable the ordinary overlay's permanent rounded clip
  so their scrim covers bright backing artwork through the corners at rest.
  On legacy tvOS 26 the lifted live overlay extends past the rounded image;
  the shared native poster rounds that moving overlay until defocus completes.
  Other devices keep the native image surface as the sole outer silhouette.
  The TV scrim extends 40pt beyond each edge without moving its fade stops or
  changing the image, video and metadata layout. This covers oversized
  aspect-fill pixels during native settling; the live composition must not
  apply a rectangular clip that would discard that extra coverage.
  Ordinary poster overlays retain rasterization. Non-system styles retain the
  shared focus fallback. TV widths round outward to multiples of four points,
  keeping both dimensions integral and the 4:5 ratio exact. Keep native clip geometry in
  whole points rather than rounding each dimension separately to physical
  pixels. Standalone previews and mobile cards keep their own outer rounded clip.
  Rails reserve the shared shadow clearance without increasing row spacing.
  Full-bleed Home artwork preserves the measured trailing title-safe inset for
  row actions. Remote-driven coverage checks resting painted sizes after rapid
  navigation; simulator rendering is not proof of physical remote-tilt behavior.
  The focused TV card or settled visible mobile card can play a supported
  local/server trailer, using the profile's Home trailer enable/mute preferences.
  A shared coordinator arbitrates visible rails and borrows the existing hero
  player; it never creates per-card players or performs online trailer extraction.
  Only eligible mobile previews track distance from the viewport center. That
  ranking updates the nomination, not the card row; tvOS uses focus alone.
  Scrolling away, navigation, backgrounding, source changes and full playback
  cancel the preview. Reduce Motion keeps the cards static. Missing or failed
  trailers retain artwork. Mixed feeds, filters and library-page placement are
  not part of this slice. Home omits
  unselected row-family requests and stops a recommendation family after all its
  known rows are hidden. The separate library Recommended screen and Showcase's
  optional external Discover row are not redefined by these Home preferences.
  Live TV contributes typed cached channel cards only to its own optional row,
  never to Continue Watching, including Classic and Showcase layouts. Recent
  channel history remains available on the Live TV page. Cache bounds,
  authorization and managed tuning are documented in
  [Live TV](../live-tv-prototype.md).

## Home loading

Apple TV can preload Home behind the startup logo after profile authorization.
Rehosting the tab keeps that load; locking the profile or changing its account
scope retires it. Late provider responses must not update the retired Home.

On iPhone and iPad, the loading and loaded Home layouts share the hero visibility
gate. Disabling the hero or deselecting all its sources removes both the carousel
and its placeholder, including the reserved height. Only an active hero extends
under the top safe area; a rows-only Home keeps its first row below navigation.
On compact Home, the first layout after profile selection places the hero behind
the status bar and the profile button below it. The scrolling profile menu's
touch target extends halfway into the action spacing without enlarging the
glass, so the artwork underneath does not claim taps at its edges. While a selected title's artwork
loads, a single fill occupies the final artwork frame; only a real picture gets
reflected. The metadata, actions and following row do not wait for the picture.
The Home artwork, legibility scrim, and dissolve mask share window-wide bounds,
including behind native side chrome. The title, actions, paging, and touch targets
retain their safe-area layout; extending the artwork does not extend hit testing.
On compact title pages, the backdrop also extends behind the native side bar.
The title and actions stay inside the safe area, and the artwork moves with the page during a back swipe.
On devices using a native vertical toolbar, root pages keep the profile/settings
avatar in that rail, including Search and Live TV. The system's toolbar-edge
environment selects this layout; ordinary iPhone and iPad placement is unchanged.
The titleless Home hero explicitly keeps that native rail visible.

Library cards preserve server-supplied cover artwork. Missing covers use a stable,
locally composed poster collage from that exact library, with a provider-colored
fallback for empty or unavailable sources. All cards carry the shared provider
mark (including explicit SMB/WebDAV/NFS transport badges), while server/account
captions continue to distinguish same-provider servers.

`LibraryArtworkSource` requests at most 18 library items and selects six unique
poster candidates. `LibraryCollageCache` coalesces requests, admits at most two
libraries and three poster transfers at once, and composes a single 720x405 texture
on a serial utility queue. Visible covers use the foreground artwork lane rather
than waiting behind speculative prefetch. The raw Browse Files root uses the same
account's indexed latest media, never a recursive filesystem walk. Library names
are not drawn over artwork. Provider badges sit beside the library name in the caption below the
artwork on TV and mobile, never on the cover or collage; no logo scrim is applied.
The Home Libraries row has a card-label override, like Continue Watching: Use default
inherits Home's label setting (including Showcase), while On or Off affects only
library cards and their loading placeholders. Hiding them removes the caption space
but preserves accessible library and server names. Library directories continue to
follow the global label preset. The Home Libraries row follows the profile's navigation order,
including its discovery-order fallback, without inheriting navigation visibility:
Home's own library visibility still decides which tiles appear.
They use `ProviderBrandMark`'s standard provider-tinted circular background and
optically balanced internal padding, including its existing Plex size adjustment.
Native captions center the badge and short title together, keep the badge fixed
while long names marquee, and move both together on focus without adding a focus target.
Native library, poster, and landscape captions share the same density-aware
artwork-to-caption gap, including loading placeholders. Native focus overflow
stays outside the artwork layout slot. Poster caption travel reserves at least
24 points for TVUIKit's enlargement, including compact densities, without
reflowing the row or changing animation timing. Native library grids use the
same resting gap and focus travel; playback-panel and circular-tile captions
retain their own geometry.
Native TV library covers use the same artwork surface as media cards, including
UIKit's moving highlight, enlargement and tilt. On legacy tvOS 26 hardware,
rounded pixels keep the cover corners visible during tilt. Transparent server
reflections fade onto the shared dark card backing rather
than into the page. Cached source artwork retains its alpha for mobile and custom
focus styles; only the native TV presentation is flattened.
Transport marks stack the complete drive symbol above their label with balanced
vertical padding.
The decoded cache is capped at 16 MiB; the bounded disk derivative cache at 8 MiB.
Collage keys use a stable profile identity, not the app container's absolute path,
so installing another build does not invalidate them. Returning cards seed their
first frame synchronously from decoded memory; disk reads, decoding and composition
remain asynchronous and off the main thread.
Keys include the Home profile scope, account, effective server user, library and
credential revision. No authenticated artwork URLs are persisted by this cache.
Focus changes do not reload or compose artwork. Native TV posters prepare their
presentation from the same cached source bitmap used by mobile/custom cards.
Captions and provider marks remain outside the focused artwork.

Home gives inventory, each global feed, and per-library rows independent queues
of at most five operations each. Slow resume feeds cannot occupy the slots
needed to start other row types. Each global row arrives
once its own sources are complete, preserving cross-server deduplication and
ordering. A slow Continue Watching feed therefore retains its own skeleton
without holding up Watchlist, Recently Added, or per-library rows.
Progressive publication keeps failures, reconciled content, and loading state
together after pending watch-state reads finish. A partial server failure must
not replace Continue Watching's focusable loading slot with an error while
healthy cards are still reconciling. Usable cards retain focus; a settled empty
failed row still presents its error.
Continue Watching also uses this independent publication boundary during silent
refresh. Unrelated row completion cannot republish it. Its heading reserves a
small refresh/status slot; partial failures disclose details only when selected.
See [refresh and watch state](refresh-and-watch-state.md) for publication triggers
and authoritative-empty handling.
If library visibility changes while a load is in flight, the model replaces the
obsolete load even when Home's view-owned task is absent. Discarding stale
results must never strand a row on loading placeholders.

Opening Watchlist or returning to Plozz refreshes the active profile's native
watchlists, including additions made in Plex. The page can show cached titles
while that read runs; overlapping visits do not start a second read for the
same reconciler.

Adding an owned library title to Watchlist retains its verified source and full
presentation in memory, even when Search is the only place that loaded it.
Opening that entry does not depend on a native-watchlist refresh or a warm
identity index to recover Play, episodes, or the selected server artwork.
Both shells share this handoff. Retained items follow alias redirects, are
pruned with membership, and are discarded when the profile, active accounts,
credentials, or Plex Home identity changes. They are not persisted or synced as
ownership evidence; discovery items and synced identity hints remain unowned
until a local provider verifies a copy.
When a provider verifies an owned copy and returns its title, Watchlist shows
that library title alongside its artwork. A source handle alone never renames
a Discover item. A cached card matched by source alone can pick up the title
on a later refresh; a current library item keeps its own title.

Watchlist publication uses the canonical alias resolver, including exact
account/item identities and alias redirects, to match current library candidates.
Sparse SMB titles do not need external IDs or a year to recover their library
presentation after relaunch. An alias alone is not playback proof: without a
current validated candidate, native owned source, or verified index match, the
entry remains unresolved. Native entries share ownership only through their
canonical alias, never through matching title/year text. Source and artwork
come from the same deterministically selected owned entry without moving its row.
The shared detail ownership search retains the seed's merge group even when a
richer library copy becomes the display representative, and keeps the opened
library source first. Discovery catalog IDs never become playable source refs.
Sharing one external ID does not override a conflicting ID in another namespace.
Search rejects contradictory hits before stopping its title-query sequence, and
the same rule guards item merging and index lookup. A populated index cannot
restore a rejected ownership match or traverse that match to unrelated sources;
missing IDs alone do not reject otherwise compatible library copies.
Canonical labels never reuse the shared ID for both conflicting groups. Episode matching
keeps explicit series IDs separate from episode IDs, including share payloads
that repeat a series ID in the ordinary provider field.
Exact-source recovery cannot add stale IDs that contradict the loaded item.
Sparse index lookups return no ownership when their candidates contradict each
other; they do not guess between groups. After search selects a compatible group,
cached sources are looked up with that group's combined IDs, not the original
sparse seed. The same ordering applies when enriching merged Home/Search cards.
Freshly inspected sources rejected from that group cannot return through sparse
cached entries that omit their conflicting IDs.
Compatible cached sources remain available when search returns no results.
Compatible sparse search hits recover exact indexed membership before grouping;
seeing an incomplete hit is not itself a rejection. Batch and incremental
browsing filter both cached and carried sources against the accepted group.
Incremental pages invalidate source-dependent cached cards when new loaded
evidence arrives, even without a shared merge key, without moving already exposed
card positions. Sparse members stay with their refined group; compatible cards
kept separate for paging stability are not treated as rejected matches.
Positive source rejections travel with cached items and detail snapshots.
Sparse reloads cannot clear them, and detail discovery distinguishes explicit
rejection from a missing search result. Successfully fetched alternate details
must pass the same identity checks before contributing versions or watch state.
Detail source discovery, seeded cards, and restored snapshots fill missing server,
provider, and user labels from the exact owning account or matching discovered
source. Existing display names, file versions, and per-account watch state survive
metadata-only repairs. Separate sign-ins to the same physical server remain
separately selectable; naming never changes the active playback source.
Rejecting an indexed bridge also removes membership supported only through that
bridge, including references already carried by an open detail page.
Watch actions preserve these exclusions through queued persistence, coalescing,
and later identity expansion; contradictory titles retain separate intents.
Durable, viewer-scoped clocks protect each physical target even when its metadata
or canonical ID changes. Seeded and expanded targets receive the same ordering
protection, rechecked after provider resolution before dispatching a write.
Filtered browsing revalidates hydrated groups and corrects source-level inventory
before publishing its first page, preserving unrelated peers and episode-derived
query facts. A change to already exposed paging requires an explicit restart
rather than silently shifting offsets.

Enabled library rows start as soon as their inventory is known. Recently Added
and recommendation requests complete independently, in stable library/row slots.
Both shells use the same loading/error state; failed rows can be retried without
removing successful rows. Cancellation stops queued requests. Parent-series
identity lookups are coalesced per account and load, and incomplete Home content
does not overwrite the durable snapshot.

Mobile Home measures every configured row's exact footprint eagerly, while a
native lazy vertical stack mounts its rail content near the viewport. Offscreen
responses update the model without constructing all of their card views. The
sizing template receives only geometry and caption inputs, not changing media
payloads. Lazy content never determines the reserved height; native scrolling
still owns the offset. This changes presentation work, not provider concurrency,
request ordering, cancellation, or how much content is loaded.

If SwiftUI replaces Home's view task during library-settings preparation, a
coalesced replacement request retries the cancelled preparation once. The rows
must not wait for another trip away from Home and back. Cancellation without a
replacement does not start background loading; an already-running aggregation
still completes without a duplicate fetch.

Explicit owner suspension is different from view-task cancellation. Mobile Home
and Watchlist defer Home aggregation while Settings is presented, profile setup
is unfinished, or the active profile is unauthorized. A suspended load cancels
aggregation and its collection-refresh/reenrichment work; resumption uses the
final library choices. If the loaded content is still fresh, queued collection
previews and identity enrichment resume without refetching all Home feeds.
If loading was incomplete, resumption keeps already-published global, library,
server and collection cards visible and interactive while replacement results
arrive. Only unresolved rows show skeletons. Loading/failure evidence remains
on the source rows and in section diagnostics, not over usable retained cards.
Successful empty responses still remove old content. Live global-row readiness
is scoped to the viewer's library intent; it does not relax cold-launch snapshot
freshness or carry across changed choices.
Replacing an account/profile-scoped Home model on either
platform permanently invalidates it before creating the next one. Late results
and queued reloads from that retired model cannot publish or restart work; do
not rely on `deinit` while an outstanding load retains its model. Retirement
cancels Upcoming without clearing observed rows: SwiftUI may be constructing
the replacement tabs. A scope change within a still-live feed resets it normally.

Identity verification does not imply a membership change. `IdentityIndex` compares
completed account rebuilds on its own actor and keeps its cached snapshot when
membership and source metadata are unchanged. Scan freshness and persistence
still advance. The shared runtime publishes only newer membership revisions,
after pruning the active account set, and retains profile/generation fences.
Home reenrichment and watchlist reconciliation therefore run for real changes,
not every unchanged server completion; live source lookup closures remain live.

Showcase keeps its first-row anchor while that row loads; a lower row finishing
does not choose focus or scroll the page. Its leading loading card has a visible
progress indicator and can hold focus without making the other skeletons
interactive. Its hero stays empty, even if cached Live TV cards are available
after the waiting slots; returning to that slot also cancels any delayed title
from the previous row. The waiting card uses the loaded cards' shared focus treatment:
native TVUIKit for System, lighting/lift for Highlight, and glass for Outline.
Borderless effects belong to the artwork, not its wider layout/caption slot;
framed cards use the same concentric card surface as loaded content.
After the viewer navigates, it keeps the focused card when an earlier row finishes.
Classic Home preserves loaded cards' focus-binding hierarchy when an empty
earlier row disappears, so the new first row does not recreate its focused card.
Carousel rows share a native focus
section so Down can cross a loading row to reach usable content. Placeholder and
resolved heroes use the same row-recede geometry. The `PLZBOOT` row-ready events distinguish first usable
data from completion of the entire Home load.
