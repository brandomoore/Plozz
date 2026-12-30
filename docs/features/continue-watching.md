# Continue Watching

Pick up a movie, show or anime where you left off. A card with no progress
can be the next episode waiting for you, not a lost resume point.

## Sub-features

- `continue-history` See the active viewer's [Watch History](watch-history.md) across enabled libraries, most recent first.
- `continue-resume` Open details, resume directly or start over.
- `continue-next` Include unstarted Next Up episodes or keep them in a separate row.
- `continue-menu` Go to the movie or show from a card without starting playback.
- `continue-remove` Dismiss a title without marking it watched.
- `continue-navigation` Keep your place while a long row refreshes.
- `continue-cards` Choose artwork, labels and playback details; move or hide the row.
- `continue-switch` Change titles inside the player without losing the outgoing position.

## How to get to it (user POV)

- **Home → Continue Watching:** Select a card to open details by default.
  An episode opens its series. Choose **Resume** to continue. On Apple TV,
  Play/Pause plays the focused card regardless of the selection setting.
- **Settings → Edit Home → Continue Watching:** Change **When selecting an
  item** to **Play** to skip details. Adjust **Include Next Up**, artwork,
  labels and playback details here. [Card Appearance](card-appearance.md)
  shares the label setting.
- **Player → Continue Watching:** Switch to another title without going
  back to Home. The tab needs another eligible title and must be enabled
  in **Player tabs** (on by default).
- The Home hero, widgets, Apple TV Top Shelf and CarPlay can also offer
  titles. **Library → Recommended** has its own row controls. Offline
  Home on Mac uses unfinished downloads.

## Driving it with Plozz

Preconditions: Use a [test viewer](README.md#live-test-setup) with a paused
movie, a paused episode and an unstarted Next Up episode. Note the source,
episode, saved time and **Rewind on resume**. Mute playback.

- **Resume the right episode.** Try details and direct play. At a saved
  5:00, expect the picture to start near 4:55 with the default rewind,
  or 5:00 with rewind set to zero. Watch the clock advance. Exit, refresh
  and reopen from Home. Check the updated position, not just the button.
  If prompted, **Start Over** should begin at zero.
- **Compare copies.** With server history, give two copies of a movie
  different positions. Home follows the last one played in Plozz. Automatic
  playback can use a closer copy without losing that position. **Sync across
  servers** changes where progress is written. Check each account with sync
  on and off. [Tracker-only history](watch-history.md) replaces server history.
- **Find the next episode.** [Turn Include Next Up off and back on](../../.github/skills/plozz-verification/continue-watching.md#include-next-up).
  With separate feeds, the paused movie stays while the unstarted episode
  moves between the combined and separately enabled rows. Hiding Continue
  Watching suspends merging without erasing the choice.
- **Switch during playback.** The current movie or series is excluded on
  its account. Choose another paused title, then return to the first.
  Each should resume at its own position. Also check the portrait iPhone list.
- **Open the menu.** Touch and hold, hold Select on TV or right-click on Mac.
  Dismiss and reopen. [Check the first gesture](../../.github/skills/plozz-verification/continue-watching.md#home-card-menus)
  on a partially visible card during refresh: no playback, flicker or jump.
  On TV, enter from the hero, hold Right, reverse and open the reached card.
- **Remove from Continue Watching.** Try a paused title and an unstarted
  episode. Neighbours stay in place. Refresh and check neither was marked
  watched. Check [tracker dismissal](watch-history.md) separately.
- **Change the cards.** Hide labels and cycle [Artwork + logo](artwork-and-logos.md),
  Thumbnail and Poster. Compare a spoiler-protected episode with a paused
  one's still. **Progress only** hides the time. Disable **Show progress
  bars** globally to hide the bar too.
- **Change viewers.** Switch to a PIN-protected profile. Check Home and
  the iPhone widget no longer show the previous viewer's titles.

<details>
<summary>Run the platform checks with simulated history</summary>

Use the [platform driver](../../.github/skills/plozz-verification/SKILL.md#choose-drivers).
These checks don't verify writes to a live account.

### iPhone and iPad

On fully visible cards, dismiss and reopen the menu. **Go to Show** and
**Go to Movie** open the corresponding details. This doesn't start video.

```bash
tools/xcbuild.sh ios -scheme PlozziOSInteractionTests test \
  -only-testing:PlozziOSInteractionTests/ContinueWatchingDetailsInteractionTests/testHomeContinueWatchingMenusReopenOnTheSelectedCard
```

### Apple TV

Hold Select on a movie. Back restores focus to that card. Short Select
follows the preference; Play/Pause targets the focused movie, not the hero.
This checks which action fired, not where the video started.

```bash
tools/xcbuild.sh tvos -scheme PlozzHomeFixtureTests test \
  -only-testing:PlozzHomeRemoteTests/ProductionHomeNavigationTests/testContinueWatchingContextMenuAcrossCardAndFocusStyles \
  -only-testing:PlozzHomeRemoteTests/ProductionHomeNavigationTests/testContinueWatchingPlayPauseAlwaysPlaysWhileSelectFollowsPreference
```

### Mac

Click an episode to open its series with the same resume point. Separately,
click **Resume** in the hero: with rewind off, the local copy must show
an advancing picture at the other server's 16-second position, not its
own 24 seconds. In the player, withdrawing one account removes its card;
clicking the remaining one starts video from the right account. Check
right-click separately.

```bash
tools/xcbuild.sh macos -scheme PlozzMac test \
  -only-testing:PlozzMacTests/MacSeriesTests/testContinueWatchingOpensOwningSeriesAcrossLiveThemeChanges \
  -only-testing:PlozzMacTests/MacHeroPlaybackTests/testMergedHomePlaysLocalCopyAtRemoteHistoryPosition \
  -only-testing:PlozzMacTests/MacPlayerShelvesTests/testOpenHistoryTracksProgressiveHomeResultsAndRetiresRevokedCopies
```

</details>

## Gotchas

- A short local play can save progress without adding a card. The threshold
  is 5% of runtime, bounded to 5–60 seconds. Server history can include
  shorter plays. Trailers never qualify.
- A failed refresh can keep the same viewer's last row. A successful empty
  response clears it. Plex's combined feed may still suggest episodes with
  merging off. A scheduled Remux preview isn't a playable early copy.
- Plex, Emby and Silo support dismissal. Jellyfin can clear progress but
  can't dismiss Next Up, so Plozz hides that episode locally for this
  profile and server user. Jellyfin itself may still suggest it.
