# Profiles

Your **Plozz profile** brings together your Home screen, preferences,
libraries and the user you watch as on each server. You can use the same
Plozz profile on different devices without sharing every device setting.

## Sub-features

- `profiles-create` Add a Plozz profile or a Kids profile.
- `profiles-setup` Choose libraries and personalize a new profile, or resume unfinished setup.
- `profiles-plex-home` Import everyone in your Plex Home into the Plozz switcher or connect just one person.
- `profiles-edit` Change a profile's name, avatar or color without switching to it.
- `profiles-switch` Switch profiles to use a different Home screen, library selection and preferences.
- `profiles-startup` Choose whether to return to a profile automatically on this device.
- `profiles-apple-tv` Share the household's Plozz profiles. Each Apple TV user can remember a different selection from that list.
- `profiles-sources` Choose accounts and libraries for each profile. One Plozz profile can use a Plex Home user on one server and a Jellyfin or Emby login on another.
- `profiles-access` Lock a profile or protect household changes with a parental PIN.
- `profiles-preferences` Personalize [Home](home.md), [navigation](navigation.md), [appearance](appearance.md) and playback. [Sync & Recovery](sync-and-recovery.md) explains what follows you to another device.

## How to get to it (user POV)

### Set up a profile

On first launch or when adding a profile, you can choose sources and
[libraries](libraries.md), connect [Seerr](seerr-requests.md) if offered and pick a
[theme](appearance.md). On Apple TV, choose a [navigation style](navigation.md)
after the theme. When adding a profile, you can also protect it with a PIN.

On Apple TV, iPhone and iPad, **Close** pauses new-profile setup. Choose
the same profile on that device to resume at the first unfinished step.

### Switch or edit profiles

On Apple TV, iPhone and iPad, the profile switcher (**Who's watching?**)
lets you choose a profile, edit one or create one with **Add Profile**
or **Add Kids Profile**.

- **Apple TV:** Focus a profile, then press Down to **Edit**. Choose
  **Appearance** to change its name, avatar or color. In **Settings**, use
  **Edit** for the active profile or **Switch Profile** to reopen the switcher.
  Switching the Apple TV user in Control Center is separate.
- **iPhone and iPad:** Touch and hold a profile and choose **Edit Profile**,
  or choose **More (…) → Edit Profiles** and tap a profile. You can also
  manage profiles in **Settings → Profiles**.
- **Mac:** Open the sidebar profile menu to switch profiles, add one or
  choose **Edit Profile** for the active profile. Use **Manage Profiles**
  to change account access.
- **Server users:** On Apple TV, iPhone and iPad, open **Settings → Sources**,
  choose the server and check **Watching as**. Choose a Plex Home user for
  that Plex account, or sign in as another user on Jellyfin or Emby.

On Apple TV, iPhone and iPad, **Settings → Profiles → Automatically
Sign In** controls whether to skip the picker on this device. Mac
remembers the selected profile without that switch.

### Kids and parental controls

Use **Kids Profile** to limit what a viewer can do in Plozz. Choose
their libraries and server user too: Kids mode doesn’t replace the
server’s own content restrictions.

- **Profile Lock** protects one profile. A Plex Home PIN is separate.
- **Parental PIN** protects household changes and leaving a Kids profile
  for an adult profile. On Apple TV, iPhone and iPad, set it in **Settings**
  as an adult. In a protected Kids profile, look under **Parental Controls**
  to manage the profile or its sources.
- **Mac:** Use the sidebar profile menu for **Create PIN** or **Manage Profiles**.

### Import Plex Home profiles

On Apple TV, iPhone or iPad, add a Plex server during setup or in
**Settings → Sources**. If your Plex Home has multiple people, choose
**Connect both profiles** or **Connect all N profiles**, then pick who
to watch as. To connect just one person, use **Choose one profile**.

Each person appears in the switcher as a Plozz profile linked to their
Plex Home user. Plozz reuses matching profiles and creates missing ones.
If several Plozz profiles match, choose which one to link. Importing a
profile doesn't bypass its Plex PIN.

On Mac, add one person at a time under **Manage Profiles → Plex Home →
Add Profile** for the connected server.

## Driving it with Plozz

Preconditions: Use two [test profiles](README.md#live-test-setup) with
different libraries and Home layouts. Turn off **Automatically Sign In**
for the switcher check.

With a Parental PIN set, try switching from Kids to an adult profile.
Cancel at the prompt. The adult’s Home should stay out of view. Try
again and complete the required PINs to reach it.

For Plex Home, start with two Plex users, one PIN-protected. Connect both
on Apple TV, iPhone or iPad and choose the unprotected one. Both should
appear once in the switcher. Check **Watching as** and library access.

Choose the protected profile and cancel at **Plex PIN**. Expect the switcher,
not the protected Home. Select again, complete the required checks and
verify that **Watching as** and the libraries change. Switch back and
check that the first profile's Home returns.

On Apple TV, iPhone or iPad, open the switcher from an active profile.
Rename the other profile, then return to Home. The original profile's
Home should still be active. Reopen the switcher, check that only the
other name changed and restore it.

On an Apple TV with two system users, choose a different Plozz profile
under each. Switch back in Control Center and relaunch Plozz. The first
user's last selection should have focus, not the other user's. Confirm
that a locked profile still requires authorization.

The [remote fixture](../../.github/skills/plozz-verification/tv.md#focushost)
checks the two PIN prompts and cancellation, not a system-user switch.

```bash
tools/xcbuild.sh tvos -scheme PlozzHomeFixtureTests test \
  -only-testing:PlozzHomeRemoteTests/ProfilePINTransitionInteractionTests/testChainedPlexPINRetainsSelectedProfileIdentity
```

## Gotchas

- When parental controls restrict profile management, the switcher hides
  Add and Edit. A locked profile can require a PIN before editing.
- Remembering a selection isn't permission to open a locked profile.
- Two Plozz profiles using the same server user can share [watch history](watch-history.md).
  Check library access as well as names and avatars.
- Apple's system picker can cover Plozz at startup. With Home trailer
  autoplay on, check that no trailer lookup starts behind it; silence alone
  isn't proof. After dismissal, check that startup passes the logo and
  the remote moves focus. [Top Shelf](../../Sources/TopShelfKit/README.md#apple-tv-profile-switching)
  can still show the last profile used in Plozz.
