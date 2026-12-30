# Screenshots and media credits

The README hero shows a cropped Mac Movies grid with a soft fade at the bottom.
Only the wordmark animates.
The [demo library credits](assets/readme/poster-credits.json) list the original
posters, creators and licenses. The app resizes the posters for the grid.
The gradient wordmark and Apple icon ([Simple Icons](https://simpleicons.org/))
match plozz.app. The two download links are separate from the animation.
Both the hero and the Apple TV playback GIF have still alternatives
for reduced motion. See the [film credits](../README.md#license-and-credits).

The README also uses published App Store artwork for offline downloads on iPhone
and Live TV on iPad. Each image highlights a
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

**Agents:** run this as part of the handoff, not on every edit or build.
It applies to UI bug fixes as well as new features. PR contributors are
welcome to include a sanitized screenshot or clip, but it is optional.

- **Real media for local maintainer demos:** when private machine guidance
  configures local/LAN media servers, **always use real movies, TV series,
  episodes, albums, and real server posters, backdrops, clearlogos, and stills**
  for visual review screenshots, comparison sheets, prototypes, and clips
  (staging downloaded images or temporary fixture data under untracked `.build/`
  so copyrighted assets are never committed to git). Do **not** generate
  procedural/gradient placeholder artwork, invent fake titles, or use
  open-source demo shorts (`Big Buck Bunny`, `Sintel`, `Tears of Steel`,
  `Wing It!`, `Charge`) for maintainer demos. External PR contributors without
  local test servers may use deterministic local fixtures, and public committed
  README / App Store listing assets still follow `## Preparing captures` and
  `## Publication checks` below.
- **Ready for feedback:** capture the changed state. Inspect the originals
  for clipping, focus, text and controls. Attach the actual image or labeled
  sheet inline, not just a path. For navigation, animation or interaction
  changes, include a short clip showing the behavior. Call out gaps.
- **Revisions:** batch related edits and refresh only the affected views and
  sizes. Show the latest result, using before/after when helpful. Don't rerun
  the full matrix for each critique.
- **Before review:** cover the final design on all affected targets (Apple TV,
  iPhone, iPad, iPhone Duo and Mac for shared UI). Reuse current evidence
  through review and merge unless the UI changes again. Don't reattach
  unchanged media. This is not a CI or merge gate.
- **Skip** nonvisual work. For a copy-only change with no wrapping or layout
  risk, use a current warm capture if it costs about five seconds or less;
  don't start a cold build for it. If text might clip, check the tightest
  affected size. A warm *capture* is not a rebuild: source changes require
  a fresh host and cold setup can take minutes.

This is local review evidence, not an upload, App Store artwork or a
replacement for behavioral tests. Use the smallest applicable command:

```sh
tools/feature-shots.py playback --regen
tools/feature-shots.py cards --only tv
tools/feature-shots.py downloads --only iphone ipad
tools/feature-shots.py home-editor-exit
tools/feature-shots.py Artwork --route iphone appearance 'tap appearance-artwork' 'wait artwork-preset-library'
tools/feature-shots.py tracker-status --view --only mac
tools/feature-shots.py appearance --only iphone ipad --device iphone="$PHONE" --device ipad="$PAD"
```

Use the [warm probe prerequisites](agent-device-debugging.md#fast-commands)
plus Pillow. Select Xcode with `DEVELOPER_DIR`; Duo requires the iOS 27.1+
SDK and a compatible Duo runtime. Use `--regen` the first time after adding
fixture files. Without `--device`, each missing destination gets a fresh
owned simulator that is shut down and deleted on exit. Provide explicitly
owned, booted simulator UUIDs to avoid repeated boots. Fresh simulators boot
one at a time to limit contention. Direct mobile targets still share one
build and can capture in parallel. Mobile swipes and Duo taps/toggles select XCTest
up front; these cost more and can miss intermediate animation frames
while XCTest waits for an action to finish. Mac renders standalone views
offscreen. The Playback, Appearance and Cards presets cover TV and mobile
only; they do not substitute a mock desktop settings screen. Duo
captures the active portrait panel matching the fixture's viewport; this
doesn't exercise folding or landscape.

For `home-editor-exit`, record the active Duo panel continuously with
`simctl io recordVideo` during the route. Follow the first two populated rows:
the card edge should show a quarter of the next poster. Artwork should stay
bright as the outlines disappear and the rows move into place. The trailing
artwork should extend behind the vertical toolbar without a final jump. Track
the partial poster frame by frame: the card edge must expand with the artwork,
not cut through the last whole poster while the row grows.
With a populated Hero, follow the wordmark separately from the backdrop:
it should stay single as the image expands and Continue Watching moves down.
On a tall iPhone, inspect the bottom of the picture behind Play frame by frame.
The reflection must grow from that edge, with no dark strip between them.
A settled screenshot cannot show this.

For the fastest handoff, reuse **already running** interactive probes on the
same source. Start them with the recipe's `--fixture` and position each at
the desired state before capture. Pass each printed session ID, not its
client path. A live comparison only checks the final named target; it never
replays setup actions or quits a session it didn't start.

```sh
tools/feature-shots.py appearance --live tv="$TV_RUN" --live iphone="$PHONE_RUN" \
  --live ipad="$PAD_RUN" --live duo="$DUO_RUN"
```

### Targeting a new view

If the view is reachable from a [probe fixture](agent-device-debugging.md#warm-ui-sessions),
use `--route PLATFORM FIXTURE [COMMAND ...] 'wait NAME'`. On TV use
`focus NAME` when focus matters. Repeat `--route` for additional targets.
Only declared targets run; `mobile` covers `iphone`, `ipad` and `duo`, with
individual routes taking precedence. Save recurring routes as arrays in
[feature-shots.json](../tools/feature-shots.json); no preset is necessary
for a one-off. Missing routes requested by `--only` are errors.

For a standalone component, even one with no focus or accessibility target,
add one case in [FeatureShot.swift](../Tests/SimulatorProbeSupport/FeatureShot.swift):
`case "view.my-feature": ready(MyFeature(...))`. Supply the real environment and,
when local test servers are configured in private machine guidance, seed real
titles and real server posters/backdrops/logos from untracked `.build/` files
rather than procedural placeholder art or invented titles (clean up temporary
fixture edits before committing). Use `#if os(...)` for platform-specific views. For
Mac, include the component and its dependencies in `PlozzMacOffscreenTests`
in `project.yml`, then regenerate with `--regen`. Then run
`tools/feature-shots.py my-feature --view --only iphone` or omit `--only` for
all five. No shipping route, JSON entry or driver changes are needed. This
mounts compiled Swift, not an arbitrary type name. The mount signal confirms
nonzero layout, not async loading: for a loaded state, use
`--route iphone view.my-feature 'wait loaded-control'` with a unique marker.
Use `--fixture view.my-feature` for the corresponding direct warm session.

For TV music, use `view.music-rail`, `view.music-top` or `view.music-sidebar`
with the same silent album and playlist rows. From Northern Lights, press
Down to Daybreak and open it. Check the first push in a fresh process: neither
row should resize or flash gray as the sidebar hides. In the album playback
route below, check that Back restores the album, then its origin, without
stopping playback. For Search, compare `search-results` and
`search-results-seerr` with `--view --only tv iphone ipad duo`.

```sh
tools/feature-shots.py Album --route tv view.music-rail 'focus Northern Lights' select 'focus Play' select 'focus Pause' menu 'focus Play'
```

Do not use audible playback, blind delays, or a lookalike view (and keep
downloaded real-library artwork and credentials in untracked `.build/` storage,
never in git commits or public GitHub posts). If a transition can't be verified,
capture the target view directly and report the unverified transition.

### Short interaction clips

Add `--video` when motion matters. FFmpeg with `libx264` is needed only for
clips. Each target gets a silent H.264 MP4 and a settled final screenshot
from the same run. For example:

```sh
tools/feature-shots.py Artwork --video --route iphone appearance 'tap appearance-artwork' 'wait artwork-preset-library'
tools/feature-shots.py Playback --video --route tv playback down 'focus Autoplay next playlist item'
tools/feature-shots.py Status --video --route mac controls 'toggle show-username' 'wait show-username'
```

Use a short route that finishes at rest. The recorder samples the fixture
before, between and after actions (up to 15 samples/s, 12 seconds, 180 samples)
and preserves elapsed time. Slow captures or blocking commands can leave gaps;
don't use these clips for frame timing. `--live` observes the current state
without replaying any route actions. Inspect the clip before sharing it;
don't send static movies for still views.

Each successful run prints the location of a private
`.build/feature-shots/review-*/` directory with the full-size JPEGs,
`comparison.jpg` and `manifest.json` (revision, local input digest, routes,
dimensions, hashes and timings). The runner rejects blank or unstable
final frames and source changes during capture.

## Provenance (committed README and App Store assets only)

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
