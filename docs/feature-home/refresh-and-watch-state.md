# Refresh and watch state

[Home task map](../../Sources/FeatureHome/README.md#where-to-look-first)

## Foreground and return refresh

Home and movie/series/episode detail register a visible surface with
`ContentRefreshCoordinator`. Platform timing and action choice live in
`ContentRefreshProfile`; views only perform the typed action they receive.

The top surface is the only one refreshed. Home refreshes silently when the
existing Continue Watching policy says it is stale. A series return re-fetches
the item, seasons, and server resume episode so the page can move to the current
season/episode; an explicit season choice is preserved. An episode return updates
only the loaded item's watch state — it does not reload children, change seasons,
or navigate. The parent series page refreshes when revealed after a long absence.
Home revalidates after every app foreground return, including a fast device
handoff. In-app navigation retains a 15-second return threshold; detail uses five
minutes on both platforms. Accepted coordinator requests bypass Home's age gate.
This intentionally adds a server recheck for short app switches. If the current
Home load already published resume data, a foreground request queues one follow-up
pass rather than being lost behind unrelated rows that are still loading.
First appearance does not duplicate loading. Popping back from a pushed page
restarts the detail's appearance task; `ItemDetailViewModel.loadIfNeeded()` keeps
a page whose load finished for the same source and language. If a watch-state
mutation touched the page or an episode of its series since the last server load
or return refresh, it runs the return refresh's server fetch instead, because only
the server can move a series' resume episode; a failed refresh stays pending. An
interrupted, failed or superseded load, one whose season list or series resume
lookup failed, or one whose enrichment was suspended by hiding the page, still runs
again; a kept page restarts an opening-season prefetch the hiding cancelled.
Collection and discovery loads, and a `reload()` after a server switch, do not
record completion, so those pages reload on their next reveal. The player's
full-screen cover does not hide the page, so closing playback reveals it
unchanged. Failed series refreshes preserve the previous context, and
cancellation/source-generation checks reject late responses.
Each mounted page owns its registration, including repeated pushes of one title;
the modifier cancels refresh work when the page is hidden or the profile resets.
Single-source playback uses the current detail model's `playbackSources`, not
the opening card's watch state, so refreshed progress reaches the mobile Play
button even when no server picker is shown.

App activation is delivered by `ContentRefreshLifecycleReader` rather than a
view-local `scenePhase` check, so suspend/resume and a long-idle return to Home
use the same path. See [state management](../state-management.md).

Continue Watching publishes once its own sources, library eligibility and series
identities have settled, including during silent refresh. It does not wait for
Recently Added, Watchlist or custom rows. Completing those rows cannot replace
the already-published resume answer or undo a newer local watch action.
No new cloud playback channel or cloud invalidation hint participates in this path.
Existing configuration, alias and watchlist cloud synchronization is unchanged.

Background share catalogue changes mark the next Home visit stale rather than
replacing the visible lineup during an idle pause. Return, explicit refresh and
local playback/watch actions remain publication triggers. Profile retirement and
authorization still fence asynchronous results.

A small native spinner sits at the title-facing edge of Continue Watching's reserved
status space, eight points from the heading on Apple TV, iPhone and iPad.
On mobile, the heading doesn't reserve room for an invisible browse
chevron between its text and the spinner. It animates (or shows a static symbol with Reduce Motion) only while that
row refreshes, not for unrelated Home requests. Available titles remain usable if
another source fails. A quiet status button opens error details and retry only
when selected; it never raises an automatic alert or banner. Existing empty-row
recovery remains available when no usable titles arrive. A confirmed empty response
clears Continue Watching instead of restoring yesterday's snapshot, and a failed
initial refresh cannot reveal cached Continue Watching as current data.
Provider timeouts and the all-source merge boundary are unchanged: this does not
promise instantaneous cross-device updates or remove a slow server's own latency.

`ContentRefreshReturnInteractionTests` runs the production movie and series
detail views in the TV and mobile test hosts. It changes fixture-provider data,
backgrounds/reactivates the app or pushes/pops another page, then checks the
rendered progress and episode Play target. Only the provider and absence
threshold are substituted; actual UIKit/SwiftUI lifecycle delivery is exercised.
`ContentRefreshSurfaceHostedTests` separately covers request cancellation on
cover, background, profile reset, identity change, and unmount on both platforms.
`DetailReturnHostedTests` mounts the production tvOS detail view and counts item
requests across a full-screen cover, a push/pop, and a remount.
The deterministic coordinator suite owns the exact production timing boundaries.

`LiveContentRefreshInteractionTests` is a separate opt-in tvOS simulator smoke
test for Plex and Jellyfin. It mounts production Home/detail views with real
providers, backgrounds the host, changes the dedicated test user's history
through an independent client, and waits the production 15-second Home or
five-minute detail threshold before returning. It checks movie progress,
series Next Up, and Continue Watching; it does not play media or install on
physical devices.

The runner requires `PLOZZ_LIVE_REFRESH_BROKER`, a loopback-only broker base URL.
`GET /{provider}/configuration/{scope}` supplies the in-memory session and
selected item IDs; `POST /{provider}/prepare/{scope}` establishes the initial
state, and `POST /{provider}/advance/{scope}` changes it while the app is away.
Providers are `jellyfin` or `plex`; scopes are `movie`, `series`, or `home`.
Only explicitly authorized test identities may be used. Credentials must stay
out of launch arguments, result attachments, logs, and committed configuration.
Without that opt-in, the live tests skip rather than impersonating a passing
server check.

`LiveWatchProgressTests.testRealMatchedEpisodeProgressSyncAndBriefEmbyNextUp`
uses `PLOZZ_LIVE_CROSS_SERVER_BROKER` to test the same episode on Emby and
Jellyfin. It checks a five-second Emby stop, switches the playback server, and
reads back both positions with cross-server sync off and on. The loopback broker
serves `/emby` and `/jellyfin` only for authorized test users. Before allowing
writes, it must snapshot the matched episodes, the Emby predecessor and their
parents, and be able to restore and verify the original history, including an
absent last-played date. Restoration is the broker's responsibility even if
XCTest exits early.

The five cases like `testRealFiveSourceMovieHistoryWebDAV` use
`PLOZZ_LIVE_MIXED_HISTORY_BROKER`. Each combines four disposable server viewers
(`/plex`, `/jellyfin`, `/emby`, `/silo`) with one read-only share (`/webdav`,
`/smb`, `/nfs`, `/sftp`, or `/ftp`). Start with the same unwatched movie at
zero progress. Each viewer must authorize writes to its `matchedMovieID`.
The test checks the share file's length and three byte ranges against the
original before seeding its IMDb ID. Before any writes, it requires the production
identity index to resolve exactly the five authorized copies. This exercises an
already matched share, not automatic metadata discovery or matching by filename.

Each source takes a turn as playback origin. The test reads back every copy after
an origin-only stop, a stop synced to a two-, three-, or four-account scope, a
stop synced to all five, and an origin-only reset. Copies outside the selected
scope must keep their previous positions even when the index matches them. The test compares the
merged card with the origin's native feed for every account subset containing
that origin. Teardown verifies the four original watched flags and positions
and rechecks the share file's size and modification time. Share history stays
in a temporary local profile. Server activity logs and last-played timestamps
are not restored by this test.

`testRealMixedSeriesUsesOnlyItsPlaybackSourcesEpisodes` uses
`PLOZZ_LIVE_SERIES_HISTORY_BROKER` and does not change managed-server history.
Use one catalog-matched series whose native feeds offer competing episodes and
at least one empty result. The broker verifies two consecutive WebDAV episodes
against the original files before supplying their series IMDb ID. With all five
sources enabled, Home must return the playback origin's exact episodes and
positions, or omit the series if that origin omits it.

`HomeLoadingLayoutTests.testLiveJellyfinCompletedEpisodeRemainsOnHome` reuses
the `PLOZZ_LIVE_REFRESH_BROKER` Jellyfin series scope in the mobile hosted target.
It seeds a five-minute resume point, then completes that episode independently.
It checks the exact episode in the production provider feed, progress policy,
fresh Home models, and one retained Home model across a silent reload. The
completed episode must leave and its successor must enter without restarting
or changing profiles. Include Next Up off is an explicit negative control,
not evidence that a reporter has misconfigured the setting. No media is
decoded; only the dedicated internal user's disposable history is changed.

The investigation of [#170](https://github.com/brandomoore/Plozz/issues/170)
confirmed that the provider, aggregator, progress policy and Next Up preference
implementation are unchanged between `release/071.6` and `021f7972a`.
Subsequent lifecycle work changes refresh delivery, while the mobile library-row
optimization changes duplicate equality work, not Continue Watching membership.
Passing a controlled live-server case does not resolve a report about another
server, user, series, or device; the reporter's exact missing title still needs
to be traced through Resume, Next Up, curation and presentation.
The current-branch check passed on iPhone and iPad simulators (Xcode 27.2,
iOS 26.2), including retained-model advancement, both fresh-load phases and
the negative controls. Local evidence:
`live-home-rows-9d2fd88f9d834092a3337de45d1faf98`. This was not a run of the
71.6 binary and did not reproduce or fix the reported failure.

## Continue Watching watch actions

A brief first play alone does not add a title to Home. If a media server includes
it in Continue Watching or Next Up, the card stays with its actual resume
position. This applies to combined and separate rows; queued progress does not
erase membership or override a dismissal. Shares still use local viewing history
to select a successor, not episode numbering alone.

When matched copies disagree, the server actually used for playback controls the
merged card's membership, progress and next episode. Before playback establishes
an origin, Home merges the available feeds. Turning cross-server watch sync off
changes which copies receive writes, not which feed Home follows. A failed
refresh can reuse that account's last feed from the same authorized Home session
and row configuration; a successful empty response clears it. An old launch
snapshot is not proof of the current server viewer's history.

With cross-server watch sync enabled, Home also mirrors a disappearance from
the playback origin. It must see the title in a complete account history and
later verify its absence from that same history (including Next Up). An age-out
counts; a capped row, outage, or failed page does not. Plozz dismisses only
confirmed catalog matches still listed on the profile's other active accounts.
It doesn't mark them watched or write to trackers. For episodes the match is the
series, so a peer can dismiss its own successor even if its episode number differs.
Native dismissals preserve progress where the provider supports it; Jellyfin
Next Up exclusions and media-share history are local to Plozz. With sync off,
the origin still controls the merged card, but other sources are left alone.

With tracker-only history, **Mark as Watched** sends movies and episodes to
the enabled trackers without changing server history. Season, series and
**Mark Watched Up to Here** actions resolve library episodes first and skip
episodes already watched in tracker history. They never send a container
as a scrobble. Server resets stay unavailable.

**Mark as Unwatched** is available for a watched movie or episode only when
every tracker contributing a watch supports removing it. Trakt, WeTrakr and
PublicMetaDB use individual plays. MDBList requires one dated match. Simkl
supports original TV episodes only: removing a movie would also delete its list
entry. Anime list counts, mapped aliases and display-only matches cannot authorize
a deletion. A connected tracker with no matching watch does not block the action.

On Apple TV, hold Select on the active season to mark it watched or unwatched.
Tracker-only **Mark Season Unwatched** requires a live episode list for that
season and removable plays for every watched episode. Plozz checks the whole
selection against one fresh read of all connected histories before removing
any plays. If another tracker reports the same show and episode number but
the episode IDs cannot be matched, Plozz withholds the reset rather than
clearing only one tracker. It never sends a season ID or deletes watches
from other seasons.

Plozz rechecks all active histories before writing. Incomplete reads, changed
matches or a lost grant stop the operation. Writes across services aren't atomic:
on failure, Plozz stops and refreshes rather than replaying a deletion. This
action doesn't change media-server history or clear playback positions.

In Continue Watching and Next Up, **Remove from Continue Watching** clears
the matching Trakt pause only after checking that its playback ID, title,
timestamp and progress still match. It never removes watched episodes.
Plozz hides the movie or series on this device for the current profile and
tracker connections until newer playback, including suggestions without a
Trakt pause. A failed Trakt removal leaves the card available to retry.
Home removes the dismissed title in place while refreshing the same viewer's
history. A connection or history-mode change still withdraws the old rows.
On tvOS, removing the card anchoring a long row keeps its neighbours rendered
at the current scroll position.
On launch, Continue Watching keeps its placeholder through the first tracker
read and library match. An empty result before the tracker responds is provisional.
Search and Discover update loaded cards as tracker history changes. After a
series selection, the card shows completion only when tracker history confirms
every eligible episode in that library selection, not just a matching count.
Live and restored episode rails apply tracker history after adding the parent
show IDs, so reopening a season uses the same match as an in-place refresh.
Continue Watching can resume a Trakt pause when the library supplies only
matching show IDs and a single compatible season and episode number. This
display match does not authorize imports, exports or server writes.
For Jellyfin and Emby, Plozz verifies indexed movie and series IDs against
the viewer's current library. A virtual view need not be a physical ancestor,
and an account-wide ID lookup alone cannot prove membership.
Repeating an already delivered manual Trakt watch requests a refresh without
recording another play that day.

With server history, in-progress movies, episodes and videos offer both **Mark as Watched** and
**Mark as Unwatched** in the shared TV/mobile menu. Mark as Unwatched resets
completion and saved progress, as if the selected item had not been started.
Home removes its in-progress card immediately and retains that reset while the
account-scoped server writes are queued, including after relaunch.
Queued resets retain the server playback timestamps already observed when the
action was chosen, so a server clock ahead of the device cannot revive that same
resume point. The same observed-time protection applies to watched and remove
actions. Genuinely newer server playback still takes precedence in Home and in
an already-open Continue Watching or Next Up **See All** view.
Other episodes are not reset; the provider's Next Up feed remains authoritative.
Existing cross-server sync preferences apply. External tracker history is not deleted.

**Remove from Continue Watching** is available on every playable card in Continue
Watching and Next Up, including a suggested episode that has never been started.
Outside those rows, the action still requires a resume point. Plex, Emby and Silo
receive a native dismissal; a refusal isn't converted into a progress reset.
Shares use their profile-scoped watch store. Jellyfin can clear a saved position,
but has no native Next Up dismissal: Plozz remembers the excluded episode for
this profile, server and user on this device. Jellyfin's own client can still
suggest it. Removal never marks the episode or its siblings watched.

### Delayed writes and live verification

Home admission alone is not sufficient protection against an old queued action.
The live test reproduced a removal that failed offline, survived restoration,
then cleared a newer server resume when retried. Before the retry, Home correctly
showed the newer episode; after the write, the server position was zero.
This is a demonstrated stale-write defect, not proof of the cause of #170.

The shared runtime now reads current server playback before delivering an explicit
movie/episode/video reset or retrying a failed completion. A timestamp newer than
both the action and that target's already-observed timestamp supersedes the write.
That target also leaves the optimistic overlay, even if another account is still
offline. Its original identity remains available for tracker metadata recovery;
persisted supersession flags filter UI replay, not the immutable target history.
A newer explicit action does not inherit the older action's supersession.
An unreadable item stays queued; authorization and profile activity are rechecked
after the read. Skipping a superseded target does not publish an old reset as a
confirmed server update. Ordinary progress checkpoints and first-delivery player
completions add no metadata read. Explicit reset identity survives serialization;
older remove/unwatch payloads are recognized without that new field.
Fully local timestamp-ordered stores explicitly opt out through
`PlayedStateWriting.usesLocalWatchStateOnly` and retain their own arbitration.
Timestamped-write conformance alone is insufficient: Plex also implements it
for profile-local extras, while ordinary movie/episode state remains server-owned.
Production Plex adapter tests restore queued remove/unwatch/watched actions and
retried completions against newer metadata and assert that no write endpoint runs.
The opt-in live detail lane repeats those four restored actions against real Plex
progress through a transport that blocks every write, including attempted ones.

This is a read-before-write guard, not a server transaction: it cannot prevent a
simultaneous remote play between the read and write, or establish recency when the
server omits its timestamp. Whole-season/show actions are separate bulk intents;
comparing a parent's timestamp cannot safely order every child's history.

`LiveJellyfinWatchActionTests` uses the authorized loopback broker described above
and calls the production menu coordinator, durable store codec, reconciler,
runtime applier, Jellyfin provider and Home model. Its secure-store backing is
isolated in memory; restoration recreates the store and reconciler, not an actual
process termination. It covers the three episode actions, failed writes,
restored pending suppression, later playback, newer server playback before retry,
new local playback replacing a queued removal, and season/show cascades. It does
not automate menu gestures or decode video.

The episode-action and newer-playback cases passed on iPhone and iPad simulators.
The expanded checks also exposed a separate server behavior: the
registered internal Jellyfin endpoint (advertising version 12.3.0) acknowledged
both legacy and modern whole-season/show watched endpoints without changing the
eight selected episodes. Direct provider requests reproduced this independently
of the outbox; clearing the parent position was not the cause. A separate
ten-second convergence wait and an independently seeded watched episode also
failed the intended watched/unwatched cascade checks.
Endpoint evidence: `live-home-rows-69220b1c5bae4b3b80d11bca3324ab32`;
bounded cascade evidence: `live-home-rows-522371b7a7c547adaeabf8224f7ca71a`.
Do not generalize that endpoint's behavior to every Jellyfin installation or
describe it as a permanent Plozz blacklist.

Known season/show actions now use the kind-aware shared watch capability,
including preceding seasons in Mark Watched Up To Here. Jellyfin/Emby validate
complete episode membership before the native write, independently read each
episode's played flag and resume position, and repair unfinished episodes
individually. Repaired state is verified again. The live server's recursive list
could reflect the parent's new flag while individual episode state was unchanged,
so neither HTTP success nor list summaries confirm delivery.
Normal leaf writes add no container reads and
other backends retain their timestamp-aware/native behavior. The outbox still
tracks a container as one destination: retries and concurrent playback within a
partially applied bulk action are not an atomic per-episode transaction.
The live cascade case now also restores the durable action after a failed write
before checking all affected episodes and subsequent playback recovery.

Earlier leaf-reset verification passed all six selected hosted cases across
iPhone and iPad, with zero skips:
`live-home-rows-400633da102745d3aa739d400834f6f3`. The broader tvOS package run
recorded 4,648 passes, 15 skips and one pre-existing Home row visibility failure
(`HomePresentationRowTests.testRetainedNativeRowsImmediatelyHonorDisabledLibraryAndItemVisibility`).
All seven server-playback delivery regressions and all 16 Home pending-outbox
regressions passed. Package evidence:
`.build/private-no-clean-tests/9cf60bb0519f4185a0eecd6c22385bd1`.

The container repair passed all eight selected hosted cases across iPhone and
iPad, with zero skips, including watched/unwatched season and show actions
restored from the durable queue, independent checks of all eight fixture episodes,
and subsequent playback returning to Home. Evidence:
`live-home-rows-5ce3a7096fa544459c2e08e00ce65468`.
The covering ProviderJellyfinTests, AppRuntimeTests and CoreModelsTests run
recorded 4,129 passes, 18 skips and no failures:
`.build/private-no-clean-tests/7bf4aab83491428fb1a446436663b5b6`.
Deterministic regressions cover Jellyfin/Emby, season boundaries, short pages
across 205 episodes, misleading list summaries, partial failure/retry, rejected
authorization and unchanged post-write state. This is not a replay of the
reporter's account or proof that the original #170 report is resolved.

## Detail watch-state updates

The shared `ItemDetailViewModel` applies account-scoped watch mutations to both
the displayed item and its separate source-picker records. Playing an SMB copy
must update a Plex-backed merged detail even when cross-server synchronization
is disabled, without changing the Plex copy's state. The next Play/Resume target
uses those same updated records rather than a stale pre-play position.

Local edits remain authoritative for the open page across delayed source
enrichment, snapshot restoration, and source switches while provider writes
converge. Metadata-only enrichment must not copy unified progress into an
untargeted physical source. Regressions cover the production stop notification,
source selection, completion, unwatch, and unrelated-account ID collisions.
