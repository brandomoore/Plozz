# Continue Watching

Pick up a movie, show or anime where you left off, or start the next
episode, using the active viewer's [Watch History](watch-history.md).

## Sub-features

- `continue-history` See recent activity across enabled libraries, most recent first.
- `continue-next` Combine paused titles and unstarted Next Up episodes or keep them separate.
- `continue-resume` Open details or play directly from the saved position.
- `continue-menu` Open the selected card's context menu on the first hold or right-click.
- `continue-remove` Dismiss a title without marking it watched or losing your place in the row.
- `continue-navigation` Enter immediately and move rapidly through a long row during refresh.
- `continue-cards` Choose artwork, labels and playback details; move or hide the row.
- `continue-switch` Change titles inside the player without losing the outgoing position.

## How to get to it (user POV)

- **Home → Continue Watching**, or the hero when configured. Library →
  **Recommended** has independent row controls and doesn't follow Home's
  Next Up toggle. Mac offline Home uses unfinished downloads.
- Select a card for details by default (series for an episode). Choose **Play**
  to skip details, or press Apple TV Play/Pause. Choose **Resume** if prompted.
- In the player open **Continue Watching** (enabled by default in **Playback →
  Player → Player tabs** on Apple TV). Check the
  portrait iPhone list separately. Widgets, Apple TV Top Shelf and CarPlay
  can also surface titles; check the viewer and destination on each.
- **Settings → Edit Home → Continue Watching** controls the row and selection
  action. [Card Appearance](card-appearance.md) shares the label override.

## Driving it with Plozz

Preconditions: Use the [owned simulator setup](../../.github/skills/plozz-verification/SKILL.md#launch-and-readiness)
for the menu check. For live checks use a dedicated viewer with a paused
movie, TV episode, anime and untouched Next Up card. Record source and position.

```bash
tools/xcbuild.sh ios -scheme PlozziOSInteractionTests test \
  -only-testing:PlozziOSInteractionTests/ContinueWatchingDetailsInteractionTests/testHomeContinueWatchingMenusReopenOnTheSelectedCard
```

- **Menu:** Touch and hold, dismiss, reopen and choose **Go to Show** or
  **Go to Movie**. Expect the right details, never ordinary tap or playback.
  Also hold Select on TV and right-click on Mac. Repeat on clipped cards
  and Next Up during refresh. [Record the gesture](../../.github/skills/plozz-verification/continue-watching.md#home-card-menus):
  once recognized, the menu should appear immediately and stay without flicker.
- **Navigation:** Put the row first. Press Down as soon as the TV hero has
  focus. Hold Right, reverse to Left and open the reached card's menu.
  Check for stalls, lost input and focus jumps. [Measure first entry separately
  from warm repeats](../performance-debugging.md#presented-frame-hitch-measurements).
- **Resume:** Try both selection actions. Check episode and clock, advance,
  exit, refresh and reopen. On mobile check the current resume even from a
  stale card. For duplicate copies verify the playback source controls the
  card with sync on and off; check writes independently on each account.
- **Switch:** In the player verify the current title or series is excluded on
  that account. With no alternatives the tab should disappear. Add an
  unrelated paused movie, switch titles and check both positions.
- **Privacy:** Switch from an eligible iPhone viewer to a PIN-protected one.
  Check the widget drops the previous viewer's titles. Also try offline mode
  and hiding the Home row.
- **Remove:** Choose **Remove from Continue Watching** where offered.
  Neighbours stay in place. Refresh and verify completion didn't change.
  Check each synced copy and [tracker dismissal](watch-history.md) separately.
- **Next Up:** [Toggle Include Next Up](../../.github/skills/plozz-verification/continue-watching.md#include-next-up)
  off and back on (default). With separate feeds the paused movie stays;
  the unstarted episode can return to its own configured row. Hiding the
  row suspends merging without erasing the choice.
- **Cards:** Hide labels and cycle [Artwork + logo](artwork-and-logos.md),
  Thumbnail and Poster. Expect landscape art with logo, a still or movie
  image, then a portrait poster. With spoiler protection, compare a masked
  untouched episode with a paused one's still. Labels stay hidden in both settings.
  Compare **Detailed** (play, time and progress) with **Progress only**.
  To hide both use Progress only and disable **Show progress bars** globally.

## Gotchas

Local resumes normally need 5% of runtime (5–60 seconds). Server membership
can admit shorter plays; trailers never qualify. A failed refresh can reuse
the same viewer's prior feed, not a successful empty one. Plex's combined
feed may still suggest episodes with merging off. Check early-dated Remux
episodes across midnight in Home and player Up Next: a scheduled preview
stays out, but a verified early copy can appear. Jellyfin removal clears
progress and can hide an episode locally; Emby hides it from Resume.
The hosted menu check proves neither first-frame timing nor live writes.
