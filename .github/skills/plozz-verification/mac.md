# Mac

Follow [Apple setup](apple.md) **without** the simulator step. Check
`sw_vers -productVersion` and `uname -m` (Apple silicon). For hosted tests,
use `tools/xcbuild.sh macos -scheme PlozzMac test` with the selected
`-only-testing:Target/Class/Method`. It builds the test host and runs
`PlozzMacTests` with isolated fixtures, not an installed copy of Plozz.

Confirm the [hosted window](../../../Sources/AppShellMac/README.md) has
mounted the expected content. Check first responder before typing, the
clicked target and the selected menu item after reopening. Composited
checks need an active display. The default offscreen scheme and [Mac probe](../../../docs/agent-device-debugging.md#warm-ui-sessions)
can exercise standalone controls but can't prove pointer hit testing,
hover, keyboard focus or composited glass.

Inspect [evidence](apple.md#evidence). Let the tests close their own
windows and host. Don't quit an installed app or another viewer's session.
