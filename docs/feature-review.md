# Feature review

**Agents:** run this as part of the handoff, not on every edit or build.
It applies to UI bug fixes as well as new features. PR contributors are
welcome to include a sanitized screenshot or clip, but it is optional.

- **Media:** use real library titles and server artwork for maintainer demos,
  not placeholders or demo shorts. Stage private assets under untracked `.build/`.
  External contributors without test servers can use controlled local data.
  For README or App Store assets follow the [publication guide](screenshots.md).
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

For TV music, use `view.music-rail`, `view.music-top` or `view.music-sidebar`.
Check the first push and Back for resizing, flashes and lost playback.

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
