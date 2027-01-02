# Settings

Find a control by name or browse by topic. Check whether you’re changing
your own [profile](profiles.md), everyone’s settings or just this device.

## Sub-features

- `settings-search` Jump to a control without knowing which page it’s on.
- `settings-language` Choose a language for the app without changing what you hear or read in a video.
- `settings-profile` Personalize Home, navigation, appearance and playback.
- `settings-connections` Manage sources, trackers and Seerr for the current profile.
- `settings-household` Manage profiles, [parental controls](profiles.md#kids-and-parental-controls) and shared preferences.
- `settings-sonos` Choose which speaker indicators appear on this Apple TV.

## How to get to it (user POV)

- **Apple TV:** Choose **Settings** in [navigation](navigation.md). If it’s
  hidden from the Top Bar, use the gear in the profile picker.
- **iPhone and iPad:** Tap your profile picture on Home and choose **Settings**.
- **Mac:** Open **Plozz → Settings**. Press Command-F to search the sidebar.

Use **Search settings** to find an option. Open a result to reveal the
control or see what you need to set up first. Go back to try another result
without typing the search again.

### Sonos

On an adult profile, open **Experimental → Sonos → Speaker** and choose
the soundbar by room. If it isn’t listed, enter its local IPv4 address
under **Connect manually** and choose **Connect**. **Show volume and mute** and
**Show audio format** are independent and off by default. They apply to
adult profiles on this Apple TV only. **Remove speaker** resets both.

### Language

In **Settings → Language**, follow the system or choose a language for
this profile on this device. For dialogue, use **Playback → Preferred
audio language**. Choose a [subtitle language](subtitles.md) separately.

## Driving it with Plozz

Preconditions: Use an adult [test profile](README.md#live-test-setup)
with Discover titles visible in [Search](search.md) before typing.

Search Settings for **Show Discover in Search**. Opening the result
should leave the switch on. Turn it off and reopen Search with an empty
query. Discover should be gone, but typing a library title should still
find it. Turn the switch back on and check that Discover returns.

On Mac, enable skipping, then search for **Anime**. Choose an intro
rule. Its category should expand and reveal the control without editing it.

For **Language**, change the app language. Reopen Settings and check
the translated controls. Audio and subtitle choices should be unchanged.
Restore the previous language.

Open **Speaker** on the same network as a Sonos soundbar. Choose its room
without entering an address. Check that the room appears beside **Speaker**
and both switches are still off. Play a movie.
Changing the volume should show no Plozz indicator. Enable just one
switch and repeat, then try the other. Check [what appears](video-player.md#sonos).
For the [TV settings checks](../../.github/skills/plozz-verification/tv.md#settings),
run `testChoosingNearbySonosRoomDoesNotEnableIndicators` on a fresh simulator
with `TEST_RUNNER_PLOZZ_SONOS_TEST_ROOM` set to the advertised room name.

## Gotchas

- Search doesn’t bypass a PIN, connect an account or enable a feature.
- A setting that affects everyone on one device doesn’t necessarily
  [sync to other devices](sync-and-recovery.md).
