# Disc playback

Play a Blu-ray folder or disc image from a [network share](network-shares.md)
without picking through individual video files.

## Sub-features

- `disc-main` Play the main feature from a Blu-ray folder or a DVD or Blu-ray ISO.
- `disc-menu` Navigate a supported Blu-ray menu on Apple TV, iPhone or iPad.
- `disc-videos` Choose another video on the disc without going through its menu.

## How to get to it (user POV)

Open the disc in your library. A recognized Blu-ray folder appears as
one movie, even when the feature spans several clips.

On Apple TV, iPhone and iPad, open **Settings → Playback → Disc playback**
to choose **Play video** or **Open disc menu**. Hold **Play** on the
title’s details to choose the other option just this once.

Use the remote or tap the disc’s own buttons. In the player, **Disc menu**
returns to the menu where supported. In **Disc videos**, use the duration
and chapter count to pick a video. Mac plays video without interactive menus.

## Driving it with Plozz

Preconditions: Use an unencrypted Blu-ray folder with a working HDMV
menu and a recognizable extra. Set **Play video** as the default and mute playback.

On Apple TV, iPhone or iPad, hold **Play**, open the menu and select
the extra. Check that the extra plays, not the main movie. Stop and use
ordinary **Play**. The main feature should start without the menu.

With an SRT beside a matching M2TS file in `BDMV/STREAM`, open **Subtitles**
in **Play video**. Check that the track appears for a playlist containing
that clip, but not for a different video that doesn't use it. A line five
seconds into the second clip should appear five seconds after that clip
starts, not five seconds after the movie starts.

These fixtures check [remote](../../.github/skills/plozz-verification/tv.md#focushost)
and touch input, not a real disc’s contents:

```bash
tools/xcbuild.sh tvos -scheme PlozzHomeFixtureTests test \
  -only-testing:PlozzHomeRemoteTests/DiscMenuInputRemoteTests/testOneSelectActivatesAndDirectionsNeverActivate
tools/xcbuild.sh ios -scheme PlozziOSInteractionTests test \
  -only-testing:PlozziOSInteractionTests/DiscMenuTouchInteractionTests/testArtworkReceivesTapsWithoutToolbarDuplicatesInBothOrientations
```

## Gotchas

- [Blu-ray folders](../playback-engines.md#media-share-blu-ray-folders)
  support HDMV menus. Java-only menus and [ISO images](../playback-engines.md#media-share-disc-images)
  use video playback instead. Plozz doesn’t decrypt discs.
- Videos started through a disc menu don’t update [watch progress](watch-history.md).
  Choose **Play video** to keep your place.
