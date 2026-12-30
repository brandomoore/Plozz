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
- `downloads-lan` Watch from a local Plex server during an internet outage.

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

The [Requests pane](seerr-requests.md#requests-and-downloads) looks similar,
but it asks for missing content on the server instead of saving a local copy.

### Manage downloads

- Use a download's menu to pause, resume, retry or remove it. Open a show
  and choose **Edit** to remove selected episodes across seasons.
- Use **Pause All** or **Resume All** for the whole queue.
- On iPhone and iPad, **Cancel** in a download Live Activity pauses
  transfers. To remove this profile’s saved videos, open **Download
  Settings → Storage → Delete All Downloads**.
- Open the gear in **Downloads** or go to **Settings → Downloads** for
  **Ask Each Time**, default quality, network and speed limits, and
  notifications. A completion notification opens the download, not the player.

### Offline Mode

Turn on **Offline Mode** in **Settings → Downloads**. On iPhone and iPad
you can also use the profile picker's **More** menu. Home, libraries and
search now use only completed copies available to the current profile and
server user. Transfers and sync pause. Plozz won't stream a missing episode.

Turn off **Offline Mode** when you're back online. On iPhone and iPad,
tap the **Offline Mode** notice and confirm **Turn Off**. On Mac, choose
**Go Online**. Plozz sends pending [watch history](watch-history.md)
updates to the eligible servers and trackers automatically.

### Plex without internet

If your internet goes down but your Plex server is still reachable on the
home network, **leave Offline Mode off**. Open the saved server's library
as usual. Plozz can try its saved local address without contacting plex.tv.
Offline Mode would limit you to downloads, even with the server nearby.

On Apple TV, iPhone and iPad, a [Plex Home](profiles.md#import-plex-home-profiles)
viewer previously verified on that device can use saved access during an
outage. Their PIN still applies. First-time sign-in and switching Plex Home
users on Mac require Plex's online service.

## Driving it with Plozz

Preconditions: Use a muted [test profile](README.md#live-test-setup) with
server history enabled and two episodes that aren't downloaded yet.

1. Download just the first episode. Wait for completion, enable Offline
   Mode and reopen the show. Only the saved episode should be playable.
2. Play it, seek to a recognizable scene partway through and exit. Reopen
   it offline and check that playback resumes near that scene, allowing
   for [resume rewind](continue-watching.md).
3. Exit playback and go online. Check the viewer's progress on the server,
   not just in Plozz. Remove the download and confirm the server copy remains.

**Local Plex:** On an isolated test network, keep the server reachable
but disconnect internet access. With Offline Mode off, play a title you
haven't downloaded. Repeat after relaunching Plozz with the same viewer.
Check that playback advances after seeking and that Plex reports a local
stream. A cached poster or a video already playing doesn't prove this works.

The [restart check](../../Sources/MediaDownloads/README.md#restart-and-offline-playback-validation)
covers saved audio, subtitles and playback after relaunch.

## Gotchas

- Losing internet doesn't turn on Offline Mode. Dismissing the Offline
  Mode notice doesn't turn it off.
- Network shares offer **Original** only. For all embedded audio tracks
  on Jellyfin, choose **Original** too.
- A video can finish before its subtitles. Use **Retry Subtitles** or
  **Update Subtitles** while online without downloading the video again.
- With tracker-only history, resume uses the viewer's tracker progress
  instead of falling back to the local position.
