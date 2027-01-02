# AppShell

`AppShell` composes the tvOS app. It owns viewer admission, top-level
navigation and player presentation. Keep shared policy in the runtimes and
feature cores, not in a shell that mobile or Mac would have to import.

## Viewer and source changes

- Use the profile's configured accounts for navigation, not the list of
  playable accounts. A pending Plex Home sign-in must not make a media
  profile look like a Live TV-only profile. Configuration grants no access.
- A Plex Home user can change without a profile switch. Scope trackers and
  the library index to both identities. Await all tracker changes before
  importing a watchlist or the previous viewer's list can enter the new
  store. A nil namespace is valid for the default profile.
- Rechecking the same viewer must not restart indexing. Repeated watchlist
  preparation can otherwise cancel every scan before it finishes.
- Navigation and Settings share library discovery. Reject results from a
  stale account or viewer. Only a published result supersedes older work:
  cancelling a Settings refresh must not discard a pending shell refresh.
- Bind incoming media links to the request, viewer and library visibility.
  Recheck all three after resolution and when accepting a resume prompt.
  Only untagged items may use the primary provider. A missing explicit
  account must never redirect a request to another server.

## Restoration and publication

Manual setup during iCloud recovery pauses automatic sync without revoking
consent. Persist the pause before cancelling restoration. Wait for restoration
to stop before showing setup. Resume only for the authorized profile that
explicitly completed setup, even after relaunch.

Household playback access does not authorize uploading a sign-in. Leave
publication to `ProviderCredentialSync`. Its ownership check binds the
verified iCloud account to the credential revision and contents. A permission
response cannot claim another owner's sign-in.

Before distributing credential sync, deploy `PlozzProviderCredentialsV1Record`
to CloudKit Production with `kind` (String), `editedAt` (Int64) and `value`
(Encrypted Bytes). Development schema changes do not deploy themselves.

## Presentation on tvOS

- Keep the `AnyView` boundaries between routing, appearance and lifecycle
  modifiers. One nested root type can overflow the main thread's stack at launch.
- A full-screen cover can detach the root view and stop its updates. Observe
  the foreground lock independently and keep the source window reference
  until teardown. The shield must also block interaction and accessibility
  in the covered window.
- Wait for native dismissal before presenting the next root cover. While
  Settings has its own cover, only that cover should host account setup.
- Host playback above the tab stacks. Inside a native sidebar tab, a cover
  can wait for a Back press before appearing. Clear the competing play or
  resume request synchronously. Dismissal may clear only the outgoing
  request, even when the next request is for the same title.
- Advertise extra direct-play formats only when the corresponding engine
  factory is wired into playback.
- Keep library loading state out of the Settings root. Updating that root
  during a tab focus transition can crash tvOS while it snapshots the tab.
  Defer replacing the navigation style until Settings closes to preserve focus.

## Remote focus

The native sidebar supplies its own insets. Give its focus host the full
window. For pinned navigation, apply clearance to the page root before
registering destinations. Padding the stack moves retained content when
details hide the rail.

Wait for presentation and a rendered frame with content focus enabled.
Match entry controls inside the region's scroll view. Sidebar cells can
overlap Home in the same hosting controller.
`Task.yield()` can return while UIKit still sees only rail rows. Wait for
readiness notifications for loading regions, not repeated layout passes.
Cancel startup entry once the viewer navigates.

SwiftUI can recreate virtual focus items between queries. Identify rail and
page items in one snapshot. Exclude the hero's one-point directional guards
from return focus or returning to the page can reopen the rail.

Observe indirect swipes without consuming them. Measure from the first
movement sample: touch-down can use a different coordinate space in wide
rows. Unchanged focus alone does not prove a leading edge. Recheck input
ownership, scroll offset and earlier focusable neighbors after focus settles.

On Top Bar, handle native downward focus proposals as well as arrow presses.
Vetoing the move and waiting for a SwiftUI move command can lose the input.
Coalesce proposals and discard the callback if focus left its source.
