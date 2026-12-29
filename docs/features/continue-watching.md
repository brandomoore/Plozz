# Continue Watching

**Goal:** Resume movies, shows and anime in one row across libraries,
most recent first, using the active profile's [Watch History](watch-history.md).
A saved position doesn't guarantee a card. Try local progress either side of 5% of
runtime (minimum 5 seconds, maximum 60). A server can include shorter
plays. Trailers don't qualify.

**Route:** Home → Continue Watching → a partially watched title.
**Open detail page** is the default. An episode opens the series. On iPhone and
iPad, check the current resume episode even if the card is stale. **Play**
skips details, as does Apple TV's Play/Pause button. Choose **Resume** if prompted.

**Check:** Find a paused movie, TV episode and anime together in the row.
Confirm the episode and position, resume, advance and exit. Refresh Home and
reopen the same copy. For duplicate copies, check the playback source
and which accounts received progress with cross-server sync off and on.
After playback, that copy determines the merged card in either mode.
Compare a failed refresh with a successful empty feed: only the failure
can reuse that account's previous results in the same session.

**Home context menu:** Every card, including unstarted Next Up episodes, must
open its own menu on the first try. Hold Select on Apple TV, touch and hold
on iPhone or iPad, or right-click on Mac. Once the system recognizes the
gesture, the menu should appear immediately and stay open without flicker.
It must not start playback or open details. Dismiss and reopen on the same
card, then try another.

**Removal:** Where offered, choose **Remove from Continue Watching**.
The card should disappear without moving you to the start of a long row.
Refresh Home and check completion didn't change. Jellyfin clears saved
progress and can hide an episode locally; Emby hides it from Resume.
Check each synced copy and [tracker dismissal](watch-history.md) separately.

**Responsiveness:** With this row first, press Down from the Apple TV hero
as soon as it has focus. Hold Right, reverse to Left, then open the menu
on the card you reached. Expect no stalls, lost input or focus jumps, even
while artwork loads or history refreshes. [Measure cold entry separately
from repeated navigation](../performance-debugging.md#presented-frame-hitch-measurements).

## Continue Watching cards

Settings → Edit Home → Continue Watching. Reorder or hide the row, then
restore it. Hiding it suspends Next Up merging without erasing the choice.

- **Include Next Up** defaults on. With separate Resume and Next Up feeds,
  turn it off and refresh. The paused movie stays; the unstarted episode
  can return to its own configured row. Turn it on to combine them again.
  Plex's combined feed can still contain suggestions with the switch off.
  For Remux, check an episode listed a day early against its scheduled
  premiere. Check both Home and the player's Up Next across midnight:
  a scheduled preview stays out, but a verified early copy can appear.
- **Artwork:** [Artwork + logo](artwork-and-logos.md) overlays the title logo
  on landscape art. **Thumbnail** uses an episode still or movie artwork.
  **Poster** shows the movie or series poster in portrait.
- **Playback details:** **Detailed** overlays play, progress and time.
  **Progress only** uses a bar. To hide both, choose **Progress only** and
  turn off **Show progress bars** in [Card Appearance](card-appearance.md).
  That switch also affects other cards.
- **Labels:** The row and Card Appearance edit the same override. Hide labels,
  switch artwork and confirm labels stay hidden in both settings.

## Other entry points

**Player:** With the optional Continue Watching tab enabled, check that the
current title or series is excluded on that account. Switching titles should
save the outgoing position and resume the chosen one in place. Check the
compact list on portrait iPhone separately from Home card menus.

**Compare:** Library Recommended is library-specific. Mac offline Home
uses unfinished downloads. Where enabled, also check the hero, widgets,
Apple TV Top Shelf and CarPlay. Verify the profile, source and destination
on each surface; don't assume they expose Home's controls.
