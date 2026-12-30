# AniListService

AniList stores title-level list progress, not individual plays. `updatedAt`
is an edit time, not a watch date. Follow `hasNextPage`, not the unreliable
page total. Check the viewer and descending media IDs on every history page.
GraphQL can return data alongside errors. Never publish that partial list.

## List writes

Require an explicit null `Media.mediaListEntry` before adding a planning
entry. An omitted field does not prove absence. Delete only the viewer's
verified `PLANNING` entry, using the entry ID, not the media ID. Imported
films can be labeled as series, so check the binding rather than its format.

Serialize the final read and write across playback, watchlist and export.
AniList cannot make the mutation conditional on the status read. Another
client can still change the entry between requests.

Playback can resume a dropped show. Never infer an absolute counter from a
later season's relative episode number. A reviewed export sets only
`COMPLETED` on an absent anime movie. If both AniList and MyAnimeList IDs
are supplied, they must resolve to the same title. Verify the returned
viewer, media ID and status even on HTTP 200.
