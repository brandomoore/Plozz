# MediaDownloads

MediaDownloads owns the profile's local files, resumable state and pinned
metadata. DownloadRuntime prepares server transfers on iOS and macOS.

## Downloaded-only browsing

Admit only completed files that still exist for the authorized profile,
account and server user. A legacy snapshot without `sourceUserID` needs
online verification. Never assign it to whoever happens to be signed in.
Recheck authorization and Offline Mode after the lookup.

An empty offline catalogue must not trigger a server fallback. Tracker-only
history must not overwrite pinned progress. Local completion does not prove
that the server received a watch update.

## Download quality and tracks

Original retains the embedded tracks. Network shares are Original-only.
Do not silently substitute an original file for a reduced download.
Keep the saved track plan on retry, including older single-audio requests.

- Plex: request one native download-queue MP4 with
  `DirectPlayStreamSelection=true`. Omit `audioStreamID` for all audio.
  Do not change the user's saved soundtrack selection.
- Emby: package the converted video with separately converted audio tracks.
  Recheck the source fingerprint before combining files across retries.
  Allow space for both inputs and output.
- Jellyfin: its audio-only endpoint can ignore the requested index.
  Reduced HLS may retain only one track. Use Original for all embedded audio.
- Silo: require the native download's track count and language information
  to match the chosen catalogue file.

Mark video complete before saving optional subtitles. Discover tracks for
the downloaded version, not the title's first version. Reduced Jellyfin
and Emby downloads can also save embedded text as sidecars. A failed or
cancelled subtitle update must not hide the video or restart its transfer.

### Restart and offline playback validation

Generate the three files in a fresh directory with `ffmpeg` installed:

```sh
python3 tools/generate-playback-fixture.py --offline-downloads \
  --output .build/offline-fixtures/media.mp4
```

Build `PlozziOSPresentationTests` for an owned iOS simulator. Keep default
simulator signing or `nsurlsessiond` can reject the background session.
Copy the `.xctestrun` manifest beside the original so relative paths work.
Set these `PlozziOSPresentationTests.EnvironmentVariables` in the copy:

- `PLOZZ_OFFLINE_VALIDATION_RUN`: one fresh UUID shared by both phases.
- `PLOZZ_OFFLINE_VALIDATION_FIXTURES`: absolute path to the fixture directory.

Run each selector separately, in order, with `test-without-building`,
the same manifest and simulator, `-parallel-testing-enabled NO` and
distinct result bundles:

```text
PlozziOSPresentationTests/OfflineDownloadPlaybackHostedTests/testPrepareReducedDownloadsForProcessRestart
PlozziOSPresentationTests/OfflineDownloadPlaybackHostedTests/testPlayPersistedDownloadsOfflineAfterProcessRestart
```

The playback phase requires a different host process. This checks disk
persistence, not Keychain entitlements or physical background execution.
