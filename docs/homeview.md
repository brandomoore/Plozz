# Apple HomeView

Apple HomeView uses the iPhone app's [CarPlay Audio scene](https://developer.apple.com/documentation/carplay/audio),
not a separate target. Signed builds need CarPlay Audio on the iOS App ID and in
its provisioning profile. Side-by-side builds with another bundle ID don't get it.

The app declares `LongFormVideo` as its AirPlay route-sharing policy at launch,
and HomeView movies select it again when they activate the audio session, so video
can route before playback starts and after music. On iOS 26.4 and later, rows ask
for video presentation; the system decides whether to show a picture.

Jellyfin and Emby use the original file. Matroska, or an HEVC tag that needs
repair, gets a remux that copies both video and audio. An offer that re-encodes
isn't used for repair.

## What to check

- A cold connection, and a switch to a locked profile while browsing.
- A session without video support still shows the library.
- An actual picture on HomeView. A visible library doesn't prove one.
- A compatible MP4 still plays directly.
- After switching profiles, Live TV shows the new profile's channels without
  waiting for program titles, and none from the old profile.
- A channel tunes while the phone's guide preview is playing. Tuner limits apply.
- A cold launch into an IPTV profile loads the lineup once storage unlocks. An
  interrupted request isn't proof of an empty source.
