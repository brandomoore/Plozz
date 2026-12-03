# TopShelfKit

Publishes the tvOS **Top Shelf** snapshot (poster rows or full-screen artwork on
the Apple TV Home Screen) from the app's domain models into the shared App Group
container, where the Top Shelf extension reads it.

## Responsibility

- `TopShelfSnapshot` — the on-disk Codable snapshot shape (sections,
  display titles, item ids, artwork URLs and optional full-screen metadata).
  The **extension** compiles this type, `TopShelfStore` and
  `TopShelfContentBuilder` directly, keeping `CoreModels` out of its memory budget.
- `TopShelfStore` — read/write helper around the shared App Group
  container. Used by both the app (to write) and the extension (to read).
- `TopShelfContentBuilder` — native sectioned/carousel content mapping, shared
  by the extension and its package tests without the app's model stack.
- `TopShelfPublisher` — app-side mapping from `[MediaItem]`
  Continue-Watching + Latest rows onto a `TopShelfSnapshot`, with empty-row
  pruning. `TopShelfPublication` fences exports against the authorized Home scope.

On the canonical tvOS build, the app and extension both run as the current
Apple TV user. Each person opens Plozz under their Apple TV user, selects a
Plozz profile, and lets Home load. When tvOS requests the shelf, the extension
reads a random directory ID from that system user's local Keychain. Both targets
use their existing App Group as the access group for that one nonsecret value;
it never syncs and never uses the household Keychain. The ID selects a directory
under `Library/Caches/topshelf-system-users` containing that Keychain context's
grants, snapshots and artwork. The raw App Group URL and Unix UID do not select a viewer.
The extension never creates an ID or falls back to the last writer. It checks both the display owner
and the opaque authorization ID against the selection,
including immediately before returning native content. A missing grant, legacy
snapshot or unavailable App Group yields no personalized content. The grant
contains no profile name, source URL or credentials. This applies to every provider
that contributes to Home. Two profiles using the same server login can still
have the same Continue Watching history. The extension needs the User Management
capability on its own App ID and provisioning profile, but does not need the
app's user-independent Keychain privilege.

Top Shelf preferences belong to the **current Apple TV system user**. tvOS
provides separate preferences when it runs the app as distinct system users.
Plozz profiles within one such context share the switch. Settings →
Everyone → Top Shelf explains the Apple TV Home Screen placement, offers a
default-on **Show Top Shelf** switch with its explanation beneath the label, and
exposes independent Continue Watching and Recently Added
counts, each defaulting to 4 with a 1–20 range. The app applies the limits before
resolving artwork, without changing provider order, content identity, library
visibility, or the active profile's artwork policy. Editing either count
republishes current Home content, cancels superseded artwork work, and notifies
tvOS after a successful snapshot write. Short feeds are not padded.
Turning Top Shelf off withdraws the grant and clears that system user's saved shelves and artwork, even when
Home is not mounted. It hides layout/count controls without erasing their
values. Pressing Home, opening the picker, or requiring a PIN on return stops
new exports but leaves the selected profile's published cards on the Home Screen.
Turn off **Show Top Shelf** to keep those cards private. Changing Plozz profiles,
server users or selected sources withdraws the old cards, even while locked.
Returning to a previously published viewer restores their cards and artwork
without opening Plozz Home or contacting a provider. Each distinct system-user
context keeps its selection on disk while Plozz isn't running. A context
without a grant shows the static logo.
The app drops saved shelves and their artwork when their profile or source
identity is no longer in the resolved household roster.
On the first app visit after upgrading from the container-wide selector, the
app can bind the verified current Plozz viewer's existing shelf and artwork
without loading Home. Until that binding, the extension shows no personalized
cards for that Apple TV user. It never imports a legacy grant by itself.
Publication and revocation are serialized on the main actor. Both the producing
Home scope and its current authorization must still match after artwork or
metadata suspends. Superseded, cancelled and disabled work cannot restore the
old snapshot. A profile's disk-cached Home rows alone cannot populate a shelf;
new cards need a live load and come only from resolved, selected accounts.
When Home accepts a completed refresh, it also sends its playable rows to the
shelf, even if tvOS has since replaced the view task that requested the refresh.
On backgrounding, the app commits a pending selection and notifies tvOS before
suspension. tvOS controls when its Home Screen requests and redraws the shelf.

### Apple TV profile switching

