# FeatureDiscovery

LAN auto-discovery of Jellyfin and Emby servers (Plozz's "drop the box on the
network and Plozz finds it" experience) plus the server-picker UI and
last-server persistence. Plex relies on `plex.tv` for server enumeration
in `ProviderPlex`, including advertised port 32400 connections, not LAN UDP.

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
- Jellyfin and Emby setup also check `/System/Info/Public` on HTTP 8096 and
  HTTPS 8920. Jellyfin additionally checks HTTP 3000 and 3001 for the Remux
  [Docker](https://github.com/lostb1t/remux#docker) and
  [Compose](https://github.com/lostb1t/remux/blob/main/docker/compose.yml)
  configurations. Only the selected provider's verified identities appear.
  On one host, a verified HTTPS result takes precedence over a matching HTTP
  result from these checks. Different server IDs can share a host.
- Default-port checks use private IPv4 addresses within the local /24 per
  interface (512 hosts total). Jellyfin and Emby share a six-second scan
  deadline with UDP and Bonjour and allow up to 64 simultaneous default-port
  requests. These checks send no credentials and follow no redirects. Silo
  checks its native API on 8090 with its own 32-request limit.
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
`ServerPickerViewModelTests/testLiveJellyfinBonjourPicker` accepts
`PLOZZ_LIVE_JELLYFIN_DISCOVERY_ID` to verify the Bonjour-only path through
selection of a live server without signing in.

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
