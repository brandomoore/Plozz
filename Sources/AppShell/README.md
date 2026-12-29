# AppShell

Mobile Downloads, Music and pinned libraries use a large leading title beside their
circular page actions. This single header row scrolls with the content. More
navigation and the regular-width sidebar toggle retain their native bar.
Profiles, the Downloads gear and Discover filter share
[CoreUI's page-action geometry](../CoreUI/README.md). Header owners do not add
separate page-specific top or horizontal padding.
When the system provides a vertical toolbar (including iPhone Duo), the profile
stays pinned to the rail. Its companion actions, such as Sort, Filter and
Download Settings, sit below it instead of beside the scrolling title.
The toolbar edge, not the device name or screen width, selects this layout.

Search uses the same header and action geometry, including its editing Cancel
button. Its field, section headings, and artwork share the header's horizontal
inset. In Discover, the title and any inline actions scroll away; the same field
stays at the top while posters scroll behind it. Editing hides the title and
Discover filter, including when the filter is on the rail.

On iOS, tapping the selected navigation item returns the current page's vertical
scroller to the top, including with the opaque tab bar. Switching destinations
preserves their scroll positions. Tapping Search a second time also focuses
the field without clearing the query. Horizontal media rows remain untouched,
and Settings remains an action.
On iOS 18, Home keeps the native bottom tab bar background visible over artwork.
Top tabs and the overlapping sidebar retain their transparent treatment.

The composition root. Wires every other module into a single running app
and owns the top-level navigation, profile selection, and provider
registry.

Both roots expose MDBList to Settings, Home editors and media actions only for
the authorized, non-Kids viewer once the tracker namespace matches. Offline mode
on mobile hides the integration. Both roots update the catalog reader in place
when tracker setup finishes. Only list requests wait for that reader. A changed
grant retires its list cards without replacing Home or resetting shelf focus.
Viewer, server and sign-in changes still invalidate the entire Home model.
Home and previews use the same scoped list reader. An unverified or managed Plex
Home mapping cannot opt into unavailable catalog titles.

## Responsibility

- `AppState` — the `@Observable @MainActor` aggregate root. Holds the
  `ProfilesModel`, the active `[ResolvedAccount]`, the `ProviderRegistry`,
  Trakt service, Top Shelf publisher, and the active settings models for
  the current profile. Orchestrates:
  - profile switching (`switchProfile`, `saveProfile`, `removeProfile`,
    `rebuildSettingsModels`),
  - Plex Home-user activation (`pendingPlexPINRequest`, `submitPlexPIN`,
    `cancelPlexPIN` — the PIN is never stored),
  - per-profile Trakt namespace swap (`updateTraktForActiveProfile`).
- `RootView` + `MainTabView` — the root SwiftUI hierarchy
  (Auth → ProfileSelection → MainTab). Lives here because it must depend
  on every feature module. Keep the tvOS routing, environment and lifecycle
  modifier chains separated by stable type-erasure boundaries: a single
  concrete view type can overflow the main thread during the first layout.
- `ProfileSelectionView` — hosts `FeatureProfiles.ProfilePickerView` and
  the create/edit sheet for both the launch picker and Settings.
- `SystemProfileBridge` — narrow seam onto the tvOS `TVUserManager` API
  (`shouldStorePreferencesForCurrentUser`) for the `user-management`
  entitlement.
- `AddAccountView` — first-run "add another server" flow that routes
  into `FeatureDiscovery` and `FeatureAuth`. First-run provider selection,
  diagnostics consent and mobile setup import use the shared `PlozzSetupWordmark`
  without the launch mascot.
- `LibraryDiscoveryModel` — per-account "what libraries does this server
  expose?" coordination.
- `MediaItemActionCoordinator` — the cross-feature action bus (play,
  resume, mark watched, open detail) so any view can request an action
  without knowing the playback / detail routing.
- `PlaybackEngineComposition` — the **only** module that imports
  `EnginePlozzigen` (and any future engine packages). Builds the
  `EngineFactory` closure injected into `FeaturePlayback`, keeping the
  heavy on-device decode binaries out of every other module's dependency graph.
- `PlayerPresentation` keeps one `PlayerLoadingOverlay` mounted from version
  resolution through first frame, outside the replaceable player views.
  It handles Back only while preparing the initial playback
  version. Once it creates the player model, it removes that handler so the
  player's menus, controls, and video surface own their normal Back sequence.
- `PlaybackPresentationHost` serializes shell playback requests. A warm deep
  link dismisses the outgoing player before presenting the latest request or
  resume dialog. Dismissal cannot clear a newer queued request, and repeated
  links to the same title get a fresh presentation identity. Resume preferences,
  account resolution and profile authorization still apply. Request producers
  clear the competing play/resume binding synchronously, so coalesced updates
  preserve the latest intent rather than inferring its order during rendering.
- `ShareLocationList` recycles native folder rows. Viewport-height and edge-fade
  updates invalidate only its container, not the hosted row content. Rows rebuild
  for focus, press, or environment changes, not repeated identical UIKit state.
- `AppInfo` — version / build / display-name helpers read from
  `Info.plist`.

## Invariants

- **Account setup stays above its originating Settings page.** Sidebar Settings
  uses a native full-screen cover, which owns the account-setup overlay while
  presented. The root relinquishes that overlay until the cover closes; there
  must not be a second hidden chooser or disabled Sources page covering it.
  Cancel returns to the retained Sources or Libraries page in every navigation style.

- **First-run iCloud opt-in shows restoration, not an empty setup page.**
  Both shells use `InitialSetupRestoration` and `ICloudRestorationView` until
  the initial configuration, provider credentials, Live TV sources and queued
  provider sign-in attempts finish. Watchlist/media state, tracker checks,
  publication and inventory reconciliation follow in the background. A scoped
  initial fetch never confirms the unfetched channels or permits publication.
  Progress appears after 250 ms, without a minimum display time. Healthy
  restoration has no action button. Only after 60 seconds without observable
  progress does it explain the delay and offer Set up manually as a secondary
  recovery action. Cloud fetch batches/stages and provider sign-in attempts
  reset that inactivity window, even when the displayed activity is unchanged.
  Resumed progress hides the recovery action again. This is a conservative
  inactivity fallback, not proof of a hang; CloudKit exposes no byte-level
  transfer progress here. Failures offer primary Retry and secondary manual setup.
  One short detail names the actual iCloud fetch/apply work or active server
  sign-in. Concurrent zone fetches keep the current detail until that work
  finishes; there is no timed checklist, percentage, or estimated completion.
  Live TV restoration transfers source settings and imported playlist files,
  not channel indexing or programme-guide downloads. Those remain owned by
  the presented Live TV runtime rather than the onboarding gate.
  Manual setup persists a temporary automatic-sync pause without changing
  consent, drains restoration before revealing setup, and resumes only after
  explicit manual completion for the authorized profile (including after a
  relaunch). Partially restored profiles review Libraries in the existing setup
  flow without resetting their saved preferences; already-restored readiness
  alone cannot resume sync.
  An interrupted first restore resumes after relaunch. Other ordinary launches
  and Settings toggles do not show this interstitial.
  A finished attempt does not assert every server signed in or another device
  received changes; existing per-server manual setup remains available.

- **Each root owns content-refresh coordination.** `RootView` and
  `PlozziOSRootView` inject `ContentRefreshCoordinator`, reset it on profile
  changes, and mount
  `ContentRefreshLifecycleReader`; app shells do not decide refresh timing.
  Home/detail views register their visible surface and perform the typed action.
  Follow [state management](../../docs/state-management.md).

- **TV guide progress stays with setup and its source.** Playlist setup reserves
  inline space above Continue; leaving setup never cancels guide preparation.
  Settings shows progress and the resulting status beside the playlist and in
  its details, without a persistent TV overlay. iPhone/iPad retain their toast.
  Live-only IPTV profiles default to Live TV, including when discovery is
  configured; actual movie/show libraries retain the normal Home default.

- **Discover is part of Search, not a separate tab.** A restored Discover
  selection resolves to Search. Under **Screens & Navigation → Search**, adults
  can turn off **Show Discover in Search** for their profile. Feeds default on
  even without Seerr or if the retired Discover tab was hidden. Child profiles
  cannot expose them through navigation customization or a restored selection;
  a parental Settings unlock does not override this restriction.
  TV and mobile reuse their existing media rails and detail/request flows.
  The shared page offers Trending, Popular Movies, Upcoming Movies, Popular
  Series, and Upcoming Series, with profile-scoped Available now and Hide watched
  filters in the standard filter menu. Upcoming Series means first premieres,
  not returning seasons. Browse filters apply before a query; they do not
  narrow typed library results.
  Available now requires verified access through the
  active profile's enabled libraries, never Seerr's global availability alone.
  An empty or stale identity index does not prevent Plex, Jellyfin, or Emby
  from finding a verified local copy on a new Discover page.
  Available now hides both upcoming feeds and suspends their page requests;
  turning it off restores their retained pages or loads their first page.
  Changing filters resets each horizontal rail to its leading edge without
  discarding fetched pages or resetting the page's vertical scroll.
  Identity-index updates revalidate loaded cards without resetting pagination.
  Pending profile-scoped watched changes survive revalidation and pagination;
  confirmed optimistic changes retire so later server updates remain authoritative.
  With Seerr disconnected, Discover browses public metadata.
  Public requests reload the household's saved TMDb credential off the UI thread;
  requesting still requires Seerr. A configured but unreachable Seerr reports
  retryable errors rather than silently switching services.
  Rails fetch the next page automatically near the visible trailing edge; there
  is no manual pagination button. Loading appends skeleton cards inside the
  rail, never a spinner below it. A visible empty rail keeps loading filtered
  pages even when its footer is below the screen; failures retain an explicit
  retry action. Seerr's Popular endpoints use
  its configured locale: their `language` query is an original-language filter,
  so Plozz must not send its display locale through that parameter. Trending and
  both Upcoming feeds send the selected display language (for example `pt-BR`)
  without the device's date and number formatting overrides.

- **Mobile Settings does not require an inherited language model.** The active
  profile's settings supply the same model to `AppLanguageScope`, Settings,
  search destinations and download artwork. Switching profiles replaces the
  model without recreating the root. The primary profile keeps the original
  key; existing mobile profiles inherit the former shared choice once.

- **Returning from Settings restores pinned-page focus.** Settings is hosted
  outside the navigation rail. Its Back action uses the same destination
  presentation fence and native content-focus request as selecting a rail
  destination, rather than relying on automatic focus after the overlay disappears.

- **Pinned navigation can enter pages without media.** Live TV setup cards and
  Settings categories remain reachable by Select and Right. The page has its own
  native focus section so SwiftUI keeps its controls discoverable while the rail
  owns focus, including scroll-contained controls. A declared entry region awaiting
  native layout keeps its render handoff for explicit navigation as well as startup; actual
  data-loading regions wait for their existing readiness notification.
  `EmptyPinnedNavigationTests` covers entry, return, cold startup, and retained
  Live TV while switching back to Settings and empty Home.

- **Live TV owns the guide-to-categories directional handoff.** The native guide
  declares horizontal-input ownership while it has a category exit, so pinned
  navigation cannot interpret a held Left or swipe as an unused page-edge move.
  Categories remain outside that ownership: a subsequent Left can open navigation,
  and Back retains its existing navigation behavior.

- **Native Sidebar owns its screen insets.** Its startup focus host fills the
  window so the native sidebar, scrim, controls and scrolling page viewport do
  not inherit a second overscan inset. Keep content-first startup and cover
  dismissal handling without constraining the native `TabView` to the outer
  SwiftUI safe area. Hosted coverage compares the focus-host and full-bleed page
  bounds with the unwrapped native sidebar.

- **Signing in does not change the starting page.** TV and mobile navigation
  availability uses the active profile's configured account metadata, not its
  credential-ready playback providers. A pending Plex Home identity or another
  unavailable credential must not make a media profile look Live-TV-only.
  Provider access remains credential-gated; excluded accounts and explicitly
  empty profile selections remain excluded from navigation availability too.

- **The TV startup expression survives a fast restore.** Smile leads into wink,
  delight, or surprise, rotating on each cold launch. The launch logo stays mounted
  until its first 0.7 seconds of active animation and session bootstrap both
  finish. Bootstrap runs independently; profile routing, covers and deferred
  incoming links wait for presentation. First-run diagnostic consent appears
  after the same intro, without starting bootstrap before consent. Reduce Motion
  skips the animation hold, and returning from the background does not repeat it.

- **Mobile Home keeps background folds out of scrolling.** Watchlist cache-load
  notifications use the same coalesced refresh as membership changes. Vertical
  scrolling and horizontal rail movement both extend the interaction settle
  window; cached Home rows still paint immediately on profile entry.
  Artwork prefetch task identity compares retained media and policy inputs,
  rather than constructing every item's metadata query during layout. Actual
  artwork lookup remains bounded to the existing nearby-card window. Changed
  items, artwork/provider preferences, spoilers and presentation restart that
  window; disabled prefetch performs no source preparation.

- **Home adapts to Mac windows without changing iPad layouts.** When running
  the iOS app on macOS, the regular-width Home hero follows the window height,
  leaving space for the next row. Its still artwork is top-aligned so wide
  crops preserve the top of the picture, including during carousel slides and
  sidebar reflections. Skeletons and trailer-pause thresholds use the same
  height. Compact layouts, detail pages, and video framing retain their existing
  behavior.

- **Mac navigation leaves the artwork uncovered.** The iOS-on-Mac tab shell
  hides the tab-bar background and, on iOS 26 and later, the top scroll-edge
  effect. Native sidebar, tab, and profile controls remain available with their
  system appearance. Other scroll edges are unchanged.

- **Compact Home hero top reflections soften into the status area.** The still-artwork
  blur begins eight points below the 24-point top reflection seam, eases upward
  through the seam, and becomes stronger toward the top. It filters only artwork,
  not profile/mute controls, and does not add a material or tint. Bottom reflections,
  stage geometry, landscape artwork and trailers remain unchanged. Reduced
  transparency retains the sharp reflection. Detail heroes keep their sharp top
  reflection and native navigation treatment; Home's added artwork blur must not
  be applied there.

- **iPad tabs and profile actions share the native top row.** Apply opaque
  navigation chrome inside each tab's `NavigationStack`, not around the stack:
  an outer background host prevents UIKit from integrating the navigation bar
  with the top tabs. Sidebar transitions retain native placement. On iOS 26 and
  later, profile actions match the rendered size of neighboring circular toolbar
  controls, but keep their own circular glass surface separate from neighboring
  header actions. The shared page-action surface retains a two-point surround
  around the avatar; the shared toolbar
  background is hidden for this item so it cannot merge or stretch the circle.
  No second glass button style is added. Photos, emoji, and symbols keep their
  original colors; reduced-transparency and pre-iOS 26 systems use the shared frosted surface.
  Home uses Apple's native scroll-edge effect, with no additional material, tint,
  or custom blur mask. The system owns its rendering and extent. With a native
  toolbar, `.soft` prevents a hard boundary on newer systems.
  On compact horizontal layouts, Home's profile and trailer-mute actions
  sit in the scrolling content, like the other browse-page actions. They overlay
  the top of the hero below the status bar, or precede the rows when the hero is
  disabled. The navigation bar is hidden there. Like other browse pages, the
  scroll view respects the top safe area and uses the automatic edge treatment;
  only the hero artwork extends upward behind the status bar. Trailer pause
  thresholds use distance scrolled from the resting inset.
  Empty/error pages retain their settings
  entry, and regular-width and vertical toolbars retain native placement.
  Reduced-transparency and Mac behavior remain unchanged. Home hides
  the regular-width tab-bar background so the hero stays visible behind that row.
  The individual native glass controls remain; other destinations and compact
  bottom-tab backgrounds retain their existing treatment. Search's collapsing
  title row does not clip the profile control's native pressed expansion.

- **Detail navigation uses Apple's native top scroll-edge blur.** The detail
  page hides the navigation-bar background while leaving the system scroll-edge
  effect enabled. It adds no custom material or blur overlay; the system owns
  the blur's strength and scrolling behavior. Reduced Transparency retains its
  scroll-linked, non-blurred status-text fade. Native toolbar controls, Home's
  blur and the bottom scroll edge are unchanged.
  The destination owns its appearance rather than inheriting Home's toolbar
  preference during a push.

- **Mac rails fit complete cards plus a next-card preview.** Home, library
  recommendations, related titles, extras, episodes, and cast derive widths from
  their actual content viewport. `DesktopMediaRailLayout` chooses a whole-card
  count below density-scaled width limits, then distributes the width while
  preserving a quarter of a poster's width on Home or a quarter of the next
  picture elsewhere. Featured rows use the same inset and
  heading style, with 4:5 cards; they do not inherit the fixed mobile width.
  Loading and loaded rows share this geometry. Profile density and Dynamic Type
  still apply. Hero actions keep their original native large control size and
  48-point minimum in both glass and reduced-effects presentations.

- **Mac hero paging controls** sit at the left/right midpoint only when the
  carousel has multiple titles. Native buttons use explicit hover recognition
  and a configured subtle background, since the system pointer highlight is not
  drawn in iPad-on-Mac. There is no permanent pill. They share the
  swipe/auto-advance transition path and are disabled during a swipe or transition.
  iPhone/iPad retain swipe-only manual paging.
  The compact chevrons are tall and narrow, with a slim rounded hover background.
  Their lighter glyphs retain 44-by-64-point hit targets and spoken labels;
  Increase Contrast raises their opacity and Bold Text strengthens their stroke.
  Increase Contrast and Reduce Transparency make the hovered background opaque.
  Mouse movement over the Mac hero freezes automatic paging and its gauge until
  1.5 seconds of pointer inactivity (or pointer exit). Trailers keep playing;
  trailer-end paging waits until the pause ends. Manual paging remains available.
  Left/Right keys also page the Mac hero while Home is frontmost and the hero
  remains in its visible region. Scrolling past that region releases the keys.
  Editing text or presenting a dialog prevents the hero from taking keyboard
  input; player keyboard commands remain independent.

- **Preference sync is not a profile switch.** Mobile cloud apply rebuilds active
  settings and track/version preferences without restarting downloads, provider
  caches, identity indexing, or tracker/watchlist imports. Inactive-profile
  preferences and unchanged membership do not rebuild the active runtime.
  Changes to the active profile, namespace, membership, or local accounts still
  reconcile sources, after mandatory profile-lock checks. Retained downloads
  read current preferences from their original profile's stores when preparing
  new work.

- **Top Shelf actions retain their intent and owner.** Play opens the title then
  starts playback; More Info opens the same detail/episode-context destination
  without playback. Requests wait for signed-in admission and route through the
  active Home stack. Account-qualified links cannot fall back to another server,
  and cancellation or a superseding request rejects stale resolutions.

- **Missing sources are a recoverable route state.** Home, Watchlist, Search,
  library and series-context destinations show an unavailable state when their
  library provider no longer resolves. External Watchlist/Search details remain
  available without any enabled media server and keep their metadata/request
  behavior. An untagged library item may use the active primary
  provider; an explicit missing account never falls back to a different server.
  Classification and source selection use the same active-source snapshot so
  a stale index cannot send an external ID to a different server. Failed model
  construction is not cached; title, episode and season cache keys include their
  account and library origin inside the existing profile/credential scope.
  Player creation propagates missing-source failures into its visible error path.
  Online trailers bypass library version preparation and retain their dedicated
  provider even when no media-server account is enabled.

- **Mobile notification completion stays on the main actor.** The download
  notification delegate uses the explicit completion-handler entry point.
  Navigation is queued before completion; ignored and malformed notifications
  also complete exactly once on the main actor because UIKit may snapshot
  immediately afterward.

- **One root presentation at a time.** `RootPresentationCoordinator` retains the
  current native cover until its dismissal completes. Startup introductions,
  release notes, identity gates, synced-server prompts, and device setup wait
  rather than replacing one another. Automatic device offers wait for startup
  preparation; once visible, setup keeps confirmation, progress, errors, and
  success in that same cover until the user closes it. A profile authorization
  change stops credential transfer and leaves the error visible.

- **TV-to-phone setup QR.** The sender screen shows a three-minute
  `SyncSetupSourceInvite`. Scanning it opens the phone's existing receive flow,
  advertising the request UUID in Bonjour instead of broadcasting an iCloud
  offer. The TV matches that live request, then requires matching-code
  confirmation before sending credentials. This request has no
  credentials or public-key trust shortcut and cannot decode as the original
  receiver QR. Nearby-device labels inherit native button foregrounds so their
  codes remain readable when focus inverts the surface. The QR, nearby devices,
  and manual code entry stay on one page in distinct sections.

- **Automatic server sign-ins.** TV and mobile use AppRuntime's
  `ProviderCredentialSync`, separately from non-secret server descriptors.
  Private CloudKit encrypted fields carry managed-server tokens, portable
  share credentials and Silo bootstrap authority; local copies stay in
  Keychain and encrypted ledgers. Endpoint authority comes from the encrypted
  record, never from an advisory descriptor. Restoration checks server/user
  identity, consent, household removal, local dismissal and parental authority,
  including after asynchronous enrollment. Generated SSH keys remain local;
  Silo requires bound independent-device enrollment and never transfers PIN
  proofs. Failed automatic sign-ins retain manual setup. Publication checks a
  device-local, household-visible owner for each server sign-in against the
  verified CloudKit account. Authentication and cloud restoration establish
  ownership bound to the credential revision and a private Keychain digest of
  the authorized material. Silo's automatic token refresh retains its login
  identity; explicit credential replacements cannot inherit an old grant,
  even after a partial metadata write. Household playback access does not
  grant export permission, including on a TV system user's first launch.
  Credential snapshots are per-system-user, and identity/authority fences reject
  stale captures, restoration and permission responses after account changes.
  Channel capture and verified-account permission discovery perform their
  Keychain reads and record encoding on a serial utility queue, not the UI
  executor. These are fresh reads, not a credential/ownership cache. Before
  publication they recheck ownership, credential material, current accounts,
  household removals, cloud identity, authority, cancellation and intervening
  consent/state mutations. Permission presentation remains main-actor owned.
  Explicit sign-in, consent, restoration and account-reset writes retain their
  existing synchronous commit boundaries.
  Only fresh account verification can admit publication; cached snapshots cannot
  reopen withdrawn admission. Account switches reverify identity after resetting
  admission, rather than authorizing new fences with a pre-reset lookup.
  Restoration persists its ownership grant before
  exposing credentials, and migration responses bind the displayed credential
  material as well as its revision. Background server-name or route refreshes
  retain the pending consent request for the same server/user identities and
  credentials, so a response from the visible native alert stays valid.
  Changed credentials, account sets or iCloud authority still invalidate it.
  Existing sign-ins without ownership require one explicit permission before
  upload. The same safe fallback applies when a local sign-in completes before
  an iCloud identity can be verified. Declining preserves local playback and is
  remembered for that credential revision. Consent cannot claim a known foreign
  owner; it is permission, not proof of who created an older sign-in. Mobile's
  legacy Keychain publication observes the same server ownership gate, captures
  immutable authorized bytes, and cancels queued writes before backgrounding
  and foreground account revalidation.
  Encryption
  does not imply Apple lacks key access without Advanced Data Protection.
  The CloudKit schema must include `PlozzProviderCredentialsV1Record` with
  `kind` (String), `editedAt` (Int64), and `value` (Encrypted Bytes). Deploy that
  schema to Production before distributing this channel through TestFlight or
  the App Store; Development schema availability alone is not sufficient.

- **Bounded setup summaries.** Both sending and receiving use CoreUI's shared
  scrolling summary on TV and mobile. Group accounts by physical server, retain
  per-server transfer scope and pending sign-in state, and wrap full server and
  profile names. Headers scroll; Done/Continue remains reachable independently
  of the number of servers or profiles.

- **Visible pairing failures on both platforms.** Mobile automatic offers use
  one retained cover for confirmation, progress, retry and completion, waiting
  for existing root presentations. Sender authorization is rechecked during
  transfer; dismissing cancels the connection and any matching-code wait.
  Receivers stop advertising after failure and retain the error until an
  explicit retry. A failed TV-to-phone source QR requires a new scan.
  Sender retries keep the confirmed invitation pinned; a newly generated
  receiver code requires closing the old flow and accepting/scanning the new one.
  Matching-code confirmation is bounded to 60 seconds.

- **Device setup diagnostics.** Each attempt logs fixed role/route/stage/outcome
  categories and bounded elapsed time through `PlozzLog`, so manual diagnostics
  include pairing failures. With crash-reporting consent enabled, failures also
  reach Sentry automatically through `DeviceSetupDiagnostics`; no raw logs,
  device names, URLs, account IDs, codes, keys or credentials are uploaded.
  Failures are grouped by role/route/stage/reason and deduplicated to at most ten
  distinct reports per reporting session. Opt-out invalidates retained attempt
  callbacks. Explicit local cancellation/decline is not a failure report.

- **Composition root, not a feature.** This is the **only** module
  allowed to import all the others. Feature modules don't import
  `AppShell`.
- **Tokens stay in their stores.** `AppState` may *read* a session, but
  it never persists tokens itself — that's `FeatureAuth`'s job.
- **Provider-agnostic above the registry.** `AppState` resolves
  providers via `ProviderRegistry.provider(for:)`; nothing here
  switches on `ProviderKind` except for explicitly provider-specific UX
  (e.g. Plex Home-user PIN).
- **Profile-namespacing on switch.** Every per-user model must be
  rebuilt on profile change (`rebuildSettingsModels`) so settings,
  Trakt, and watched-state stay isolated.
  Tracker connection callbacks defer until every tracker is scoped and the
  watchlist reconciler matches the complete profile/identity/account scope.
  Authentication retries and native refreshes share the setup, PIN, and
  server-identity admission gates; callbacks never restart tracker scoping.

## Appearance onboarding

The provider chooser shows one logo on Apple TV, iPhone, iPad and Mac. The
default is the Plozz wordmark. Changing **Plozz logo** replaces it with
Plozzy or the Classic pixel TV; it does not add another image.

On Apple TV, iPhone, and iPad, the app verifies the saved household before
starting sign-in. The remembered viewer is resolved against that same roster.
If the roster or a still-authoritative legacy parental PIN cannot be read, Retry
reloads them without replacing the viewer or changing which servers they can use.

On Apple TV, iPhone, and iPad, Continue saves the profile details and opens the
first-run provider picker if the profile has no sources. Back revisits the previous
step: the same profile can be renamed, a connected source does not require another
sign-in, and library and appearance choices are retained. Close pauses setup at the
profile picker. Reopening the profile resumes the first unfinished step on that
device, even after revisiting an earlier page or restarting the app. A resume marker
never grants source access or skips a PIN. Standalone users can choose Not Now to continue
without a source and return later to connect Plex to the same named profile.
When connecting all Plex Home users, the viewer chooses
their identity before import so an unmatched viewer keeps their local profile.
Pausing at the Plex Home chooser retains only that profile's local account and
credential-revision references. Resuming verifies them and fetches the roster
again; the paused choice itself never connects a source.
Profiles that already have sources keep their Libraries step; another
profile's memberships are never inherited. On Apple TV, a protected Plex
viewer's library list loads after PIN approval without reopening the page.

On iPhone and iPad, first-run and new-profile setup preview the selected theme and
Gradient Backgrounds setting directly on the Appearance page. Both choices are
saved to the active profile and can be changed later in Settings.
Imported Plex Home viewers still confirm their own libraries before watchlist import.
Mobile setup waits for viewer verification and the profile picker to finish before
showing Libraries; it does not ask an already mapped viewer to add another Plex login.

Apple TV first-run and new-profile setup share Theme then Navigation. In added-profile
setup, Menu goes back from Navigation to Theme; Continue advances to the PIN offer.
The PIN offer uses the same Back/Close header, leaving only No PIN and Create PIN
in the action row. Back from the keypad returns to the offer.
Pages with a Back/Close header start focus in the page, not the header. On Choose
your libraries, focus starts on the first library when available. Choose later
remains usable during discovery. If you move up to the header while waiting,
new rows do not steal focus; Down enters the list.
First-run Navigation still accepts Continue or Menu to finish. There is no Home layout setup
step or upgrade introduction. Existing navigation introductions remain available.

Fresh profiles use the hero above Showcase rows. Settings > Home exposes
Hero and Row style independently, backed by the existing profile-scoped
hero settings. Existing saved layouts are preserved, including older blobs with
no style field, which still decode as Classic rows with their saved hero choice.
iPhone and iPad retain their existing carousel presentation.

## Navigation planning

All three TV navigation styles enter the first usable page item on cold entry.
The handoff waits for presentation and loading entry regions, including Home's
Spotlight and first-row placeholders. Empty and failed pages retain their recovery
actions. Startup uses the shared native focus owner and stops after entry or user
navigation; later content refreshes must not pull focus back to the first item.
Loading regions suspend the request until readiness changes; mounted content
finishes its native render handoff before the request is retired. Inactive hosts
cannot block the visible page's entry.
The root holds startup entry until introductions, release notes, and queued root
covers finish dismissing. Input in those covers must not cancel the pending page
entry. Covered shells retain the unconsumed request; dismissal starts a fresh
native presentation handoff, without restarting entry after normal navigation.

Explicitly selecting Home again resets its root scroll position and enters its
first content item in every navigation style. Opening or dismissing a sidebar
without selecting Home does not request that reset; the custom rail preserves
its prior content focus.

Settings is a normal destination in all three navigation shells. Its root keeps
app navigation visible and available; categories and nested pages hide it.
Selecting Settings from the native sidebar must show its root immediately,
even when the previous tab has a title detail open. Back is not part of entry.
Once Settings is visible, the sidebar requests focus on the selected Settings
row, just as it requests content focus on Home.
In the custom pinned and top-bar shells, programmatic destination changes
use the same rendered-presentation focus handoff as navigation selections.
Home's See all pages, including Watchlist, instead push onto Home's existing
navigation path. All three navigation styles hide their top-level controls
until Back returns to Home; title details opened from a browser return to that
browser first. These browse pushes suppress native page motion in the same
transaction as the path change, keeping the outgoing Home page stationary.
An already pending handoff is preserved, including Back's navigation-focus target.
Root Back restores navigation focus, while child Back restores its Settings row.
The top-bar root reserves foreground clearance without moving subpage headers.
Chrome stays unavailable until a returning Settings page can receive focus.
Custom chrome fades over 220 ms with a 12-point exit toward its screen edge;
return uses the reverse motion. Reduce Motion keeps the fade without translation.
Native detail-transition snapshots keep owning their animation without a second
chrome transition. Pinned navigation moves its glass and controls together.
The native sidebar does not honor toolbar visibility for this custom page stack,
so its subpages use a full-screen presentation over the retained root.
Settings retains the mounted shell while its style picker saves the profile's
new preference immediately. Construct replacement chrome only after leaving
Settings: reparenting its pages resets native focus, even during a root return.
Ordinary Settings visits keep the mounted shell; Settings-first entry also
constructs usable navigation, including when Settings is hidden from the top bar.
Top-bar selection also prepares its nonpersistent library-navigation handoff
before a style change, so the first render cannot temporarily dismiss Settings.

Native tab builders capture the resolved selection and library entries before
constructing their children. The sidebar reuses that plan for content, labels,
and focus eligibility; lazy tab evaluations must not rebuild it per destination.
Recompute from current account visibility and profile layout when the shell
updates, rather than retaining a cache that could expose removed libraries.

Horizontal navigation offers individual libraries and All Libraries in the same
profile-scoped arranger as the sidebars. Newly discovered libraries appear
automatically; explicit Hide choices and saved order remain unchanged.
Top Bar is one glass surface using the pinned navigation's shared row style:
idle items have no background, and focus and selection use the same treatment.
Labels keep eight points between the icon and title, plus four points after the
title to balance the compact focus capsule.
Its scrolling list has no item cap and fades before the fixed profile area.
The 68-point-high panel fits its contents and stays centered, growing only to
75% of the page's title-safe width before scrolling. The Live TV guide and its loading
skeleton retain those page keylines even when the bar is narrow. A single shared
inner inset keeps the end focus capsule concentric with the panel instead of
doubling its end margin.
The profile icon sits inside the bar and is a button, not a destination: focus never opens the
picker, and Select opens the existing profile flow. Settings is fixed at the
right unless explicitly moved or hidden in the profile's arranger. Moving other
items does not unpin it; Reset restores its default position. Settings also remains
reachable through the picker's upper-right cog. Both vertical styles are unchanged.

Horizontal focus moves immediately without changing or constructing pages,
including after resting on a destination. Select opens the highlighted page and
enters its content. Down enters the already-open page, not an unselected
highlighted destination. There are no delayed page previews or native tab transitions.
Only the selected page and the visited Live TV guide
are mounted; walking twenty libraries must not retain twenty inactive grids.
The guide retains its filters while inactive playback is stopped. Account-qualified
destination IDs keep same-named libraries distinct. A changed destination waits for
presentation through the existing shared focus owner. Entering the page already
on screen skips that redundant presentation fence, but still crosses the
focus-eligibility render commit. After successful entry, moving back to the
bar does not disable and rebuild the page's controls; new destinations and
profiles reset that admission. Back returns to the
selected navigation item. Detail pages hide the strip through `NavigationChromeModel`.
While Settings owns the shell, hidden navigation cancels focus handoffs and
cannot overwrite the selected Settings destination.
The focus owner's exit direction defaults to Right for pinned navigation and
is Down for the horizontal strip; Left/Right never trigger a page handoff there.
Returning to navigation resolves the selected destination, including a scrolled-off
library, before allowing neighboring controls. Live TV's first-use preview choice
opens on content entry, including cold launch; its presentation owns focus until
the choice finishes.
Physical Down starts entry in the bar's native press recognizer, while actual
focus belongs to that bar, instead of waiting for SwiftUI's move-command delivery.
Native downward focus proposals also start that same handoff: the shared owner
must not merely veto geometry and wait for a later move command. This includes
directional input that does not arrive as an arrow press. The callback runs on
the next main turn, coalesces repeated proposals, and is cancelled if the shell
closes entry or focus leaves its source. Other directions remain native, and
SwiftUI move commands remain a fallback.
The debug production Home fixture's `--top-bar-entry-probe` exercises the native
directional gate, press-began delivery and shared entry action over six visits,
requiring actual hero focus within 200 ms and the visible pill's presentation-layer
selection scale above 1.04 within 350 ms (the final scale is 1.06). It first
checks that no stale selected pill remains after returning to navigation.
It also checks repeated-proposal
coalescing, cancellation and unrelated directions. The first visit exercises cold
directional entry. This covers the gate/handler-to-focus path, not physical remote
transport or device frame pacing.
Debug builds also retain low-frequency `navigation.entry` milestones in the
existing bounded playback journal. Static stage names and event-time monotonic
uptime distinguish input delivery, render admission, layout, target selection,
native focus acceptance, SwiftUI focus-state delivery and highlight application
without requiring a diagnostic relaunch. Highlight application is a view update,
not proof that the compositor has presented it; the fixture measures that separately.
Release builds do not persist these milestones.
The entry probe verifies the journal milestones with verbose focus logging disabled.
Full-bleed Live TV surfaces read the shared top-content inset for guide controls
and loading placeholders without shrinking expanded playback.
The common UIKit host propagates a real top safe area through nested stacks.
Foreground begins below the bar with a 16-point gap. The bar scrolls vertically
offscreen with Home, library grids, Showcase, Watchlist, Search, Music, and
Settings; foreground no longer fades beneath fixed navigation. The existing
root Back action resets the page to its top and focuses the selected destination,
discarding deep-row return focus. Subpage Back still returns one level first.
Showcase follows its native spring's painted viewport with a bounded display
observer that stops at rest or teardown. Hero artwork stays full bleed; Live TV's
bounded guide does not scroll the global bar.
The host's safe area stays stable across detail transitions so returning content
does not relayout under incoming remote input. Full-bleed detail surfaces ignore
that safe area. Scrolling the bar does not change the safe area or detail depth.

The profile-picker Settings request is a one-shot `ProfileFlowModel` intent,
scoped to the active profile. A cancellable picker returns to its already-admitted
profile; startup entry passes through the existing local, parental, and Plex
identity gates. Cancellation and ordinary profile switches clear the request.
`RootView` delivers it to `MainTabView`, which opens the existing Settings shell
before settling ordinary startup selection.

Home, Search, and Watchlist use shared, profile-scoped automatic visibility.
Live-only IPTV opens Live TV; IPTV movies and series expose Home and Search.
Search also remains available for configured Seerr discovery, and Plex keeps its
Home discovery surface. Library metadata comes from the existing bounded
navigation snapshot and library discovery, not a channel/title scan. Failed
accounts retain their last-known libraries; removed accounts cannot contribute.
Initial navigation discovery, Settings library refreshes, and account-selection
refreshes publish through one `LibraryDiscoveryModel` path to both navigation
and Settings. Cancelled or changed-profile/credential results cannot publish,
and an older request cannot overwrite a newer published answer. Cancelling a
Settings refresh does not invalidate a pending shell refresh; each request clears
only its own loading markers. Settings loading state stays observed only by its
library detail pages.

The iPhone/iPad shell (also used by the iPad app on Mac) includes discovered,
enabled video libraries as native tab/sidebar destinations. Its navigation
editor uses the same inventory and profile-scoped hide/order preferences.
Library routes keep account-qualified identity and use the existing library
browser; long lists use native overflow rather than dropping destinations.
Direct library tabs share the scrolling page header with Downloads. More and
pushed libraries keep their inline title and Back action. On an editable library
tab, including one under More, the profile menu offers **Edit library** and
**Settings**. A library pushed from another page keeps its own edit action
without inheriting the tab's profile menu.
Mobile Libraries settings and navigation refresh through the same scoped
discovery path, using `FeatureHomeCore.NavigationLibraryDiscovery` for the
same supersession/cancellation protection as Apple TV. Disabled or removed
accounts cannot contribute shortcuts, and refreshes preserve explicit hides.

An untouched Watchlist appears when the profile's hydrated local/native union
has items. Removing its last item does not evict its open page: it hides after
leaving, or on the next launch. Show and Hide are durable overrides; reordering
another row never converts automatic visibility into a manual preference.
Reset Navigation restores automatic defaults. Legacy hidden choices and
explicit whole-navigation arrangements are retained on decoding; an untouched
legacy default or library-only arrangement remains automatic. Runtime content
facts and the temporary open-page exception are never synced as preferences.

## Pinned sidebar remote navigation

At a visible pinned-navigation root, Back opens the menu on the current
destination. If already on Home, the next Back exits directly from the menu.
Otherwise, Back from the menu shows Home while keeping navigation open and focused
on its Home row; the following Back is left to tvOS to exit. Returning Home uses
the existing rendered-page handoff with a navigation focus target, so content never
takes focus and extra Back presses cannot exit before Home appears. Select or Right
still enters the page, where Back always opens navigation again. Leaving the active
scene releases menu focus so reopening starts in the content. Back
inside pushed pages and presentations still belongs to those surfaces. A hidden
Home destination is temporarily available for this explicit return without
changing the profile's hidden/order preferences. Native navigation and its
optional exit protection are unchanged.

`HomeTab` applies `NavigationRailRootContentInset` only to its root, before
registering destinations. Home, Watchlist and library roots retain their sidebar
clearance while details hide the rail; hiding chrome must not resize retained
rows or grids. Pushed pages still receive the shell's zero inset and remain
full-bleed. Native navigation roots keep their zero custom inset.

`SearchTab` likewise applies `NavigationRailSearchRootInset` only to its root,
before registering destinations. The native search field keeps room for the
page button while the surrounding navigation stack stays full-screen and fixed
during pushes and pops. Hiding pinned chrome must not change the stack's bounds
or move the retained search field; pushed details have no search-header padding.

`NavigationRailEdgeCatcher` passively observes arrow presses and indirect-touch
swipes. Left at an unresolved content edge opens the sidebar; Right at an
unresolved sidebar edge returns to the page. Both paths wait for native focus to
settle and do nothing if it moved or the sidebar's focus state changed. The Home
hero disables this fallback and requests entry at its own logical leading edge.
Return-focus capture uses the same content eligibility rules as fresh entry:
the hero's one-point directional guards are never saved as return destinations.
Otherwise Hero + Showcase can restore its Left guard and immediately reopen the
sidebar instead of returning to the hero action row.
Unchanged focus alone does not mean a row has ended. A short swipe can leave
focus on an interior card. Before opening, the observer checks for content
scrolled past the leading edge and earlier focusable items on the same row,
including shorter neighbors. It searches the nearest scroll view or, for fixed
toolbars and headers, the control's own host. Back still opens the menu from
any card. Focus environments conforming to `HorizontalNavigationInputOwning`
keep horizontal adjustments, and presented screens keep input away from the
background rail. The native Search controller remains eligible for its
keyboard-edge handoff. Press, swipe, and deferred Search callbacks recheck
ownership before requesting navigation.

On tvOS, indirect touch-down and subsequent movement can use different coordinate
frames inside wide scrolling rows. `SwipeTravel` anchors at the first movement
sample, not touch-down; otherwise a left swipe from Continue Watching can look
like thousands of points to the right. The observer never recognizes, cancels,
or delays native touch gestures. Enable `PLZHFOCUS_STDOUT=1` for sidebar decisions
in the device console.

## Where to look first

- `AppState.swift` — the orchestration entry point.
- `RootView.swift` + `MainTabView.swift` — the root navigation.
- `PlaybackEngineComposition.swift` — how the Plozzigen (AetherEngine) engine
  is injected without leaking past this module.
