# Trailers & theme music

Preview a title while browsing, play its theme on the details page or
watch trailers before the main feature. These are independent choices.

## Sub-features

- `trailers-browse` Choose trailer sources and whether previews play automatically on Home.
- `trailers-details` Play a trailer on demand or choose trailers, theme music or still artwork in the background.
- `trailer-volume` Preview and adjust background trailer volume separately from theme music.
- `trailers-before` Choose which trailers or server pre-rolls play before a movie or episode.
- `trailers-skip` Skip one preview or go straight to the title you picked.

## How to get to it (user POV)

Open **Settings → Trailers & theme music**.

- **Home:** Choose trailer sources and whether the featured title plays
  a trailer automatically. You can start it muted.
- **Trailer volume:** Enable autoplay on Home or details to set one level
  for both. Each keeps its own **Start muted** choice.
- **Movie & show details:** Choose **Autoplay on detail pages** (**Detail
  background** on Mac). **Theme music** plays instead of a background
  trailer. To watch a trailer yourself, choose the trailer button on
  [details](movie-and-show-details.md) when available.
- **Trailers before playback:** Choose movies, episodes or both. Pick
  a source and trailer count. Depending on your setup, you can use server
  pre-rolls, your own libraries or Discover, and skip previously seen trailers.
  On Apple TV, iPhone and iPad, **Trailer folder** can use your own clips
  from a [network share](network-shares.md).

During previews, **Next Trailer** advances one clip. **Skip All** starts
your selection. If only one trailer remains, choose **Skip Trailer**.

## Driving it with Plozz

Preconditions: Use a [test profile](README.md#live-test-setup) with a
movie and a known trailer that can play before it. Mute output.

Change **Trailer volume** and play the preview. Check that the theme music
level and both mute choices stay unchanged. Restore the starting volume.

Enable autoplay on Home and details. Choose a movie with a local MKV
trailer on a server or indexed network share. Open details while the
trailer plays. The same scene should continue without restarting. On
Apple TV, swipe up from **Play** to show the full-screen controls. Seek,
then press Back to hide the controls and return to the preview. Check
that it continues from the new position with its original mute setting.

Turn off Home autoplay and enable trailers before movies. Start the movie
from the beginning. Skip the preview and check the selected movie starts
at the beginning, not at the preview’s elapsed time. Stop partway through
and resume. The preview shouldn’t play again.

This mobile check covers choosing trailer libraries and returning to
Settings, not playback:

```bash
tools/xcbuild.sh ios -scheme PlozziOSInteractionTests test \
  -only-testing:PlozziOSInteractionTests/SettingsInteractionTests/testTrailersBeforePlaybackOpensMovieLibrariesAndRetainsSelectionOnBack
```

## Gotchas

- Turning off **Trailer sources** hides trailer buttons and background
  trailers, not theme music. Kids profiles don’t offer pre-show settings.
- Resuming, playing a download or switching titles inside the player
  doesn’t start a new round of previews.
