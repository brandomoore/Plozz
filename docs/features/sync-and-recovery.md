# Sync & Recovery

Most personal settings follow your [Plozz profile](profiles.md) when
iCloud Sync is on. For example, you can use the same subtitle color on
your TV and phone but choose a different card size on each.

## Sub-features

- `sync-profiles` Keep profiles, selected sources, [Watchlist](watchlist.md) and personal settings like Home layout, theme and playback preferences in sync.
- `sync-navigation` Sync [app navigation](navigation.md#app-navigation) within each device family: Apple TV, iPhone, iPad or Mac.
- `sync-local` Keep a different display size or season picker for the same profile on different devices.
- `sync-connections` Restore supported sign-ins with permission and reconnect servers that still need a login.
- `sync-setup` Send setup directly to another device without turning on ongoing iCloud Sync.
- `sync-recovery` Check sync status, retry a sync or recover from the cloud copy.

## How to get to it (user POV)

Turn on **Settings → iCloud Sync** on each device using the same iCloud
account. For a one-time transfer, use **Set Up Another Device** on that
page (**Device Setup** on Mac). On the receiving device, open the setup
invitation and compare the codes before approving the transfer.

If a library won’t open, check **Servers to Set Up** and the active
profile’s sources. Pair Silo separately on each device. To compare sync
data before recovery, open **iCloud Sync → Troubleshooting** as an adult
on Apple TV, iPhone or iPad, or **iCloud Sync** on Mac.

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

For navigation, use two devices of the same family and one of another.
Move, rename and hide a shortcut. On Apple TV, also change the navigation
style and leave Settings. Only the matching device and profile should
follow. Reset the order on the second device and check the first keeps
the custom name. Restore the original choices.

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
  from this device. **Erase Sync Data** removes both cloud and local setup.
  Don’t use either destructive action to check ordinary sync.
