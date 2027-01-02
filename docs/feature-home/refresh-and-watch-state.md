# Refresh and watch state

[Home task map](../../Sources/FeatureHome/README.md#where-to-look-first) ·
[Watch history journeys](../features/watch-history.md)

## Foreground and return refresh

On Apple TV and mobile, let `ContentRefreshCoordinator` refresh only the
top registered surface. Each mounted page needs its own registration, even
for repeated pushes of one title. Use the shared lifecycle reader rather
than adding a second view-local foreground trigger.

Home rechecks on every foreground return, including short device handoffs.
In-app return has a separate age threshold. An accepted refresh bypasses
Home's age check. If a load has already published a feed, queue one follow-up
rather than losing the request behind unfinished rows. Keep [row publication
independent](home-rows-and-loading.md#home-loading) on a return as well as at launch.

For network shares, reading Home checks the local index, not the drive.
Observe changed catalogs for the current accounts, including the first change
after mounting Home. Coalesce updates until Home is in front, trailers are
stopped and navigation has settled. An unchanged scan needs no reload.

## Continue Watching watch actions

### Server history

A brief first play alone does not create membership. Respect a server's
explicit Resume or Next Up membership even with a short offset. Before
playback, merge the available feeds. After playback, follow the originating
server for membership, progress and successor. Cross-server sync controls
writes, not which feed wins. Reuse failed feeds only within the same
authorized session and configuration. A successful empty feed clears them.

Mirroring a disappearance requires sync and complete evidence: first
presence, then absence on the playback origin, including Next Up. A capped
preview, failed page or outage proves neither. Recheck the origin and the
peer before dismissing a still-listed match. For episodes match the show:
the peer's successor can differ. Do not mark it watched or notify trackers.

Removal is not a watched-state reset. Preserve native dismissal semantics;
a refusal does not authorize clearing progress. Jellyfin can clear a resume
but has no native Next Up dismissal. Its episode exclusion is local to this
device, profile, server and viewer.

### Tracker-only history

Mark watched sends movies and episodes to enabled trackers, not servers.
For a season, series or **Mark Watched Up to Here**, resolve playable library
episodes first and skip existing tracker watches. Never scrobble a container.

Unwatch requires removable evidence from every tracker contributing a play.
Trakt, WeTrakr and PublicMetaDB address individual plays. MDBList needs one
dated match. Simkl supports original TV episodes only: removing a movie
would also remove its list entry. Anime counts, mapped aliases and display
matches cannot authorize deletion. A tracker without a match does not veto it.

On Apple TV, holding Select on the active season uses the live episode list.
For season unwatch, validate the account, show and season of every episode.
Include unwatched siblings in preflight so a new watch invalidates the
selection. If another tracker matches the show and episode number but not
the required episode IDs, withhold the reset. Never send a season ID or
delete plays from another season.

Before the first deletion, check the entire selection against one fresh
read of all active histories, including noncontributors. Stop on incomplete
reads, changed matches or lost authorization. Services cannot commit
atomically. On failure refresh rather than replaying deletions. Leave
server history and playback positions alone.

**Remove from Continue Watching** instead hides the movie or series locally
for this profile and set of tracker connections until newer playback. A
matching Trakt pause must be removed first. Recheck its playback ID, title,
time and progress: another device can advance the same ID. On failure keep
the card available to retry. Never delete watched plays for a dismissal.

### Delayed writes and live verification

Protect the write, not just the displayed row. Before a server-side movie,
episode or video reset or a retried completion, compare live playback with
both the action time and the timestamp observed on that target. Only a
newer timestamp than both supersedes the action. Remove that target from
optimistic replay even if a peer is offline. An unreadable item stays queued.
Recheck viewer authorization after the read.

Only a fully local watch store can rely on its own timestamp arbitration.
Read-before-write is not a transaction. It cannot detect missing timestamps,
prevent a simultaneous play or protect a whole season through its parent.

## Detail watch-state updates

Refresh a series' item, seasons and resume episode together. Preserve an
explicit season choice and keep the prior context if refresh fails. Movie
and episode returns update watch state without reloading children or
navigating. A local watch change can require a return refresh even when
the previous detail load completed.

Apply edits to the merged item and its account-scoped source records.
Metadata arriving later must neither undo the edit nor copy unified
progress onto an untargeted file. Play from the model's current sources,
not the opening card, even when there is no source picker.
