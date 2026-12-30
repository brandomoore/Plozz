# Profiles

Your **Plozz profile** brings together your Home screen, preferences,
libraries and the user you watch as on each server. You can use the same
Plozz profile on different devices without sharing every device setting.

## Sub-features

- `profiles-viewer` Create a Plozz profile, choose a name and avatar, and switch viewers without losing your setup.
- `profiles-apple-tv` Share the household's Plozz profiles. Each Apple TV user can remember a different selection from that list.
- `profiles-sources` Choose accounts and libraries for each viewer. One Plozz profile can use a Plex Home user on one server and a Jellyfin or Emby login on another.
- `profiles-access` Lock a profile, set up a Kids profile or protect household changes with a parental PIN.
- `profiles-preferences` Personalize Home, [navigation](navigation.md), [appearance](appearance.md) and playback. [Sync & Recovery](sync-and-recovery.md) explains what follows you to another device.

## How to get to it (user POV)

- **Apple TV:** Switch the Apple TV user in Control Center, then open Plozz.
  At **Who's watching?**, choose a Plozz profile. Use **Settings → Switch
  Profile** to change viewers without switching Apple TV users.
- **iPhone and iPad:** Open **Settings → Profiles** to choose or edit a viewer.
- **Mac:** Use the sidebar profile menu to switch viewers or **Manage Profiles**
  to change account access.
- **Server users:** On Apple TV, iPhone and iPad, open **Settings → Sources**,
  choose the server and check **Watching as**. Choose a Plex Home user for
  that Plex account, or sign in as another user on Jellyfin or Emby.

## Driving it with Plozz

Preconditions: Use two [test profiles](README.md#live-test-setup) with
distinguishable Home layouts and library access. Link one to a protected
Plex Home user. Turn off **Automatically Sign In** for the picker check.

Choose the protected viewer and cancel at **Plex PIN**. Expect the picker,
not that viewer's Home. Select again, complete the required checks and
verify the viewer, server user and available libraries. Switch back and
check that the first viewer's Home returns.

On an Apple TV with two system users, choose a different Plozz profile
under each. Switch back in Control Center and relaunch Plozz. The first
user's last selection should have focus, not the other user's. Confirm
that a locked viewer still requires authorization.

The [remote fixture](../../.github/skills/plozz-verification/tv.md#focushost)
checks the two PIN prompts and cancellation, not a system-user switch.

```bash
tools/xcbuild.sh tvos -scheme PlozzHomeFixtureTests test \
  -only-testing:PlozzHomeRemoteTests/ProfilePINTransitionInteractionTests/testChainedPlexPINRetainsSelectedProfileIdentity
```

## Gotchas

- Remembering a selection isn't permission to open it. **Automatically
  Sign In** can restore a trusted session on this device. A Plozz lock and
  a Plex PIN can both apply.
- Two Plozz profiles using the same server user can share [watch history](watch-history.md).
  Check library access as well as names and avatars. Kids mode doesn't
  replace the server's content restrictions.
- Apple's system picker can cover Plozz at startup. With Home trailer
  autoplay on, check that no trailer lookup starts behind it; silence alone
  isn't proof. After dismissal, check that startup passes the logo and
  the remote moves focus. [Top Shelf](../../Sources/TopShelfKit/README.md#apple-tv-profile-switching)
  can still show the last viewer used in Plozz.
