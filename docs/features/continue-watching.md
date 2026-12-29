# Continue Watching

**Goal:** Resume movies, TV shows and anime from one row across connected
libraries. **Include Next Up** adds suggested episodes, even if not started.
Removing a card from Continue Watching doesn't mark it watched.

The active profile's [Watch History](watch-history.md) settings determine
which progress and watched episodes feed this row.

**Route:** Home → Continue Watching → a partially watched title. **Open details**
is the default card action; for an episode it opens the series with that
episode selected. Choosing **Play** as the card action skips details. On Apple
TV, the remote's Play/Pause button also skips details. Choose **Resume** if prompted.
In the player's Continue Watching panel, choosing another title should save
the current position and resume that title in place.

**Check:** Find a paused movie, TV episode and anime together in the row.
Confirm the episode and position, resume, advance and exit. Refresh Home and
reopen the same copy. Separately choose **Remove from Continue Watching** and
check that completion did not change.

## Continue Watching cards

Settings → Edit Home → Continue Watching. These choices apply to Continue
Watching cards, not every card on Home.

- **Include Next Up:** [Drive the switch](../../.github/skills/plozz-verification/SKILL.md#continue-watching-pilot).
  Separately, with a paused movie and an unstarted next episode, turn it off
  and refresh Home. The suggestion should disappear, not the paused movie.
  Turn it back on and check both return together.
- **Artwork:** [Artwork + logo](artwork-and-logos.md) overlays the title logo
  on landscape art. **Thumbnail** uses an episode still or movie artwork.
  **Poster** shows the movie or series poster in portrait.
- **Playback details:** **Detailed** overlays play, progress and time.
  **Progress only** uses a bar. To hide both, choose **Progress only** and
  turn off **Show progress bars** in [Card Appearance](card-appearance.md).
  That switch also affects other cards.
- **Labels:** The row and Card Appearance edit the same override. Hide labels,
  switch artwork and confirm labels stay hidden in both settings.

**Compare:** Check the same paused title on Home, in a library and in the
player panel where available. Changing styles should preserve the title,
resume point and tap action. Check that ordinary rows keep their own layout.

**Watch for:** Jellyfin Next Up dismissal can be local. See
[watch actions](../feature-home/refresh-and-watch-state.md#continue-watching-watch-actions).
