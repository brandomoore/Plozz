# Screenshots and media credits

The README uses selected published App Store artwork: Home on Apple TV,
offline downloads on iPhone, and Live TV on iPad. Each image highlights a
different feature, with real app captures in promotional layouts. Local, content-versioned
JPEG copies keep the gallery independent of Apple's image URLs.
[App Store image records](assets/app-store/provenance.json) retain the source
URLs, retrieval date, dimensions and hashes. These are Apple-hosted derivatives,
not new captures or submission-sized originals; no local retouching was applied.
The older raw-capture records below do not establish the app revision of these
newer captures.

The retained raw simulator screenshots show Home and library views using a
catalog of 20 real film titles, including multiple in-progress films at distinct
playback positions. Full-bleed covers use licensed film frames and historical
public-domain artwork. Online metadata and artwork are disabled for capture.
The demonstration library is not bundled with Plozz.

## Feature review

At the end of a visible change, capture the same feature on Apple TV, iPhone,
iPad, iPhone Duo and Mac wherever supported. Review the labeled comparison
and open the original frames to check clipping, focus, text and controls.
Include the comparison in the handoff, noting any gaps. This is a local
development step, not an upload, an App Store capture or a replacement for
behavior tests.

```sh
tools/feature-shots.py appearance --regen
tools/feature-shots.py cards
tools/feature-shots.py appearance --only iphone ipad --device iphone="$PHONE" --device ipad="$PAD"
```

