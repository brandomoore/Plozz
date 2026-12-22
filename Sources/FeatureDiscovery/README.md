# FeatureDiscovery

LAN auto-discovery of Jellyfin and Emby servers (Plozz's "drop the box on the
network and Plozz finds it" experience) plus the server-picker UI and
last-server persistence. Plex relies on `plex.tv` for server enumeration
in `ProviderPlex`, not LAN UDP.

## Responsibility

- `ServerDiscovering` — the platform-agnostic protocol; an
  `AsyncStream<MediaServer>` of unique servers, capped by a timeout.
  Lives in its own portable file so view-models can depend on the
  abstraction without importing the `Network`-based implementation.
- `JellyfinDiscoveryParser` — parses the shared Jellyfin/Emby UDP discovery responses
  into `MediaServer` value types (independent of the transport so it's
  unit-testable on Linux).
- On Apple platforms, native discovery sends the provider's UDP probe on port
  7359 using bounded subnet unicast and best-effort broadcast. The same scan
  browses `_jellyfin._tcp` or `_emby._tcp` in the local Bonjour domain.
- Jellyfin setup also checks `/System/Info/Public` on HTTP port 3000, the
  [Remux Docker default](https://github.com/lostb1t/remux#docker). This uses
  the same bounded private IPv4 discovery as Silo (at most the local /24 per
  interface, 512 candidates total, 32 concurrent requests). It sends no
  credentials, follows no redirects and requires a Jellyfin product, server
  ID and name. Results stream alongside UDP without extending the scan.
- `ServerPickerView` + `ServerPickerViewModel` — the focusable tvOS UI
  that streams discovered servers, supports manual URL entry, validates
  the URL via the appropriate provider, and surfaces clear loading /
  empty / error states.
- Provider setup uses `DiscoveryOnlyServerStore`: no saved household addresses
  or server logins are shown or probed. A LAN result is verified before sign-in.

## When multiple servers share a host

Changing the HTTP port does not change the UDP discovery port. If only
Jellyfin owns UDP 7359, Emby can still accept sign-ins without answering a
native scan. For native responders, separate LAN addresses can resolve the
conflict. Alternatively, advertise each HTTP port as `_emby._tcp` or
`_jellyfin._tcp` with a `.local` SRV target.
For example, on a host running Avahi, `avahi-publish-service "Media Room"
_emby._tcp 18096` advertises a server listening on port 18096 while the
command runs. Set the optional TXT record `scheme=https` for a TLS listener.
Publish only on the intended network. Plozz checks the public identity at
the advertised port before showing a row; it does not use a TXT-supplied URL,
scan arbitrary HTTP ports, or sign anyone in. An unadvertised custom Docker
port cannot be inferred from the host's other services. Enter the mapped
address manually in that case.

To exercise the real iPhone picker, set `PLOZZ_LIVE_EMBY_DISCOVERY_ID` in the
test runner environment to the advertised test server's public ID and run
`LiveMobileServerOnboardingTests/testLiveEmbyDiscoveryOpensCredentialEntry`.
It taps the discovered row and stops at the username field without signing in.

## Invariants

- **No tokens stored here.** Only non-secret server metadata
  (`MediaServer`).
- **Every provider represented.** Server selection must produce a
  `MediaServer` whose `provider: ProviderKind` is set correctly — the
  rest of the app branches on that.
- **Network errors degrade visibly.** Discovery timing out is normal and
  yields the manual-URL fallback path, not an error toast.
- **Manual Jellyfin/Emby entry resolves before sign-in on both platforms.**
  Bare hosts and HTTP addresses try HTTPS first, then the conventional HTTP
  address and port 8096 when no port was entered. Explicit ports and proxy
  paths are preserved; explicit HTTPS never falls back to HTTP. At most three
  credential-free public-info requests use the short discovery timeout.
  Certificate/client-certificate rejection stops discovery rather than
  downgrading. Cancellation and rejected access stop further attempts.
  Only the verified server address is passed to password/Quick Connect sign-in
  after manual entry or selection of a UDP result. This does not add
  background polling or change Plex address selection.
- **Setup evidence is explicit-submission only.** Jellyfin/Emby validation records
  each attempted candidate and outcome in `ServerConnectionDiagnostics`, including
  successful fallback. Reports retain HTTP/HTTPS, port/prefix presence, timing,
  response format/status, and numeric transport errors, never addresses or payloads.
  Background reachability checks do not fill the journal. Connection policy,
  TLS checks, retry limits, and timeouts are unchanged by instrumentation.
- **Compiles without UI.** The parser + abstraction live in plain Swift;
  views are guarded by `#if canImport(SwiftUI)`.

## Where to look first

- `ServerDiscovering.swift` — the protocol every consumer should use.
- `JellyfinDiscoveryParser.swift` — UDP payload → `MediaServer`.
- `ServerPickerViewModel.swift` — the orchestration & validation loop.
