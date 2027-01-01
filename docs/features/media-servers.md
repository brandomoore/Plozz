# Media servers

Connect one or more servers to a [Plozz profile](profiles.md). You can
browse each library separately or search them together.

## Sub-features

- `servers-connect` Find a server and sign in with the account you want to watch as.
- `servers-libraries` Choose which libraries this profile can use on each server.
- `servers-manage` Rename a source, switch server users or remove access for one profile.
- `servers-reconnect` Sign back in to an existing source without setting it up from scratch.

## How to get to it (user POV)

Choose a source during [setup](profiles.md#set-up-a-profile) or open
**Settings → Sources → Add Source**.

- **Plex:** Approve the link, select the servers to add and choose who’s
  watching. You can also [import Plex Home profiles](profiles.md#import-plex-home-profiles).
- **Jellyfin:** Choose a nearby server or enter its address. Approve the
  code with **Quick Connect** in Jellyfin or use your username and password.
- **Emby:** Sign in directly on a nearby server or one you enter, or use
  **Emby Connect** to pick a linked server.
- **Silo:** Approve the device code in Silo and select a Silo profile.

In **Settings → Sources**, open a source to rename it or change the
included [libraries](libraries.md). On Apple TV, iPhone and iPad, look
for **Watching as**, connection addresses and **Remove source** for
this profile. On Mac, use **Manage Profiles** for account access.

If offered, use **Sign In Again** with the original account. For a missing
sign-in on another device, see [Sync & Recovery](sync-and-recovery.md).

## Driving it with Plozz

Preconditions: Use a [test account](README.md#live-test-setup) with two
libraries, each with a title you can’t play from any other source.

Include just one library. Its title should play muted, but the other
library’s title shouldn’t be playable. Enable the second library and
play its title from that server. Reopen Sources and check the selected
account and both library choices.

Start playback and check the new session in Plex, Jellyfin or Emby. The
client should distinguish iPhone, iPad, Apple TV and macOS. Plex reports
the model separately. Jellyfin and Emby share one field for the player
name and model. If a custom name isn’t available, expect the model or
device family instead.

## Gotchas

- Signing in to Plex doesn’t select a server. A Silo profile isn’t a new Plozz profile.
- Hiding a [navigation shortcut](navigation.md) doesn’t disable a library.
  A title in Discover alone doesn’t prove you have a playable copy.