On a physical tvOS 27.2.1 Apple TV, switching
between an Apple Account profile and a managed profile left both extension
processes reading the same Keychain-selected directory. An on-device comparison
also bound an app-private defaults marker to a directory in App Group
preferences. Both processes read the same binding, even though the two Plozz
viewers had different saved cards. On switching back without opening Plozz,
the extension returned the second viewer's cards. A refresh notification cannot
choose between two viewers in the same context. The
[Top Shelf callback](https://developer.apple.com/documentation/tvservices/tvtopshelfcontentprovider/loadtopshelfcontent(completionhandler:))
does not identify the selected Control Center profile. In this setup the
shelf follows the viewer selected **in Plozz**, not the managed-profile switch.
Do not treat a PID, the order of callbacks, or a switch between synthetic test
directories as evidence that the viewer changed on the Home Screen.

[Apple documents separate storage for system users](https://developer.apple.com/documentation/tvservices/mapping-apple-tv-users-to-app-profiles);
it does not document a supported API to identify the viewer in a Top Shelf request.
[Infuse documents a similar Home Screen issue](https://support.firecore.com/hc/en-us/articles/33562286594071-Multiple-User-Profiles)
and says it reported it to Apple. This corroborates the symptom, not its cause.
Settings describes what viewers may see and how to opt out, without promising
that reopening Plozz refreshes the Home Screen.

### Extension diagnostics

To diagnose a stale Home Screen on hardware, distinguish a published snapshot
from an extension response. In Debug builds the extension logs `Extension response`
in the `com.plozz.app` / `top-shelf` log after calling tvOS's completion handler.
When its scoped directory is available it also replaces `topshelf-last-response-<uid>`
there. The file's modification time, process UID/PID, result, and selection tag
identify the last answer in that directory. Compare the tag with the first eight
bytes of SHA-256 of the snapshot's uppercase authorization UUID string (hex).
Neither titles nor credentials are recorded. A response is not proof tvOS drew
the cards; a missing receipt in one container says nothing about another user.

Artwork selection remains on the main actor, but `TopShelfArtworkEncoder`
serializes PNG poster and JPEG backdrop compression on its own actor so an
export cannot block Home navigation. Cancellation skips queued compression and
discards a result cancelled during encoding; publication generation checks still
reject superseded work. The encoder retains no images or credentialed URLs.

**Posters** remains the default. **Full Screen** publishes the same limited feeds
as a native `TVTopShelfCarouselContent` with `.details`: Continue Watching first,
then Recently Added, deduplicated by account-qualified identity. tvOS owns the
Home Screen presentation and swipe-up expansion; Plozz does not force fullscreen.
The carousel exposes **Play** using the existing account-scoped route and
**More Info** using `action=details`, which opens the existing title/series page
without starting playback. Poster selection keeps its existing Play behavior.
Both actions wait for app admission and resolve only the named active account;
only legacy accountless links search across active accounts. A newer request or
cancelled identity scope cannot consume an older async result. Failures surface
through the app's normal error copy. No video autoplay is added.

Full Screen exports the synopsis, up to three genres, known release date, full
runtime, and supported native format badges (HD/4K, HDR/Dolby Vision, Atmos,
closed captions and SDH when reported). A production year without a release
date stays in the context line rather than inventing a calendar date. Episode
headlines include the series name and retain season/episode numbering.
tvOS allows four named attributes: available remaining time, content rating,
cast and directors take priority, then studio and ratings fill unused slots.
Unknown fields are omitted; surround channels alone do not imply Atmos, and
badges never combine unrelated versions. Remaining time uses current Home watch
state while native duration remains the total runtime.

The app fetches provider detail only for the limited full-screen selection,
once per account-qualified item per publication. Poster and disabled modes do
not add metadata requests. These optional fetches use active providers, do not
fetch playback URLs, and log failures before retaining known Home metadata.
Cancellation discards the publication. The extension still does no provider I/O.

Full-screen art uses the active profile's Top Shelf artwork policy and bounded
hero resolution. Episodes resolve series artwork, not episode stills. The app
writes 1920x1080 JPEGs; portrait fallbacks are fitted without cropping and missing
art gets a neutral background. Episode titles, summaries and guest cast respect
spoiler protection. Protected summaries show only the series name and season/episode
number instead of leaving the native full-screen text area blank; missing
identifiers fall back to the safe episode label, never the
real episode title or synopsis. Ratings also honor the independent hide-until-watched
preference, using Home watch state rather than provider detail state.
Only the selected style's artwork is resolved. Preview cards in
Settings are schematic illustrations, never a second copy of profile media.
Older settings without a layout flag retain their poster presentation. An
upgrade waits for an authorized live publication rather than displaying old snapshots.

## Invariants

- **App Group container is the only side-channel.** No network, no
  keychain.
- **No secrets in the snapshot.** Item ids and artwork URLs only — tokens
  for token-protected art are scoped to a refresh strategy outside this
  module.
- **`CoreModels` only imported by the app, not the extension.** The snapshot
  and store stay independent of domain models and UI; the store uses OSLog
  only to report write failures.
- **Idempotent.** Republishing the same snapshot is cheap and side-effect
  free.

## Where to look first

- `TopShelfPublisher.swift` — domain → snapshot mapping.
- `TopShelfSnapshot.swift` — on-disk shape.
- `TopShelfStore.swift` — shared-container I/O.
- `TopShelfContentBuilder.swift` — native poster/carousel mapping, compiled directly
  into the extension and exercised by package tests.
- `TopShelfBackdropComposer.swift` — bounded full-screen artwork export.
