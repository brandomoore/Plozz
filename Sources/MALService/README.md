# MALService

MyAnimeList can omit `my_list_status` even for a listed title. Explicit
null means absent. For an omitted field, check the complete authenticated
list before writing. The initial owner check can reuse the connection
check for the same grant and token. Verify the final owner with MAL.

Read all statuses with `nsfw=true`. Default filtering can hide the very
entry a write needs to protect. This does not grant library access. Validate
the next link's origin, path and contiguous offset. Rebuild the request
with just that offset rather than sending credentials to the supplied URL.

## List writes

Add only absent titles. Delete only a verified `plan_to_watch` entry with
`is_rewatching=false`. A missing rewatch flag is not false. Serialize the
final read and write locally. MAL offers no conditional update or delete
against the status read.

Episode counts are title progress, not a play log. Never turn them into
individual episode writes. Without a native ID, a queued completion needs
a unique reciprocal first-season match through both TMDb and TVDB.
Reviewed export sends only `status=completed`
for an absent movie via `PATCH /anime/{id}/my_list_status`. The response
identifies neither owner nor title. Verify completion with an independent
authenticated read of the exact target.
