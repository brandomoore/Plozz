# SimklService

## Watchlist writes

Simkl moves a title between lists on Add. `/sync/history/remove` deletes
watch history as well as list membership. Before each watchlist write,
look up the current list with `POST /sync/watched`. Specify movie or show
because TMDb reuses IDs. Require exactly one lookup result.

Add only an unlisted title. An existing `plantowatch` entry already matches.
Preserve every other list without reporting planning membership. Remove only
a `plantowatch` entry with no `last_watched_at`. Dropping a show is a
separate move to `dropped`; undo moves it to `watching`.

The PIN integration shares request limits across profiles. Recheck the
credential and authorization generation after pacing, even if the viewer
switched back to the same profile. A successful response with zero remaining
quota blocks requests until at least the next US Eastern midnight.

## History

Check live activity before reusing a complete snapshot after relaunch.
Tracker-only unwatch is limited to exact original TV episodes, not mapped
anime or rewatches. Removing a movie would also remove its list entry.

Use the previous activity's exact `all` value as `date_from`. If either
the old or new `all` is null, read in full. Simkl does not paginate
`/sync/all-items`. On `max_items`, split by status and require every part.
Publish only if activity stayed stable. Deltas cannot show what disappeared.
Reconcile removals against a fresh ID list. Refresh the full playback set
after watch or pause changes. At 10,000 rows the response may be truncated.

Request `include_all_episodes=original`. Aggregate completion does not
identify episode plays. Only `paused_at` dates a pause, even when a playback
response includes `watched_at`. The watch date `1970-01-01T00:00:01Z` means
unknown in both directions.

Export only confirmed movie-catalog matches. Read `/redirect` without a
bearer and do not follow it. Verify the movie type and external IDs against
the canonical detail. Preserve other list states and paused sessions.
Send one movie with `is_rewatch: false`. A lost response is not safe to retry.
