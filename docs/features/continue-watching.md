# Continue Watching

Pick up a movie, show or anime where you left off. A card with no progress
can be the next episode waiting for you, not a lost resume point.

## Sub-features

- `continue-history` See the active viewer's [Watch History](watch-history.md) across enabled libraries, most recent first.
- `continue-trackers` Resume from tracker progress or find the next playable episode across matching libraries.
- `continue-resume` Open details, resume directly or start over.
- `continue-next` Include unstarted Next Up episodes or keep them in a separate row.
- `continue-menu` Go to the movie or show from a card without starting playback.
- `continue-remove` Dismiss a title without marking it watched.
- `continue-drop` [Drop a show](upcoming.md#hide-a-title-or-drop-a-show) from Continue Watching, Next Up and Upcoming, or bring it back.
- `continue-navigation` Keep your place while a long row refreshes.
- `continue-cards` Choose artwork, labels and playback details; move or hide the row.
- `continue-switch` Change titles inside the player without losing the outgoing position.

## How to get to it (user POV)

- **[Home](home.md) → Continue Watching:** Select a card to open details by default.
  An episode opens its series. Choose **Resume** to continue. On Apple TV,
  Play/Pause plays the focused card regardless of the selection setting.
- **Settings → [Customize Home or Edit Home](home.md#edit-home) → Continue Watching:**
  Choose **Play** to skip details. Look for **Center button action** on
  Apple TV, **Tap action** on iPhone and iPad, or **When selecting an item**
  on Mac. Adjust **Include Next Up**, artwork, labels and playback details here.
  **[Appearance](appearance.md) → Cards** shares the label setting.
- **Player → Continue Watching:** Switch to another title without going
  back to Home. The tab needs another eligible title and must be enabled
  in [Player tabs](video-player.md#player-tabs) (on by default).
- The Home hero, widgets, Apple TV Top Shelf and CarPlay can also offer
  titles. **[Library → Recommended](libraries.md#customize-a-library)** has
  its own row controls. Offline Home on Mac uses unfinished downloads.

## Driving it with Plozz

Preconditions: Use a [test viewer](README.md#live-test-setup) with a paused
episode. Note its source, saved time and **Rewind on resume**. Mute playback.

Resume from the Home row. At a saved 5:00, expect the right episode to
start near 4:55 with the default rewind, or 5:00 with rewind off. Watch
the picture and clock advance. Switch to another title in the player,
then reopen the first from Home. Each should keep its own position.
**Start Over** should begin at zero.

For [card menus](../../.github/skills/plozz-verification/continue-watching.md#home-card-menus),
touch and hold, hold Select or right-click. Dismiss and reopen without
starting playback or losing your place. After **Remove from Continue
Watching**, refresh and check the title wasn't marked watched.

For [Include Next Up](../../.github/skills/plozz-verification/continue-watching.md#include-next-up),
use separate Resume and Next Up feeds. Turn it off and back on. The paused
episode stays while an unstarted episode moves between the two enabled
rows. Seeing the switch change alone doesn't prove that.

With tracker-only history, pause a title found in two libraries or on two
servers. Refresh with one source slow. Verified cards can appear early;
an older card shouldn't jump ahead of a newer one still loading.
Check the final order, one card for the shared item, and the
saved position after relaunch. On iPhone, iPad or Apple TV, change the
pause on a visible card from another client and refresh. The progress
bar should move before a slow library finishes loading. Switch profiles
and check the card disappears for a viewer with no history.

With only Trakt connected and a long uncached history, check a recent
pause while older pages are loading. A recent rewatch alone must not
suggest an episode you already finished. Switch viewers before the read
finishes; neither the early card nor the finished row should follow you.

## Gotchas

- With server history, two copies can have different positions. Resume
  should follow the last one played in Plozz even if a closer copy plays.
  Check writes separately on each account with **Sync across servers**
  on and off. [Tracker-only history](watch-history.md) replaces server history.
- If a title sits paused here while another device plays it, leaving the old
  player keeps the newer progress, and Home and an open detail page reload it.
  Resuming or seeking here saves the new
  position as usual.
- **Progress only** hides the time. **Show progress bars** separately
  controls the bar. Hiding the row suspends Next Up merging without
  erasing the choice.
- A short local play can save progress without adding a card. The threshold
  is 5% of runtime, bounded to 5–60 seconds. Server history can include
  shorter plays. Trailers never qualify.
- A failed refresh can keep the same viewer's last row. A successful empty
  response clears it. Plex's combined feed may still suggest episodes with
  merging off. A scheduled Remux preview isn't a playable early copy.
- Plex, Emby and Silo support dismissal. Jellyfin can clear progress but
  can't dismiss Next Up, so Plozz hides that episode locally for this
  profile and server user. Jellyfin itself may still suggest it.
- **Drop Show** requires viewing progress and applies to the whole series.
  A Next Up suggestion alone isn't proof you've started watching.
  Find it in Search or a library and choose **Undrop Show** to follow it again.
