# Plozz Home

Home brings together the content available to a profile without changing access
to its underlying media sources.

## Language

**Apple HomeView**:
The shared Apple display on which a connected iPhone presents Plozz for its
active, authorized profile. It is distinct from the Home page inside Plozz.
Browsing leaves phone playback alone. Selecting something to play pauses the
phone's video or closes its live channel to release the tuner.
For IPTV over HLS, the phone keeps its authenticated relay private. HomeView
uses the playback engine's receiver-facing stream instead of the phone's
loopback URL; this does not request server transcoding. With automatic Live TV
buffering, relayed channels use the fast channel-change setting. An explicit
buffer duration still takes precedence. Selecting a station identifies it as live
video immediately. Each station gets its own system playback session, and the
selection completes as soon as the video player is registered. It does not wait
for the phone's item to become ready before the receiver can start loading.

**Home section**:
A configurable part of Home, such as Continue Watching, a library's Recently
Added titles, Live TV, or the Hero. Its content is independent of its visual layout.
_Avoid_: Widget, module

**Home row**:
A horizontal group of cards, such as Continue Watching, Recently Added, or a
collection. Home's movable content is presented as rows; Hero and Showcase belong
to the page layout.

**Collection**:
A named group of titles supplied by a media source. A Home section can use a
collection without changing the collection itself.

**Upcoming**:
The personal release calendar for shows with viewing history and movies saved
to a watchlist or personally requested. A release date does not mean the title
is available to play.

**Upcoming row**:
A Home preview of the next matching release for each title. A profile can have
several Upcoming rows with different categories. **Coming Soon** is a legacy
source for older custom rows, not a separate choice when adding a row.

**Section layout**:
The visual presentation of a section's content, such as posters, landscape cards,
or Featured cards.

**Hero**:
The optional featured area anchored at the top of Home. Its content and appearance
are configurable, but its position is not.

**Ratings**:
Scores from critics or audiences, such as the IMDb rating for a movie.
An age rating such as PG-13 describes suitability, not how well a title was received.

**Showcase**:
The Apple TV layout whose preview follows the focused card. The preview belongs
to the page layout rather than to a movable section.

**Row preset**:
A starting arrangement of Home rows, independent of the page layout and card
labels. Match server follows available server
arrangements; Combined rows starts with cross-library rows.

**Channel shortcut**:
A Home card that opens a live channel. It is not a resumable movie or episode.

**Refresh surface**:
The topmost visible page that may ask its provider for fresher data after
the app or a page becomes visible again. Only the surface receives the request.

**Refresh profile**:
The tvOS/iOS timing and action policy used by the content refresh coordinator.
Platform differences live here, not in view bodies.

**Watch-state refresh**:
A movie/episode-page return refresh that updates played/progress state only. It does
not reload children, change seasons, or navigate.
