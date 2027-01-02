# ProviderPlex

Plex Media Server (PMS) owns local library items and playback. Plex cloud
IDs are not local rating keys. Keep [Plex Home credentials](../FeatureAuth/README.md#plex-home)
separate from library access.

## Viewer and library identity

- A rejected `/library/sections` can mean this viewer has no shared
  libraries. Return an empty inventory only if a successful cloud resources
  lookup omits this server and the viewer token still matches. A failed
  lookup or an existing server grant does not establish an empty library.
- Validate manual aliases with `/identity` before sending credentials.
  The photo transcoder authenticates its nested source separately. Preserve
  source query parameters, replace old tokens and encode the inner URL
  separately from the outer query.
- A short search hub can omit the film but include its series and episodes.
  PMS can also ignore title filters. Check recovered titles locally and
  reject hits without a section ID when libraries are excluded.
- Watchlist `includeFields` must include `Guid` as well as `guid`.
  Otherwise Plex can silently ignore `includeGuids=1`.
- Use the series `episodeOrdering` preference. Missing and unrecognized
  orders differ. An episode's TVDB GUID does not identify the show.
  See [community markers](../MetadataKit/README.md#community-skip-markers).

## Collections

Use `/library/collections/{ratingKey}/children` for static and smart
collections. The metadata children alias can return HTTP 200 and zero
items for a populated smart collection. Use `includeOptionalElements=Stream`;
`includeElements` is a whitelist that can remove membership records.

Missing episode counts do not mean unwatched. Fetch missing aggregates
by rating key and apply only watch state. Keep the collection's order
and artwork. Reject incomplete pages rather than guessing.

## Playback and reporting

Request `checkFiles=1` for version selection and playback. Exclude versions
with missing or inaccessible parts, but keep the original `Media` array
indices for PMS transcodes. Omitted file flags do not mean a file is missing.

PMS uses GET for writes and session actions. Do not coalesce them or the
metadata reads that authorize writes. See [sharing and retry](../CoreNetworking/README.md#sharing-and-retry).

Timeline reporting can record a completed play. Before scrobbling a movie
or episode, reread its metadata as the same viewer. Skip the write if it
is already watched with no resume offset. An unfinished rewatch can still
have a positive play count.

PMS can acknowledge progress on extras without saving an offset. Keep the
local fallback limited to confirmed extras and scoped to profile, account,
server and effective Home user. Prefer newer server progress.

Each play needs its own `X-Plex-Session-Identifier`, even for the same
rating key. Report a replaced rendition's stop with its outgoing ID.
Use the same ID for decision, stream, ping and stop. Direct files need
reporting identity but no transcoder maintenance. Await cleanup even when
the caller is cancelled.

## Streaming transcodes

The player uses container indexes. Translate them to database stream IDs
from the selected version only for server negotiation. PMS can ignore
audio selection in the URL alone. Before negotiation, await
`PUT /library/parts/{partID}?audioStreamID={streamID}&allParts=1` for the
current viewer. Do not make that write for direct playback.

Advertise WebVTT as a separate HLS subtitle target. Bitmap burn-in needs
video conversion. At bounded quality, copying the original audio alongside
that video can exceed the total bitrate budget.

Omit `download=1` on original playback and scrub requests. It can create
spurious download activity in PMS. See [offline tracks](../MediaDownloads/README.md#download-quality-and-tracks)
and [music delivery](../FeatureMusic/README.md#flac-and-spatial-music).

## Cinema Trailers

The selected queue row can be a trailer. Accept clips only before the first
feature and only if that feature matches the requested movie. Send
`extrasPrefixCount=0` for pre-roll alone. Never retry a possibly delivered
queue POST on another address.

Transcode `iva://` trailers by rating key. Do not play their part paths.
For signed HTTPS promotions, verify the asset against fresh metadata,
send no PMS headers and retain only the asset ID in history.

## Live TV tuning

Tune by native channel `id`, not display number `vcn`. A lost response
can leave a tuner allocated, so do not retry on another address.
`MediaSubscription` can wrap `MediaGrabOperation`. Ignore `Timeline` and
`AlsoAiring` guide entries when selecting the stream and cleanup session.

## Remote control

PMS holds `/player/proxy/poll` for about 37 seconds and answers 204 when
nothing happened, so it needs the playback timeout. While it waits, Plozz
appears in `/clients`. Don't register with plex.tv as a player: cast menus
would then offer Plozz for titles it can't start. A dashboard's Stop arrives
in the next `/:/timeline` response instead, with termination code 2006.
