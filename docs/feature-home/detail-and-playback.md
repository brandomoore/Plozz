# Detail and playback selection

See [Movie & Show Details](../features/movie-and-show-details.md) for the
viewer's actions.

## Item detail

The opening card identifies the title. It does not own watch state after
the page loads. Resolve Play again from current sources at activation,
even if the picker has only one server.

A rescan can leave the index pointing to a deleted movie ID. If an automatic
choice returns Not Found, retry the validated movie the viewer tapped once,
on the same account. Exclude the stale ID from later choices. Never use
this fallback for an explicit edition, an unverified card or an access error.

The picker identifies a choice across accounts and editions. Its ID is not
the provider's file ID. Use [playback retargeting](../../Sources/CoreModels/MediaItem.swift)
to recover the owning account, item and file before reconciling resume.
Keep each edition's files in provider order, with the opened item first.
Selection and ranking must not reorder a server's list.

## Series

Keep the show's description and ratings separate from the episode behind
Play. Resolve versions and resume against the episode's sources. A series
record can otherwise overwrite an episode's saved position.

Plex and Jellyfin season counts can miss partial progress. Consult the
selected provider's resume data, not the episode that happened to be on
the opening card. A cached season can be truncated. Don't use it to pick
the next episode automatically.

When switching servers, carry season and episode numbers across, not
provider-local IDs. Identical season IDs can refer to different shows.

## Related loading

Only public recommendations belong in the shared cache. A sparse opening
card can start that request, but reuse it only if the full query still
matches after detail loads.

In library-only mode, the index supplies candidates, not display records.
Batch lookups by authenticated account, never just by provider or raw ID.
Validate the returned account, item, kind and catalog identity. Retry
missing or invalid batch entries individually before searching.

Apply the account's library exclusions to both indexed matches and search.
If any library is disabled on that account, a copy with no known library
cannot prove ownership. Discard results if the viewer's scope changes.
When external recommendations are allowed, use the scoped index without
adding a private lookup for every suggestion.

## Request status

A local [Seerr request](../features/seerr-requests.md) is not confirmation
that approval is pending. Show **Awaiting Approval** only for confirmed
pending requests. **Unreleased** needs an approved request and a known
future release day in the viewer's calendar. Queue activity rules it out
even without a progress value. A playable library copy takes precedence.

## Playback preparation

Preparation is optional. It cannot authorize playback or replace Play's
inventory check. A skipped check or a network error does not prove that
a title has no streams.

Jellyfin can list a `.strm` movie without a playable video. On Apple TV
the Play placeholder keeps focus but ignores presses during that check.
Distinguish a confirmed empty inventory from a failed lookup that can retry.

For WebDAV, prepare only an exact physical file. A logical title or a
synthetic picker entry does not identify a path. Use the preparation
locator, not full playback info, to avoid fetching subtitle sidecars.
Recheck profile, authorization, account, server user and credential revision
after each asynchronous lookup. Don't reuse a reservation for another file.

## Presentation boundaries

On Apple TV, the first Down transfers from the loading card to the first
available row without replaying the reveal. Up cancels the transfer.
On older TVs, focus uses the destination layout while the page moves.

On mobile, reveal a late backdrop and its reflections together once the
page is visible. Ready artwork and Reduce Motion skip that fade.

On Apple TV, keep disc and external-player alternatives in a separate
view. Storing both item-backed actions inline in the nested Play button
can exhaust the main-thread stack.

Queue at most one early activation for an unresolved primary action.
Clear it before invoking the callback. Cancel it when the page is covered,
the scene becomes inactive, the viewer enters the episode browser or the
target changes. A deferred series request opens the season chooser. It
must never submit a bulk request.

Restore the episode browser's vertical position during UIKit's focus
handoff. A later native reveal can undo a SwiftUI-only scroll and leave
focus offscreen. Hold only the outer scroll view during the reveal and
release it as focus leaves. An old completion must not release a newer
hold during rapid reversals.
