# Live TV

See what’s on, switch channels or watch several at once. Live TV is
experimental. Bring your own TV source or turn your library into channels.

## Sub-features

- `live-sources` Choose which sources appear in the guide for this profile.
- `live-library` Generate Plozz Channels or build a custom lineup.
- `live-guide` Browse by source or category and search for channels and programs.
- `live-organize` Favorite or hide channels and change their order.
- `live-watch` Watch full screen, rewind within the live buffer or replay a program where available.
- `live-multiview` Watch several channels together, choose which one you hear and save the layout.

## How to get to it (user POV)

### TV sources

Open **Live TV** from [navigation](navigation.md) or choose a channel
from [Home](home.md). Manage sources in **Settings → Live TV**.
Use channels from Plex, Jellyfin or Emby, or add **IPTV** during setup
or in **Settings → Sources → Add Source** for an M3U playlist or Xtream
account. XMLTV supplies guide listings, not playable channels.

With [iCloud Sync](sync-and-recovery.md) on, eligible sources and channel
preferences follow the same profile across device types. Once a Plex,
Jellyfin or Emby sign-in and its Live TV selection arrive, open **Live TV**
to load channels and listings from the server. You don't need to add a
playlist. On iPhone and iPad, the tab appears unless you hid it in
[App navigation](navigation.md#app-navigation).

The server must be reachable and allow that user to watch Live TV.
An expired or unshared sign-in still needs reconnecting. Syncing automatically
generated schedules is a separate choice in **Settings → Sync & Transfer**.

### Plozz Channels

On Apple TV, iPhone and iPad, open **Settings → Live TV → Plozz channels**.
Choose **Auto-create channels from your libraries** for eligible Plex,
Jellyfin, Emby and native Silo libraries in this [profile](profiles.md).
For your own lineup, choose **Manage channels → Create custom channel**.
Turning off automatic channels leaves custom ones in the guide.

### Search the guide

On Apple TV, iPhone and iPad, use **Search** in the guide for channels
and programs across categories. On Mac, use **Find a channel**. This is
separate from the main [Search](search.md) page.

### Watch a channel

- **Apple TV:** Move through the guide with the remote. With previews
  enabled, focus a channel to preview it and select it to watch. With
  captions on, the corner preview stays clear. Expand it to see captions
  without having to select the track again.
  While watching, **Back** closes an open card, then the controls, then
  the channel.
- **iPhone and iPad:** Pick a channel to preview it above the guide.
  Choose **Watch channel** to go full screen.
- **Mac:** Select a channel to start it. Browsing alone won’t tune in.
  Press Command-R to refresh channels and listings.

Hold a channel in the guide or right-click on Mac to favorite or hide
it. On Apple TV, iPhone and iPad, open a program’s menu for **Replay**
or **Watch from Start** where available.

While watching, open **Multiview** to add channels. Choose a picture for
audio and use the star to save the combination for later in **Multiviews**.

## Driving it with Plozz

Preconditions: Use a [test source](README.md#live-test-setup) with two
categories and current listings. Mute playback. Without a subscription,
use the [IPTV lab](../live-checks.md#iptv-lab-optional) for channels, listings
and Apple TV guide travel during playback.

On Apple TV, iPhone or iPad, note your category and place in the guide.
Search for a channel in another category and a program from the selected source.
Close search without choosing either. Your category and position should
return. Find the channel again and watch it.

On Mac, search for a channel and select it. On every device, check the
channel name and moving picture, not just the listing.

On Apple TV, iPhone or iPad, pause a channel with rewind, wait a few
minutes, resume and skip forward ten seconds. Playback should stay behind
live. If the stream fails and the player has to reopen it, check that the
same channel resumes at live instead of returning to the guide.

## Gotchas

- Search spans categories, not hidden channels or unauthorized sources.
- Replay needs a compatible [IPTV archive](../live-tv.md#iptv-programme-archives).
  It can reach back before you tuned in, unlike local rewind.
- Multiview needs enough simultaneous streams from your provider.
