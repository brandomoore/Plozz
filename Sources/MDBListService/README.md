# MDBList

Optional, profile-scoped MDBList access for Apple TV, iPhone and iPad.
Connecting or reconnecting starts playback tracking for that profile and grant.
Restoring or refreshing credentials preserves the tracking choice. Watchlist sync
requires separate confirmation. Disabling and re-enabling either creates a new
admission, so work from before the pause cannot be sent under the new permission.

## Registration

Register separate **Device Code** and **Public PKCE** apps at
<https://mdblist.com/developer/>. Put their public identifiers in the ignored
`Config/Secrets.local.xcconfig` as `MDBLIST_DEVICE_CLIENT_ID` and
`MDBLIST_PKCE_CLIENT_ID`. Do not supply a personal API key or a client secret.

Apple TV uses device authorization. The browser flow uses S256 PKCE, a random
state and the exact callback `https://plozz.app/auth/mdblist/callback`. Register
this URL on the Public PKCE app. Mobile builds without the verified
`webcredentials:plozz.app` association can use the device flow instead.
The fallback in [pairing-links](../../web/pairing-links) never exchanges or
displays callback parameters. A new Worker route requires deployment separately.

An interrupted approval poll backs off and reuses the same device code until
its original expiry. The initial request and browser code exchange are not
replayed. Explicit diagnostic submissions distinguish the device request,
approval polling and browser exchange without including codes or tokens.

The authenticated MDBList API requires `write` scope even to browse. It grants access to profile,
lists, Watchlist, ratings, collection and playback information. The service
uses bearer authentication, decodes only the username from `/user` and never
puts credentials in a URL. See the [authentication contract](https://api.mdblist.com/docs/authentication/).

## Grant lifecycle

[CoreTrackerAuth](../CoreTrackerAuth) owns Keychain storage (`mdblist.oauth`),
single-flight refresh and coordinated encrypted sync when enabled. The issuing
registration stays with a grant so a device can refresh a browser sign-in and
vice versa. Rotation preserves the grant identity; a new sign-in replaces it.
Disconnect removes the coordinated grant before requesting remote revocation.

`MDBListClient` binds to one activation and one grant. Retained clients reject
requests and late results after a switch, even after switching back. Its list
cache belongs only to that client. Use `connectionID` for stable profile/grant
identity and `validatedConnectionRevision` only for a render key. Neither a
render key nor a previous successful status lookup authorizes a new request.

## Lists and title ratings

The Home picker accepts public `https://mdblist.com/lists/owner/slug` links
without signing in. It reads the website's `/json` feed without cookies or
credentials, suggests a row name from the slug, and keeps up to eight feed
snapshots in memory for 24 hours per profile activation. No tracking or sync
is enabled. A feed can only show the entries the website publishes.

The connected picker also reads the account's own and liked lists. If it cannot
decode the ranked, combined My Lists response, it requests the original lists
once without those options. Only an empty array means no lists. A second
failure offers Retry and retains redacted response facts for Send Diagnostics.
Only profiles allowed to discover titles can search public lists. Search requires an explicit
nonempty query; there are no suggestions. `/lists/search` returns an array,
with `X-Has-More` or `X-Total-Items` for pagination. Without either header,
a full page offers another request. Connected link lookups accept a metadata
object or an array. A single public list opens directly and retains its public
path for use after disconnecting. If the same link has separate movie and TV
lists, the picker offers both and saves the selected numeric ID only.
Private lists must be chosen from the account; shared tokens and credentials
in links are rejected.

Plozz reads existing lists in MDBList order. Create, edit and reorder lists
and their contents on mdblist.com. Changing a Home row does not change the
source list. The personal Watchlist is separate and remains editable in Plozz.

Home keeps up to 128 API pages in memory per connection for 24 hours.
**Trackers → MDBList → Refresh lists** expires both caches and requests a Home
reload. A network outage can reuse an expired page; denied or missing lists cannot.

Title actions require an unambiguous, item-level TMDb ID. Personal ratings
use half steps from 1 to 10 for movies, shows and individual episodes. Movies
and shows can also display attributed aggregate scores on request, respecting
the profile's rating visibility, spoiler protection, source order and per-category selections.
These scores never replace server metadata. Rating and Watchlist changes from
the title's MDBList menu require a live connection.

## Tracking and history

The [API schema](https://api.mdblist.com/schema/?format=json) accepts
`min_progress=90` on start, pause and stop. Live start/resume, pause and
seek/periodic updates stay below that boundary. The shared player-clock outbox
owns partial stops and completions. A completion posts its original timestamp
to `/sync/watched?report_added=true`, never also to `/scrobble/stop`. MDBList
merges plays within 12 hours, including repeats from another client or plugin.
Turn off **Track playback** if another integration already reports playback.

Manual movie/episode watched and unwatched actions use the same scoped outbox;
unwatch removes watched status, not individual plays. Server imports do not
echo to the tracker. Episode writes prefer an exact episode ID; live progress
requires TMDb numbering or independent confirmation against the parent show.
Multi-episode files, unsupported media and ambiguous identities are skipped.
All sources use the same boundary; a source without catalog IDs or a measured
file duration cannot supply equivalent tracking.

The history reader pages current movies and episodes, then folds the server's
30-day journal into that snapshot using `server_time`. Expired windows rebuild
from scratch. Removals withdraw MDBList evidence; they do not erase a server's
own history. Paused sessions are read afresh. Continue Watching and Next Up use
the existing authorized-library projection only when tracker history is chosen.
Server import, ongoing sync and reviewed export are separate choices; export
requires a TMDb ID and skips existing watches and conflicting sessions.

## Watchlist

Opting in registers the account with Universal Watchlist. Native entries are
read through all cursor pages on refresh and kept as membership evidence, not
copied into permanent Plozz intents. Adds and removals use the existing durable
batched reconciler. Ambiguous aggregate receipts require membership readback.
Disconnecting or disabling sync withdraws this destination and invalidates
pending writes for its old admission.

## Capability and validation matrix

| Area | Plozz behavior | Limit or remaining check |
| --- | --- | --- |
| Account | Device code on TV, PKCE on mobile, refresh and disconnect | Verify both registrations, callback handling and revocation with a live account before distribution. |
| Discovery | Search, public links, owned and liked lists, including authorized private lists | No shared-token links, social feed or dynamic rule editor. Public search requires discovery access. |
| Lists and scores | Read-only movie/show lists, personal ratings and attributed scores | Test mixed and large live lists, ordering and account limits. |
| Library matching | [Home, preview and See All](../../docs/feature-home/library-browsing.md#mdblist-rows) validate playable matches for the active viewer. | Test Jellyfin and Plex separately, including restricted viewers. Silo and network shares depend on indexed identities. |
| Watch history | Reporting on connection, reviewed transfers and tracker-based progress using existing rows | Test resuming on another device and duplicate reporting with a server plugin. Ongoing two-way import is limited to eligible media shares. |
| Profile sync | Home preferences transfer list IDs, public owner/slug pairs, titles, filters, rotation, pins and manual order. Credentials use separate coordinated storage. | Verify actual iCloud convergence and account switches on two devices, including older clients. |
| Reliability | Scoped retries for playback and Watchlist, journal fallback, bounded list cache | Measure the shared account quota under real use. A cached page is not an offline copy of a list. |

Library inventory export and a separate dropped-shows view are not included.
History export is not library export. Review the service terms, metadata and
artwork rights, and privacy disclosures before publishing.
