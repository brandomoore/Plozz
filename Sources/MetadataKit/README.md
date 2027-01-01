# MetadataKit

External metadata fills gaps. The library owns playable identity, ordering
and curated text. A public discovery result is not proof of ownership.

## Identity and caching

- Reject a conflicting external ID before accepting any fields or passing
  IDs to another provider. Apply this to cached answers too. Include all
  known IDs, language and episode coordinates in enrichment keys. A result
  for a less specific identity may belong to a different work.
- A server's AniList tag can point to an unrelated show. For mixed TV and
  anime IDs, Upcoming checks the names and premiere year together. A later
  season's own start year doesn't contradict the original series year.
- Use series IDs for show lookups. An episode title and air year are not
  the show's title and premiere year. A series overview is not an episode
  description. Fill cast and crew gaps independently.
- Artwork misses persist. A cancelled lookup must not cache a miss and
  hide a valid image. A failed discovery read must not replace a cached
  feed with an empty one.
- Public feed reads can be shared across profiles. Apply library ownership
  and watch state outside the shared cache. A timed-out load still occupies
  capacity until it returns. Discard its late result if a new load owns
  the key.

## Language and artwork

Try sources that support the requested language before falling back to
English for missing text. TheTVDB uses catalogue identifiers, including
`pt` for Brazilian Portuguese and `zhtw` for Traditional Chinese.
Wikipedia translations follow language links from the matched article
rather than a fresh title search.

TMDB's CDN rasterizes SVG logos when the sized URL requests `.png`.
Prefer the requested language, then untagged logos, then English. Leave
unrelated languages to the next artwork source or the text title.

## Community skip markers

Fill missing segment kinds only. Never extend a server window with a
community interval. Separate credits intervals can surround a scene.
IntroDB's `post_credits` protects that scene by shortening or splitting
overlapping credits, not by extending them.

TheIntroDB `/v4/media` can return another episode even with
`tvdb_episode_id`. Keep the series ID separate and preserve the provider's
numbering:

- For explicit TVDB orders send `mapping` with TVDB or IMDb addressing.
  TMDB addressing ignores `mapping`. Use it only for TMDB numbering or
  when no order is supplied.
- An unrecognized order is not the same as a missing one. Skip requests
  for explicitly unknown orders, incompatible IDs or combined episodes.
  IntroDB cannot convert orders, so skip it for explicit non-aired orders.
- Omit unknown runtime. `duration_ms=0` selects a distinct release group.
