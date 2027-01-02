# ProviderJellyfin

Jellyfin and Emby share the MediaBrowser implementation of `MediaProvider`.
Keep the differences below at the API boundary, not in Home or the player.

## Viewer history

`/Items/Resume` and `/Shows/NextUp` are complementary. A valid response
from one can supply Home when the other fails. Prefer Resume on duplicate
IDs, even for brief progress. Series-specific Next Up can include resumable
episodes because some servers omit those from scoped Resume. A missing
series last-play date is not proof of inactivity.

Global Home uses the signed-in user's history, not the catalog visibility
list. An explicit library scope uses `ParentId`. An empty scope makes no
requests; an empty result never justifies retrying account-wide.

In tracker-only mode, an index hit is not proof of library membership.
Some servers ignore `ParentId` when `Ids` is present. Check physical titles
against a parent or ancestor. For parentless titles without lineage, verify
that the unscoped query can read both the view and a candidate, then that
the recursive scoped query keeps the candidate but excludes the view itself.

For numbered tracker progress, locate the episode in a season window.
Episode number is not an offset in sparse seasons. A zero total beyond the
end may need confirmation from offset zero. Continue across seasons with
`StartItemId`, not both cursors. The first result must match the requested
ID. Missing or incompatible windows fall back to the verified show's
roster, never to server watch history. Request `ProviderIds` on both
season listing routes so rails and detail can match the same exact plays.

## Episode identity and order

Jellyfin normally uses `/Shows/{seriesId}/Episodes` with the season ID and
`IsMissing=false`. Do not retry an empty season as a folder. A virtual
episode can have full artwork and still be missing. An absent `MediaSources`
array alone does not mean a file is missing.

Recognize Remux by its `Remux` object, not the server name. Omit `IsMissing`
for dated previews. Detail can defer release to a later schedule date on an
exact series IMDb ID, season and episode match. Home trusts the user's
Resume and Next Up without schedule requests. Still exclude placeholders,
restricted items and unverified future episodes.

Jellyfin series totals can include specials. Discover season zero with
`/Items`, `UserId` and `IndexNumber=0`; the legacy user route can ignore the
filter. Use current viewer counts for the correction. Emby already excludes
specials. Do not subtract twice or mark a specials-only show complete.

## Browsing

- Explicitly request `SortName`, `DateCreated`, `ProductionYear` and
  `PremiereDate` for saved Home sorts. Emby can omit release fields.
- Remux can interpret `SortName` as the catalog default. Use `SeriesSortName`
  for explicit movie and series title order, including alphabet jumps.
- Let the server choose grouping on unfiltered, name-sorted movie Browse.
  Disable it for filtered inventories with Jellyfin's `CollapseBoxSetItems`
  or Emby's `GroupItemsIntoCollections`. A grouped alphabet jump needs
  actual pages: predicates may count members before replacing them with a
  differently named BoxSet. Never send a synthetic Collections ID as a parent.

## Watch-state writes

Use session-less `UserData` for resume writes. Emby resets an omitted
`Played` to false even on success. Read that user's current item every
time and send the flag explicitly. Never default or cache it. Fail the
write if the read fails. Only Jellyfin may fall back to reporting a stop
when the endpoint returns 404; that can terminate a live session.

A season or series summary can reflect a successful parent write while
its episodes remain unchanged. Validate the full descendant list, issue
the native action, then verify each episode individually, including its
resume. Repair only unfinished children and read them back. A partial
failure retries the container, not a per-episode checkpoint. The parent
timestamp cannot protect a concurrent play of a child.

## Remote control

A server offers controls only after the session declares
`SupportsMediaControl` and holds an open socket. Keep `PlayableMediaTypes`
empty, or clients offer to start titles here. Jellyfin drops the session when
its last socket closes, so close it after the stop report. A paused session
disappears after five minutes of silence; the paused check-in prevents that.

Emby attaches the socket to the app name stored with the access token, not
the one in the request. Playback reports and capabilities leave the name out
so older sign-ins don't split into a playing session without controls.

## Playback negotiation

Browsing metadata cannot establish version count. A bridge can expose one
generic source until `PlaybackInfo`. Keep inventory off the Home path:
even a GET can trigger STRM refresh and probing. Jellyfin uses GET. Emby
needs POST with `IsPlayback: false` and `AutoOpenLiveStream: false`; a
bodyless request can trigger negotiation or fail.

Keep inventory and negotiation serialized per server. Only share inventory
for the same client, viewer, item and revision. Cancelling a reader does
not end an in-flight transport. A negotiation response can still require
session cleanup. Do not automatically replay a POST after a timeout.

Keep the selected source's ID, tracks and runtime together. Never substitute
another file when an explicit choice disappears. Some bridges supply a
playable-looking “No streams found” clip. Match the precise placeholder
identity and path or remote marker, not keywords in a filename. An empty
or failed response is not evidence that all sources are placeholders.

Original quality has different wire values:

- Jellyfin needs explicit null bitrate limits. Missing keys restore 8 Mbps.
- Emby needs the signed 64-bit maximum in the request and profile. Null or
  omitted limits can force conversion. If Emby copies that ceiling into an
  encoder target, bound it to the source video or container bitrate. Fail
  if neither is known. Preserve lower targets and user-selected limits.

For full H.264 conversions, request SDR separately from eight-bit depth.
Emby uses `h264-videorange`, Jellyfin `h264-rangetype`. Neither the URL
nor the requested profile proves the encoded range. Use measured output;
do not overwrite source facts or constrain video-copy remuxes.
