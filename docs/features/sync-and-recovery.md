# Sync & Recovery

Most personal settings follow your [Plozz profile](profiles.md) when
iCloud Sync is on. For example, you can use the same subtitle color on
your TV and phone but choose a different card size on each.

## Sub-features

- `sync-first-run` Restore an existing setup automatically or start locally with iCloud Sync on by default. Opt out before connecting a source.
- `sync-profiles` Keep profiles, selected sources, [Watchlist](watchlist.md) and personal settings like Home layout, theme and playback preferences in sync.
- `sync-delivery` See an edit or undo on another open device and catch up after being offline.
- `sync-navigation` Sync [app navigation](navigation.md#app-navigation) within each device family: Apple TV, iPhone, iPad or Mac.
- `sync-local` Keep a different display size or season picker for the same profile on different devices.
- `sync-connections` Restore supported sign-ins with permission and reconnect servers that still need a login.
- `sync-setup` Send setup directly to another device without turning on ongoing iCloud Sync.
- `sync-recovery` Check sync status, retry a sync or recover from the cloud copy.

## How to get to it (user POV)

On a fresh installation, Plozz checks for an existing setup in the current
Apple Account before uploading anything. If found, it restores automatically.
With no setup to restore, choose a source. To keep setup local, open
**Setup Options** just below the source list and turn off **iCloud Sync** first.
Plozz remembers that choice on this device. Changing sync later is in
**Settings → Sync & Transfer**. Permission to sync supported sign-ins is separate.

### What follows the profile

| Feature | What to expect on another device |
| --- | --- |
| [Profiles](profiles.md) and sources | The same selected accounts, not an unlocked session or a change to who's watching here. |
| [Home](home.md), [Appearance](appearance.md) and [navigation](navigation.md#app-navigation) | Home rows and watch indicators follow the profile. App shortcuts and the Watchlist name follow the device family. Display Size and Circadian Mode stay local. |
| [Libraries](libraries.md), [Search](search.md) and [Watchlist](watchlist.md) | Check saved library sorts and filters, Discover filters and the Watchlist view separately from the saved titles. Connected lists still need their own permissions. |
| [Playback](video-player.md#versions-and-streaming-quality) and [subtitles](subtitles.md) | Check remembered formats and track choices against the next episode's available files and tracks. Custom subtitle styling follows the profile; the system caption style comes from the device. |
| [Live TV](live-tv.md#tv-sources) | Eligible sources and favorites follow the profile. Each device loads the lineup from the authorized provider. Automatic schedules have a separate switch. |
| [Music](music.md) and [downloads](downloads-and-offline.md) | Player appearance and track details can follow the profile. Downloaded files stay on the device. |
| [Upcoming](upcoming.md#hide-a-title-or-drop-a-show) and [history](watch-history.md) | Dropping a show can sync. Hiding it from Upcoming is local. Check viewing progress with the selected server or tracker, not just iCloud. |

### Transfer and recovery

For a one-time copy, even with different Apple Accounts, choose **Receive Setup**
in **Setup Options** or **Settings → Sync & Transfer**. On the sending device
open **Settings → Sync & Transfer → Send Setup**. Scan the QR code or enter
the pairing code and compare the codes before approving. This works without
waiting for an automatic offer. The copy can include profiles and supported
sign-ins. It keeps a configured receiver's default profile preferences and
doesn't link Apple Accounts or change either device's sync preference.

If a library won’t open, check **Servers to Set Up** and the active
profile’s sources. Pair Silo separately on each device. To compare sync
data before recovery, open **Sync & Transfer → Troubleshooting** as an adult
on Apple TV, iPhone or iPad, or **Sync & Transfer** on Mac.

## Driving it with Plozz

Preconditions: Use two physical devices signed in to the same dedicated
test Apple Account with builds using the same CloudKit environment. Use
a clean test installation for first launch.

On a clean install without cloud data, verify the source list opens without
an iCloud prompt. On TV move down to **Setup Options**, turn sync off, go
back and reopen it. Verify it stays off after setup and relaunch and
**Receive Setup** still works. Contrast with leaving it on: complete setup,
then open a new installation on the same Apple Account. Expect restoration
without choosing a source or pairing devices; locked profiles still need a PIN.
Relaunch with a single restored profile and a working source. Profile
confirmation must not return.

For a one-time transfer, set different themes on two configured default
profiles. Receive the setup with sync off. Check the receiver keeps its
theme and sync stays off. A failed sign-in must not import preferences.

With iCloud Sync on, select the same Plozz profile on both devices and
keep a second profile for comparison.

For each feature, change **one** choice while both apps are open. Check
the result where it's used, then undo it on the receiving device and
check the original. Don't edit another setting to trigger a save. Repeat
with the receiver offline during the edit, then reconnect. Record whether
delivery was automatic, needed a foreground return or required recovery.
Check again after relaunch for stale values.

Set different [display sizes](appearance.md) on the two devices. Change
the first profile's [subtitle color](subtitles.md) on one device. The
subtitle preview on the other device should update automatically. The
second profile's color and both display sizes should stay unchanged.

Restore the original color from the second device and check that it
returns automatically on the first. Restore both display sizes.

On Apple TV, open [Live TV](live-tv.md) with a Plex, Jellyfin or Emby
account that has channels and current listings. Allow sign-in sync. On
iPhone or iPad with the same profile, open Live TV without adding the
server, signing in again or transferring setup. Match the channels and
current listings, then tune one and check for moving video. A server name
alone isn't a pass. A profile without that source must not get its channels.

Favorite a channel on mobile and check the TV guide updates. Undo the
favorite and verify its removal on TV. Check that a deliberately hidden
mobile tab stays hidden and a removed source stays out of the guide.

For navigation, use two devices of the same family and one of another.
Move, rename and hide a shortcut. On Apple TV, also change the navigation
style and leave Settings. Only the matching device and profile should
follow. Reset the order on the second device and check the first keeps
the custom name. Restore the original choices.

## Gotchas

- The initial check reads cloud metadata; turning sync off in Setup Options
  prevents publication, not that initial read. Offline or inconclusive checks
  can lead to local setup. A failed restoration has retry and manual setup paths.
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
