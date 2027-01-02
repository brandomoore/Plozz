# Profile-scoped media-share work

## Policy

Catalog storage is shared between profiles; automatic work is not device-wide.
An automatic directory scan, local sidecar/artwork pass, or external metadata
request may run only for a media-share account included in the active profile
with an enabled indexed library. Before profile admission, automatic work is
closed. Home row preferences, merge settings, and navigation layout do not
change this policy.

An explicitly configured Movies or TV root uses its stable library toggle.
Legacy automatic roots share one physical catalog across Movies, TV Shows, and
Anime: any enabled category can require a directory walk of that root. Disabling
one category cannot prevent discovering the other categories in an intermixed
directory tree. Disabling the source, or all its indexed categories, pauses its
automatic work. Raw-file browsing alone and Personal Videos do not require an
automatic media catalog scan.

## Ownership and propagation

Both platform shells use the same observation-driven scope controller. It reads
profile admission, active account membership, and the current profile's library
visibility model, including replacement of that model during profile changes.
Each changed snapshot has a monotonically increasing revision.

The runtime forwards the scope to the catalog coordinator. Production starts
with an empty scope, so first-use catalog registration cannot outrun profile
selection. Coordinator and scheduler reject stale revisions and recheck
eligibility after asynchronous admission boundaries. Preferred-account ordering
remains a fairness/cache priority, never permission to run an excluded source.

## Pausing and resuming

Disabling a source cancels its automatic scanner and metadata work. Its exact
transport generation drains under the existing lifecycle owner, without
blocking unrelated enabled sources. No replacement work overlaps a draining
generation. The scanner's cancellation/checkpoint path preserves its frontier;
metadata queues and retry budgets remain durable. Pausing must not prune the
catalog, erase artwork, mark an interrupted scan complete, or keep a worker
polling when all queued work is ineligible.

Re-enabling a source resumes eligible registered work, respecting existing
scan throttles, playback admission, and foreground-only operation. Cached
catalog reads remain available without authorizing scans. Status distinguishes
paused execution from a completed scan, preserving the last completed date.

Catalog opening and migration use one actor-confined SQLite handle. A cancelled
or contended open never exposes it to readers. If a statement still owns the
handle, retry waits for its owner to finalize it before reopening. A completed
schema rollback still allows legacy flat metadata reads.

Artwork reference context uses a persisted account/credential-revision marker.
Unchanged catalogue access, including after relaunch, checks that marker without
enumerating artwork or starting a write transaction. A changed context backfills
legacy artwork IDs and rebuilds references before committing the marker; new
artwork gets its ID on upsert.

When a clean scan needs reconciliation, filename-ID projection resolves movie
representatives in one grouped catalog query rather than one lookup per movie.
The earliest member still owns the group projection even when only another
member has explicit IDs; conflicting IDs remain omitted.

For regular files, NFS listings and stat expose the server's filesystem and file
IDs, size, and full modification/change timestamps as one catalog change token.
An unchanged scan can keep a parsed NFO's identity available during foreground
history comparison. A changed token invalidates that evidence; missing usable
attributes retain the scan-bound reread. The token is not a playback ETag.

## Folder covers

Browse Files shows the picture stored in a plain folder (`folder.jpg`,
`poster.jpg` and the other poster names) on that folder's tile. Folders already
recognized as a title or season keep that title's artwork, and the raw file
browser stays without covers. Name sorting puts navigable folders first in
either direction. A folder recognized as a film sorts with the films.

A folder that a scan has listed is answered from its artwork inventory without a
request, including the answer that it has no picture. A folder no scan has listed
(raw browsing alone, Personal Videos, or before the first scan), or one named like
a folder of extras, whose pictures a scan does not record, is listed when its
tile loads its image, never when the folder around it opens. The listing happens
before the image cache takes a download permit, so a slow share delays only its own
folder tiles. Listings run one at a time on a session that closes with the last
waiting tile. Only two loads per share start their deadlines at a time for
these folders. The last 1,000 answers are kept in memory. Browsing again after
five minutes or relaunching gets a fresh reference. Unchanged pictures with a
reliable file fingerprint can reuse their resized image on disk.

If a picture is invalid, inaccessible or has changed during the read, the load
tries one more candidate. Access failures are retried on the next refresh;
invalid file versions are skipped while in the bounded rejection cache.

## Device-wide scan budget

The app's catalog coordinator admits at most two directory scans at once across
all registered shares. Each starts with four readers. For 256 or more folders
at one level, one scan can try an extra reader once all four have each
listed a folder at that level. After the extra reader succeeds, the scan
can add one reader per completed listing, up to one extra per 32 folders
(28 extra at most). Browsing or a listing error stops expansion and retires
extra readers. A regular reader retries any folder an extra reader couldn't
list, so a server's connection limit doesn't make that folder disappear.
The permit covers traversal, catalog reconciliation, and connection teardown.
Cancellation cannot free capacity while the old scan is still draining.

Waiting scans do not open transport connections or block cached catalog reads,
raw browsing, or playback admission. Profile exclusion, account removal,
credential replacement, and app suspension cancel queued work through the same
generation fences as active scans. A cancelled wait never stamps completion.
Eligible queued scans run in arrival order as capacity becomes available; a
large or slow scan can delay indexing a later source, not reading its existing
catalog. This deliberately trades total indexing speed for lower resource
pressure.

Browsing any share, including an unregistered raw-file source, signals the
coordinator's shared scan pacer. All admitted scans briefly slow replacement
directory requests, with bounded delays so continuous browsing cannot stop
indexing indefinitely. Metadata retains its separate, already serialized
scheduler. These limits do not throttle user-requested media-server or playback
traffic.

## Explicit work

`Scan now` authorizes the requested scan and its ensuing metadata pass, even
when the source is disabled for the active profile. The explicit intent travels
with that work through queueing and suspension; it is not an account-wide
override and cannot leak into later automatic polls. Explicit item refresh
similarly authorizes only that item. These user-requested actions still obey
foreground, playback, credential, and account-removal fences.
They also obey the combined scan budget.

## Verification

Cover disabled-source registration and polling, source/library toggles,
profile changes, startup admission, stale revisions, cancellation-insensitive
I/O, cached reads, resume, one-off work on excluded sources, and the absence of
idle polling. Preserve existing playback, foreground suspension, scan
checkpoint, metadata retry, and cross-account serialization coverage.
The twenty-share performance scenario and its limits are documented in the
[simulator performance lab](performance-lab.md#many-share-scan-pressure).
