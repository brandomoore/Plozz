# Home rows and loading

[Home task map](../../Sources/FeatureHome/README.md#where-to-look-first) ·
[Viewer journeys](../features/home.md)

## Home loading

Replacing the TV shell's Home model restarts loading even with identical
row settings. A tracker revision change during the first load must restart
it for the authorized viewer.

Use the authorized viewer's prepared snapshot for stable rows and the
hero. Never treat a launch snapshot as current Continue Watching evidence.
Keep that row's placeholder until live history and library matching are
ready. Cold storage preparation must not block the first frame.

On TV and mobile, restore bounded Recently Added, server and custom previews
only for the same resolved viewers, credentials and library settings. Replan
against today's visible rows and saved queries. A preview is not a complete
inventory for sorting or browsing. History, shared feeds and MDBList keep
their own freshness and access rules.

Restore is not a server check. On launch and foreground return, keep usable
cards interactive and show refresh status beside the row heading until its
own response arrives. Show failures beside retained cards; don't renew the
age of an unavailable source's preview when saving another row.

Give inventory, each global feed and per-library work independent capacity.
Let bounded custom previews advance independently of full-inventory queries.
Run sorted collections and playlists before whole-library sorts without moving
their rows. Reuse a completed merge only within the same refresh and for the
same ordered sources; never reuse a partial result.
Keep up to three inventory page requests in flight. For library-only mixes
with a distinct known server per source, overlap up to six in total, still
at most three per server.
On Apple TV, give a visible full-library query priority over automatic
identity indexing at launch and on profile changes. Release indexing when
Home settles, with a bounded fallback independent of other startup work.
Start eligible library rows as soon as their inventory arrives. Within a
global row, combine its sources before publishing so deduplication and
ordering do not depend on response speed. Do not wait for unrelated rows.
In particular, completing another row cannot republish Continue Watching
over a newer local edit.

Publish cards, loading state and failures together after reconciling pending
writes. A partial failure must not replace focusable cards with an error.
Keep usable rows during a silent refresh. A successful empty answer clears
old cards; an outage does not establish emptiness. Do not replace a good
launch snapshot with a transient empty aggregate.

Distinguish three interruptions:

- SwiftUI can replace the view task while Home prepares settings. A waiting
  replacement retries cancelled preparation, but should not duplicate
  aggregation already owned by the model.
- Setup or Settings can suspend the retained model. Cancel pending work,
  keep settled cards and resume with the final library choices. A visibility
  change during loading requires a replacement pass even if Home is covered.
- Replacing the viewer or account scope permanently invalidates the old
  model. Do not wait for `deinit`: an outstanding load can retain it.
  Late responses and queued reloads cannot publish for the next viewer.

## Mobile Home loading geometry

Use the same scroll tree, row order and hero visibility for loading and
loaded Home. Reserve each configured row's measured height eagerly; mount
the rail content lazily. Letting offscreen content determine height shifts
the scroll position as responses arrive. Keep artwork and captions within
the reserved layout. A hidden hero reserves no height.

Known navigation libraries can reserve slots, not authorize requests or
supply cards. Match Server may reuse only this viewer's saved arrangement.
Do not flash fallback labels before the server answers. Keep custom rows
pending for their own sources, not just until the server rows finish.
Only MDBList-dependent work needs to wait for its reader.

Profile entry uses what Home actually draws: a usable hero, media in the
first ordered row, or settled empty/error content. A lower row finishing
first is not readiness. Artwork decoding is not a prerequisite.

## History scope

Global server Continue Watching and account-wide Next Up follow the active
server user, not catalog visibility. Do not expand a global request into
per-library calls. A catalog outage need not invalidate successful history.
An access denial is different: do not retain that account's cards.
Explicit library rows still respect their scope.

Tracker-only history has no server-history fallback. Read enabled trackers
concurrently and publish the combined result, not successive partial
unions that can revive old pauses. A failed reader may retain its last
snapshot for the same grant. Withdraw disconnected readers. With no
trackers, the row stays empty.

## History failures

Match tracker records to playable items in the viewer's eligible libraries.
An index hit alone is not enough. For [Jellyfin and Emby](../../Sources/ProviderJellyfin/README.md#viewer-history),
resolve up to eight verified shows together when all support targeted reads,
or four when a full episode list is needed.

- Compatible numbered history can come from multiple trackers. Look up
  the paused or last watched episode, then advance only far enough to find
  a playable successor. Recheck known IDs against the live server. Always
  check for new successors at gaps and finales.
- If the newest watch is missing or unplayable, try the previous watch.
  Use the full show roster for longer gaps, ambiguous numbering or ignored
  cursors. A verified finale must not revive earlier episodes.
- AniList and MyAnimeList counts or verified season ranges can locate a
  window. They cannot create library episodes. Unresolved ranges need the
  roster. Fill missing series art from the verified parent without replacing
  episode stills.
- Discard incomplete bulk episode pages before trying individual shows.
  Keep other verified matches, but stop issuing reads on a rate limit or
  a second recoverable failure. If a failure leaves no usable matches for
  the requested shelf, surface the error instead of reporting it empty.

On an empty row, targeted reads can supply a
[verified preview](../../Sources/CoreModels/README.md#tracker-continue-watching)
and a [hero opener](hero-and-trailers.md). Wait for a preview or completed
read from every account sharing the tracker history. Merge only cards newer
than all outstanding shows across those accounts. Reconcile pending local actions
before showing it. The final read still owns errors, persistence and row
completion. Withdraw the preview on cancellation, lost access or viewer
change. Never commit a partial result in those cases.

## Row customization

Use the same profile-scoped row identities for planning, editing and display.
Titles, current recommendation subjects and positions are not stable IDs.
Editing available rows must preserve unavailable rows and their order.
Match Server follows changes until a manual arrangement edit. Edit the
saved order, not the day's shuffle. Keep custom row definitions separate
from their placement and visibility.

Resolve the Continue Watching tap action from the row kind and profile
preference. Do not apply direct play to ordinary cards just because an
item has progress. An editor preview is not a live feed or a launch snapshot.

## Recently Added watched filtering

Filter combined, per-library and recognized server Recently Added rows by
kind, not their display titles. Keep raw candidates for watch changes and
toggle reversal. The Home filter does not change the hero's source feed.
Filter the bounded candidate window before applying the display limit.
A short or entirely watched window does not justify scanning the catalog.

Use current completion, not historical completion alone. A partial rewatch
can be resumable. A series or season with unfinished episodes on a selected
copy stays visible. Do not infer completion from a percentage.

Jellyfin and Emby group the native Latest feed. A new episode can move a
show forward without changing its creation date. For expanded results,
widen the limit and use the resulting shelf; do not concatenate slices
from differently grouped responses or substitute a Date Added grid.

## Upcoming

Combine viewing history, the viewer's watchlist and personal requests,
not household requests. A caught-up series may be absent from Next Up;
a first unfinished episode may lack parent history. Read both the library
and the combined history feed. Skip optional recency enrichment, not Next
Up membership. A discovery failure is not a confirmed empty library.

### Dropped shows

Apply the profile's drop decisions when presenting history and Upcoming,
not by deleting library items or watch evidence. Undropping must be able
to restore a show without waiting for another provider scan.
