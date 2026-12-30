# iPhone and iPad

Choose one destination per shell, then run [Apple setup and simulator boot](apple.md).
Use the [primary runtime](../../../docs/testing-policy.md#which-check) for both.

## iPhone

```bash
model=iPhone-17-Pro
runtime=iOS-27-0
```

Start in portrait. Check compact navigation, overflow and keyboard dismissal.
For rotation-sensitive paths, repeat in landscape.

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
choose `iphone` or `ipad` to match the device. Check [evidence](apple.md#evidence)
and exit the shell before switching devices.