Use the [warm probe prerequisites](agent-device-debugging.md#fast-commands)
plus Pillow. Select Xcode with `DEVELOPER_DIR`; Duo requires the iOS 27.1+
SDK and a compatible Duo runtime. Use `--regen` the first time after adding
fixture files. Without `--device`, each missing destination gets a fresh
owned simulator that is shut down and deleted on exit. Provide explicitly
owned, booted simulator UUIDs to avoid repeated boots. The three mobile
targets share one build and the runner limits concurrent launches. Mac
renders actual controls offscreen, not an active desktop window. Duo
captures the active portrait panel matching the fixture's viewport; this
doesn't exercise folding or landscape.

For the fastest handoff, reuse **already running** interactive probes on the
same source. Start them with the recipe's `--fixture` and position each at
the desired state before capture. Pass each printed session ID, not its
client path. A live comparison only checks the final named target; it never
replays setup actions or quits a session it didn't start.

```sh
tools/feature-shots.py appearance --live tv="$TV_RUN" --live iphone="$PHONE_RUN" \
  --live ipad="$PAD_RUN" --live duo="$DUO_RUN" --live mac="$MAC_RUN"
```

Register a state in [feature-shots.json](../tools/feature-shots.json). Each
target array is an allowlisted probe fixture, optional input commands, then
a required `focus NAME` (TV) or `wait NAME` (mobile/Mac). The `mobile`
route covers `iphone`, `ipad` and `duo`; individual routes override it.
For new screens, expose the production view in the appropriate synthetic
host and add its named route to the probe. Do not use real libraries,
credentials, system screenshots, audible playback, blind delays or a
lookalike view. Use `--only` for genuinely platform-specific changes and
identify what wasn't captured. A missing route or failed assertion is an
error, not a placeholder.

Each successful run prints the location of a private
`.build/feature-shots/review-*/` directory with the full-size JPEGs,
`comparison.jpg` and `manifest.json` (revision, local input digest, routes,
dimensions, hashes and timings). The runner rejects blank or unstable
frames and source changes during capture. Treat animation and video
separately: use a reproducible static fixture for this comparison.

## Provenance

- [Image records](assets/screenshots/provenance.json) identify the app revision,
  original PNG hashes and published JPEG hashes.
- [Media records](assets/screenshots/media-credits.json) and
  [public credits](https://plozz.app/media-credits/) identify creators, source
  evidence, licenses and crop/adaptation notices. Third-party media is not
  licensed under Plozz's GPL-3.0 license or App Store Exception.
- The separately retained `demo-media-source.zip` describes the previous
  procedural collection, not the current screenshots.

The catalog fixture supplies reviewed data to Plozz's normal media-provider
client; it is not a real Jellyfin deployment or an interoperability test.
The capture bootstrap configures this local source and completes onboarding
through existing app paths. It also keeps the internal screenshot router from
cancelling its own navigation before an acknowledgement. It does not recreate,
paint over or replace the application interface.

The player and subtitle editor show the actual licensed film Wing It!.
Scene-description captions were prepared for demonstration, not presented as
official film dialogue or translations. Watch progress is synthetic but stays
within the real editions' runtimes. Archive editions may be incomplete.

## Preparing captures

Use an isolated checkout and fresh, owned simulators with no personal accounts
or libraries. Follow the repository's build-lease and signing procedures. Do not
reset or reuse another session's simulator, and do not deploy capture builds to
physical devices.

Acquire only the precisely identified source editions and retain their rights
records. Use matching full-bleed artwork without padding, then serve the reviewed
catalog through an owned loopback fixture. The legacy NFS capture variable
enables the existing command channel; it does not require connecting a personal
share.

The DEBUG-only screenshot directors accept named requests in the app's
Documents directory:

```text
home
library
play?title=Wing%20It%21&at=66.625&pause=1&subs=0
play?title=Wing%20It%21&at=66.625&panel=subtitleStyle&pause=1&subs=1
```

Require a successful acknowledgement and loaded artwork before capturing the
framebuffer with `xcrun simctl io <owned-simulator-id> screenshot`. A missing
title, blank poster, loading screen or timed-out request is not a usable image.
Keep progress values within each actual video's runtime.

Native PNGs can be normalized to sRGB with an opaque alpha channel removed.
Raw-capture JPEGs are proportionally resized from those originals. Do not stretch
screens, replace app text, add fictional controls or paint over unapproved art.
Keep portrait iPad captures portrait unless the app was genuinely captured in
landscape.

Stop the fixture server and owned simulators after capture. Retain the native
PNGs and source records. Use content-versioned image filenames when updating
the README so cached previews do not retain the previous image.

## Publication checks

Review every visible frame, poster, backdrop, avatar, description and caption
for reuse permission. Buying or streaming a film, using a metadata service, or
distributing a free app does not itself grant permission to reproduce its art.
Do not use the historical commercial-title lists or personal-share defaults in
older capture scripts for public assets.

Verify README image paths, image dimensions and provenance hashes. Keep
unreferenced or unapproved captures out of the published screenshot directory.
The marketing website has its own reviewed screenshot inventory and
publication checks; follow that repository's import instructions rather than
copying images into it implicitly.

For App Store assets, use the
[current Apple screenshot specifications](https://developer.apple.com/help/app-store-connect/reference/app-information/screenshot-specifications/)
and [asset guidance](https://developer.apple.com/app-store/asset-best-practices/).
README JPEGs are not submission-sized originals. Confirm the final screenshots
match the intended submission build, and obtain design approval before
localization, upload or submission. Asset records do not guarantee legal
clearance or App Store approval.

## Channel identity theme comparison

`PlozzChannelIdentityCaptureTests/testNativeBylineThemes` in
`PlozzHomeFixtureTests` captures the Byline artwork in Light, Dark, and Black using
the production tvOS guide, sidebar, hero, and focus components. Run this selected
test on an owned Apple TV 4K simulator. The fixture uses identical sample
channels, category moods, a fixed schedule, and the same focused programme for
all images.

The fixture-only `PLOZZ_CHANNEL_IDENTITY_THEME` launch environment selects
`light`, `dark`, or `black`. These are native simulator captures, not physical-TV
captures or a configured user's library. The saved
`assets/plozz-oled-icon-concept.svg` and matching PNG are separate icon
explorations, not shipping assets.
