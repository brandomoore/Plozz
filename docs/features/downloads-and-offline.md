# Downloads & offline

Save a movie or show on iPhone, iPad or Mac and play it from **Downloads**
without a connection. Turn on **Offline Mode** if you want the rest of
Plozz to show only what's saved on that device.

## Sub-features

- `downloads-save` Save a movie, episode, season or whole show.
- `downloads-select` Choose episodes, file versions and quality.
- `downloads-manage` Track progress, pause, resume, retry or remove downloads.
- `downloads-settings` Set defaults, network limits and notifications.
- `downloads-play` Play a saved copy with its audio and [subtitles](subtitles.md).
- `downloads-offline` Browse and search only downloaded titles.
- `downloads-progress` Resume offline and sync viewing progress when back online.

## How to get to it (user POV)

### Save something to watch

1. Open a [movie or episode](movie-and-show-details.md) and choose
   **Download**. On a show, open **Downloads** to pick episodes, a season
   or the whole series.
2. If prompted, choose the files and quality. Each version takes up space
   separately. **Original** keeps embedded audio and subtitles. Smaller
   copies depend on the server and may have fewer tracks.
3. Open **Downloads** to follow progress and play completed videos.
   Open a show to see saved episodes by season.

### Manage downloads

- Use a download's menu to pause, resume, retry or remove it. Open a show
  and choose **Edit** to remove selected episodes across seasons.
- Use **Pause All** or **Resume All** for the whole queue.
- Open the gear in **Downloads** or go to **Settings → Downloads** for
  **Ask Each Time**, default quality, network and speed limits, and
  notifications. A completion notification opens the download, not the player.

### Watch offline and reconnect

Turn on **Offline Mode** in **Settings → Downloads**. On iPhone and iPad
you can also use the profile picker's **More** menu. Home, libraries and
search now use only completed copies available to the current profile and
server user. Transfers and sync pause. Plozz won't stream a missing episode.

Turn off **Offline Mode** when you're back online. On iPhone and iPad,
tap the **Offline Mode** notice and confirm **Turn Off**. On Mac, choose
**Go Online**. Plozz sends pending [watch history](watch-history.md)
updates to the eligible servers and trackers automatically.

## Driving it with Plozz

Preconditions: Use a muted [test profile](README.md#live-test-setup) with
server history enabled and two episodes that aren't downloaded yet.

1. Download just the first episode. Wait for completion, enable Offline
   Mode and reopen the show. Only the saved episode should be playable.
2. Play it, seek to a recognizable scene partway through and exit. Reopen
   it offline and check that playback resumes near that scene, allowing
   for [resume rewind](continue-watching.md).
3. Exit playback and go online. Check the viewer's progress on the server, not just
   in Plozz. Remove the test download and confirm the server copy remains.

The [restart check](../../Sources/MediaDownloads/README.md#restart-and-offline-playback-validation)
covers saved audio, subtitles and playback after relaunch.

## Gotchas

- Losing internet doesn't turn on Offline Mode. A local server may still
  work. Dismissing the Offline Mode notice doesn't turn the mode off.
- Network shares offer **Original** only. For all embedded audio tracks
  on Jellyfin, choose **Original** too.
- A video can finish before its subtitles. Use **Retry Subtitles** or
  **Update Subtitles** while online without downloading the video again.
- With tracker-only history, resume uses the viewer's tracker progress
  instead of falling back to the local position.
