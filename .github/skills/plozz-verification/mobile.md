# iPhone, iPhone Duo and iPad

For iPhone and iPad, run [Apple setup and simulator boot](apple.md)
with the [primary runtime](../../../docs/testing-policy.md#which-check).

## iPhone

```bash
model=iPhone-17-Pro
runtime=iOS-27-0
```

Start in portrait. Check compact navigation, overflow and keyboard dismissal.
For rotation-sensitive paths, repeat in landscape.

## iPhone Duo

The [feature review runner](../../../docs/feature-review.md) selects a
compatible runtime and drives the active panel. For example:

```sh
tools/feature-shots.py Appearance --route duo settings 'tap settings-category-appearance' 'wait appearance-cards'
```

Check that Cards appears on the active panel. This doesn't prove folding or
rotation. Exercise those separately when affected, or report the gap.

## iPad

```bash
model=iPad-Pro-11-inch-M4-8GB
runtime=iOS-27-0
```

Start full width. Check the regular layout, sidebar or popover and the
selected item after dismissal. For adaptive behavior repeat in a narrow
window; a full-width result doesn't cover the transition.

## Interaction

After boot, `tools/xcbuild.sh ios -scheme PlozziOSInteractionTests test`
with the selected `-only-testing:Target/Class/Method` builds and launches
the presentation host. Wait for the named control to be hittable. Tap, hold
or type and confirm the destination. For [probes](../../../docs/agent-device-debugging.md#warm-ui-sessions)
choose `iphone`, `ipad` or `duo` (`--xctest` for Duo taps). Check [evidence](apple.md#evidence)
and exit the shell before switching devices.
