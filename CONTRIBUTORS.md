# Contributors

Plozz is maintained by [Brandon Moore](https://github.com/brandomoore).
Thank you to the community contributors below, and to everyone helping with
reports, testing, translations, documentation and support.

These credits include adapted proposals, not only commits GitHub counts in its
[contributor graph](https://github.com/brandomoore/Plozz/graphs/contributors).
Entries and README portraits are ordered by merged or adopted PR count, most
first, with alphabetical ties. Each PR counts once, including partial
adaptations; follow-up commits do not increase its count. This measures
contribution frequency, not effort or impact. A source PR link does not imply
that every change in that PR was adopted.

## tresby

18 merged or adopted PRs. [Profile](https://github.com/tresby)

- HTTP connectivity and per-stream M3U headers:
  [#62](https://github.com/brandomoore/Plozz/pull/62),
  [#63](https://github.com/brandomoore/Plozz/pull/63).
- Channel-logo backgrounds, Live TV playback and guide browsing:
  [#64](https://github.com/brandomoore/Plozz/pull/64),
  [#67](https://github.com/brandomoore/Plozz/pull/67),
  [#71](https://github.com/brandomoore/Plozz/pull/71).
- Per-kind skip modes and community markers:
  [#65](https://github.com/brandomoore/Plozz/pull/65).
- Native subtitle formatting, WebVTT positioning and readable green subtitles:
  [#66](https://github.com/brandomoore/Plozz/pull/66),
  [#70](https://github.com/brandomoore/Plozz/pull/70),
  [#72](https://github.com/brandomoore/Plozz/pull/72).
- Artwork-tinted background proposal:
  [#75](https://github.com/brandomoore/Plozz/pull/75), adapted as profile-scoped
  artwork gradients across themes in
  [6d27b18593](https://github.com/brandomoore/Plozz/commit/6d27b18593ca6dd2cbe815d052265ae863918368).
- On-device scrub previews, live HLS seeking/previews, AirPlay audio continuity,
  and redirected/encrypted live previews:
  [#80](https://github.com/brandomoore/Plozz/pull/80),
  [#92](https://github.com/brandomoore/Plozz/pull/92),
  [#97](https://github.com/brandomoore/Plozz/pull/97),
  [#102](https://github.com/brandomoore/Plozz/pull/102),
  [#282](https://github.com/brandomoore/Plozz/pull/282).
- Reusable UIKit Live TV programme grid and pinned time ruler:
  [#558](https://github.com/brandomoore/Plozz/pull/558), adapted from
  [43c757c6a7](https://github.com/brandomoore/Plozz/commit/43c757c6a70b4ebe421760651c9f114e0dd1df86).
- Live HLS DVR scrub previews and HomePod audio on resume:
  [#579](https://github.com/brandomoore/Plozz/pull/579),
  [#580](https://github.com/brandomoore/Plozz/pull/580).

## moofone

17 merged or adopted PRs. [Profile](https://github.com/moofone)

- Saved guide-index answers for IPTV guide batches:
  [#456](https://github.com/brandomoore/Plozz/pull/456), integrated with
  revision-scoped lineup validation in
  [e4ba4d28af](https://github.com/brandomoore/Plozz/commit/e4ba4d28af12d58208881eb1c42e87ff7fc2b6c1).
- Opening Live TV from saved rows and a saved lineup:
  [#458](https://github.com/brandomoore/Plozz/pull/458), integrated in
  [028557653b](https://github.com/brandomoore/Plozz/commit/028557653bed90b6fd3193c3242029573bb156ba).
- Reusing the IPTV lineup lookup and guide document across saved guide reads:
  [#471](https://github.com/brandomoore/Plozz/pull/471), integrated in
  [e5291c063f](https://github.com/brandomoore/Plozz/commit/e5291c063f576a6f53258cf1a601055d58f265a4).
- Per-source Xtream live stream format selection from
  [#506](https://github.com/brandomoore/Plozz/pull/506)
  ([original contribution](https://github.com/brandomoore/Plozz/commit/2e17e3492231c637c0b96a0324ba0e2e9f87a68e)),
  adapted for each viewer's Sources settings. This does not include the PR's
  fast-start playback changes.
- Alternate IPTV server addresses, account-scoped failover and parallel portal warmup:
  [#507](https://github.com/brandomoore/Plozz/pull/507), integrated in
  [b7d695714f](https://github.com/brandomoore/Plozz/commit/b7d695714f42735b788121461015e4b6e32e400d).
- Fixes for races during Live TV startup, teardown, handoff and authentication:
  [#518](https://github.com/brandomoore/Plozz/pull/518), integrated in
  [75a1148027](https://github.com/brandomoore/Plozz/commit/75a11480271c58ee0d560d2629f97e732f755f61).
- Live edge renewal, catalog read caching, channel switching, guide updates,
  and Xtream live format defaults:
  [#548](https://github.com/brandomoore/Plozz/pull/548),
  [#549](https://github.com/brandomoore/Plozz/pull/549),
  [#551](https://github.com/brandomoore/Plozz/pull/551),
  [#552](https://github.com/brandomoore/Plozz/pull/552),
  [#553](https://github.com/brandomoore/Plozz/pull/553).
- Single-channel Live TV fast join and direct transport-stream playback:
  [#554](https://github.com/brandomoore/Plozz/pull/554), built on
  [AetherEngine#3](https://github.com/brandomoore/AetherEngine/pull/3) and
  [AetherEngine#4](https://github.com/brandomoore/AetherEngine/pull/4).
- Batched Apple build lease finalization and a runner-owned test log reader:
  [#604](https://github.com/brandomoore/Plozz/pull/604).
- Recovering startup when tvOS skips activation behind the profile picker:
  [#694](https://github.com/brandomoore/Plozz/pull/694).
- Live TV performance work integrated in [#704](https://github.com/brandomoore/Plozz/pull/704):
  keeping IPTV reads responsive during refreshes and avoiding redundant iCloud writes,
  with fewer rewind control updates adapted from [#705](https://github.com/brandomoore/Plozz/pull/705)
  and faster lineup loading, search, guide updates and poster rendering adapted from
  [#706](https://github.com/brandomoore/Plozz/pull/706). The guide redesign was not
  adopted. The network directory, logo ranking and station matching in
  #704 also informed the provider-first channel logo fallback.
  Further adaptations from #704 cover playlist
  channel identity, mixed playlists, sign-in races, file seeks, cancelled
  channel switches and log redaction.
- Live source teardown, stream clock alignment and rewind buffering in the
  Plozz engine fork, from [AetherEngine#5](https://github.com/brandomoore/AetherEngine/pull/5),
  [AetherEngine#8](https://github.com/brandomoore/AetherEngine/pull/8) and
  [AetherEngine#9](https://github.com/brandomoore/AetherEngine/pull/9) via #705.

## kristofferR

5 merged or adopted PRs. [Profile](https://github.com/kristofferR)

- Browse artwork caching, off-main-thread poster compositing, scrolling
  benchmarks and directional prefetch:
  [#98](https://github.com/brandomoore/Plozz/pull/98),
  [#99](https://github.com/brandomoore/Plozz/pull/99),
  [#100](https://github.com/brandomoore/Plozz/pull/100),
  [#101](https://github.com/brandomoore/Plozz/pull/101).
- Custom watched-indicator colors:
  [#166](https://github.com/brandomoore/Plozz/pull/166), cherry-picked from
  [c12640783d](https://github.com/brandomoore/Plozz/commit/c12640783d5e91a81a808e04311eb89d9df72051).
  Original authorship and the source reference are retained in
  [853f399029](https://github.com/brandomoore/Plozz/commit/853f399029f178c4ca6b54c1af77952a089ed2bd);
  the shared-swatches follow-up
  [7312c0f2a4](https://github.com/brandomoore/Plozz/commit/7312c0f2a4a6faa4358933747b7c16f971c75ca9)
  also references the PR.

## mossline

5 merged or adopted PRs. [Profile](https://github.com/mossline)

- Identifying the song playing in a movie:
  [#383](https://github.com/brandomoore/Plozz/pull/383).
- Allowing display sleep while a hero trailer plays:
  [#392](https://github.com/brandomoore/Plozz/pull/392).
- In-player Continue Watching:
  [#393](https://github.com/brandomoore/Plozz/pull/393), adapted to Home
  preferences in
  [2fe0dfc6b4](https://github.com/brandomoore/Plozz/commit/2fe0dfc6b43cb3f5094c6ee495408d342b311ef6).
  The integration preserves the source PR and human co-author credit.
- Restoring Picture in Picture to the player on app return:
  [#398](https://github.com/brandomoore/Plozz/pull/398).
- Adaptive season menu and layout tests:
  [#522](https://github.com/brandomoore/Plozz/pull/522), shared by iPhone,
  iPad and Mac as the Adaptive season picker.

## MargeyShah

4 merged or adopted PRs. [Profile](https://github.com/MargeyShah)

- State-management guidance and content-refresh lifecycle proposals:
  [#440](https://github.com/brandomoore/Plozz/pull/440) and
  [#442](https://github.com/brandomoore/Plozz/pull/442), adapted in
  [3217ab666c](https://github.com/brandomoore/Plozz/commit/3217ab666c86786833130cfcd6301d00b59bf40b).
- Community skip-marker and after-credits proposal:
  [#444](https://github.com/brandomoore/Plozz/pull/444), adapted in
  [eb0fd6b70e](https://github.com/brandomoore/Plozz/commit/eb0fd6b70e1002b4ae6f4342573906f41ffc304b).
  The adopted behavior keeps distinct credits windows and does not infer
  after-credits scenes from short tails.
- Detail-hero sizing during native back navigation:
  [#457](https://github.com/brandomoore/Plozz/pull/457), specifically the
  detail-local geometry from the reviewed
  [67820fdfa3 snapshot](https://github.com/brandomoore/Plozz/commit/67820fdfa3b6686574d39769f853bbd745ea163a),
  adapted in
  [5e1381d0e9](https://github.com/brandomoore/Plozz/commit/5e1381d0e9f45a6f7a490b0a500bc1a6989ecb5e).
  This credits only that accepted part, not the broader Home, networking,
  Search or transition changes in the PR. The integration also contains
  separately requested Related/Cast sizing and native-gesture handling.
- Non-UI networking and Jellyfin scheduling ideas from the same
  [#457](https://github.com/brandomoore/Plozz/pull/457), originally in
  [8e3a47fd3e](https://github.com/brandomoore/Plozz/commit/8e3a47fd3e81118f311e33e7225a23e44bee94a4):
  shared foreground session pools, independently cancellable GET sharing,
  lightweight collection probes and bounded recency scheduling. This adaptation
  reuses the reviewed primary and alternative candidate repairs, preserves
  exhaustive Next Up, keeps discovery cookie stores isolated, and does not adopt
  the broader UI changes.

The #457 source-to-integration reference above was added retrospectively:
the published integration commit omitted it. Its history has not been rewritten.

## lenisko

2 merged or adopted PRs. [Profile](https://github.com/lenisko)

- Smoother transitions into playback and back to the detail page:
  [#564](https://github.com/brandomoore/Plozz/pull/564), integrated in
  [d5435cd406](https://github.com/brandomoore/Plozz/commit/d5435cd406dafa2e6fa234663e9434dcc59538e6).
- Optional transport feedback for remote jumps, returning focus to Metadata Providers,
  and explicit side-by-side Apple TV build names, adapted from
  [#588](https://github.com/brandomoore/Plozz/pull/588).

## pkajaba

2 merged or adopted PRs. [Profile](https://github.com/pkajaba)

- Automatic Picture in Picture for playing videos on iPhone and iPad,
  including the per-profile setting, Settings search, and regression tests:
  [#614](https://github.com/brandomoore/Plozz/pull/614).
- Keeping the Apple TV playback timeline left to right in right-to-left layouts:
  [#651](https://github.com/brandomoore/Plozz/pull/651).

## sale7205

2 merged or adopted PRs. [Profile](https://github.com/sale7205)

- Xtream channel numbers, sorting and saved-lineup upgrades:
  [#710](https://github.com/brandomoore/Plozz/pull/710).
- Making the rolled-back IPTV journal test independent of SQLite cache defaults:
  [#711](https://github.com/brandomoore/Plozz/pull/711).

## Fletcher-Alderton

1 merged or adopted PR. [Profile](https://github.com/Fletcher-Alderton)

- Mouse movement and cursor hiding for the iPad player on Mac:
  [#612](https://github.com/brandomoore/Plozz/pull/612), adapted from
  [f02bfd3b39](https://github.com/brandomoore/Plozz/commit/f02bfd3b392f1380b4b744d6484e87c2334e7544)
  to use UIKit's pointer API.

## gbballpack

1 merged or adopted PR. [Profile](https://github.com/gbballpack)

- Preventing an Apple TV crash when opening Playback Info:
  [#525](https://github.com/brandomoore/Plozz/pull/525), integrated in
  [0e56040387](https://github.com/brandomoore/Plozz/commit/0e56040387e25f73833590636c563ffc5128b4c1).

## sumps71

1 merged or adopted PR. [Profile](https://github.com/sumps71)

- Preventing an accidental Apple TV player exit when Back overlaps controls
  auto-hide: [#613](https://github.com/brandomoore/Plozz/pull/613), adapted as a
  short Back guard without a setting or confirmation dialog.

## teymourb

1 merged or adopted PR. [Profile](https://github.com/teymourb)

- Preserving Dolby Vision conversion for confirmed Profile 7 MEL:
  [#418](https://github.com/brandomoore/Plozz/pull/418), integrated in
  [808dcd7f18](https://github.com/brandomoore/Plozz/commit/808dcd7f1803a90681d4e3de8fece80d905ce9a1).

## tobiasosDev

1 merged or adopted PR. [Profile](https://github.com/tobiasosDev)

- Faster Apple TV startup, Home row navigation, poster rendering and season
  browsing: [#598](https://github.com/brandomoore/Plozz/pull/598).

## Keeping credit intact

Original authorship remains in the retained contributor commits for directly
merged work. For adaptations, keep both the original source and the integrating
commit discoverable, even when only part of a proposal is used.
The [contribution guidance](.github/CONTRIBUTING.md#preserving-contribution-credit)
describes how to preserve those references through cherry-picks and squashes.

These community credits do not replace upstream copyright and license notices.
See [NOTICE.md](NOTICE.md), the README's
[library and service credits](README.md#license-and-credits), and the
[Mozz adaptation notice](Sources/FeatureMusic/iOS/Mozz-NOTICE.txt).

README portraits are circular crops of the contributors' public GitHub avatars,
displayed at 64 pixels. Their original profile and image URLs are recorded in
[the portrait provenance](docs/assets/contributors/provenance.json).
Keep that record and the README updated when adding or changing a portrait.
