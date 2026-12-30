# Sync & Recovery

Most personal settings follow your [Plozz profile](profiles.md) when
iCloud Sync is on. For example, you can use the same subtitle color on
your TV and phone but choose a different card size on each.

## Sub-features

- `sync-profiles` Keep profiles, selected sources, [Watchlist](watchlist.md) and personal settings like Home layout, theme and playback preferences in sync.
- `sync-local` Keep a different display size, navigation style or season picker for the same profile on different devices.
- `sync-connections` Restore supported sign-ins with permission and reconnect servers that still need a login.
- `sync-setup` Send setup directly to another device without turning on ongoing iCloud Sync.
- `sync-recovery` Check sync status, retry a sync or recover from the cloud copy.

## How to get to it (user POV)

Turn on **Settings → iCloud Sync** on each device using the same iCloud
account. For a one-time transfer, use **Set Up Another Device** on that
page (**Device Setup** on Mac). If a server is listed but its library
won't open, check **Servers to Set Up** and the active profile's sources.

## Driving it with Plozz

Preconditions: Use two physical devices already signed in to the same
dedicated test Apple Account, with iCloud Sync on and builds using the
same CloudKit environment. Select the same Plozz profile on both and
keep a second profile for comparison.

Set different [display sizes](appearance.md) on the two devices. Change
the first profile's [subtitle color](subtitles.md) on one device. The
subtitle preview on the other device should update automatically. The
second profile's color and both display sizes should stay unchanged.

Restore the original color from the second device and check that it
returns automatically on the first. Restore both display sizes.

## Gotchas

- Without that device pair, leave iCloud delivery unverified. Don't sign
  a personal account into a simulator. [Profile transfer tests](../../Tests/CoreModelsTests/ProfileSettingsTransferTests.swift)
  check what transfers and what stays local without an iCloud sign-in.
- A restored profile isn't an unlocked session. A server name can arrive
  before its sign-in. Check that the intended profile can open a library.
- Some settings are shared on one device, such as **Prefer lossless audio**.
  Others, like display size, are personal but stay on that device. See the
  [transferable profile settings](../../Sources/CoreModels/ProfileSettingsSnapshot.swift).
- Each device can opt out of syncing [automatic channel schedules](live-tv.md#plozz-channels)
  without turning off iCloud Sync.
- If either direction requires **Sync Now**, automatic sync failed.
- **Reload From iCloud** reads the cloud copy. **Reset Sync** replaces it
  from this device. Don't use Reset to check whether ordinary sync works.
