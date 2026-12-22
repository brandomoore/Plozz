# FeatureMusic

Music browsing (artists / albums / songs) on **Apple TV, iPhone and iPad**, with
an app-scoped audio player that is **independent** of the full-screen video `PlayerViewModel`,
so audio keeps playing as the user navigates the rest of the app.
The Music tab is integrated into the tvOS shell and, in development/TestFlight
builds only, the iOS/iPadOS shell. App Store builds do not create the mobile
music runtime or probe music libraries.

Siri and Shortcuts use `SpokenMusicCatalog` for songs, albums, artists and
playlists on Mac, Apple TV and music-enabled mobile builds. A saved selection
is looked up again in its original viewer, account and visible library.
Play Next and Add to Queue keep the current song and require the same account.
Playback uses the existing stream resolver, lyrics preferences and play reporting.

`MusicCopy` in CoreModels shares song labels, counts and playback failure text
with native Mac. Mobile and Mac use `MusicTrack.linkedAlbum` and `linkedArtist`
for the song menu. Each link keeps the source account and requires a nonblank
provider ID.

`MusicQueueOrder.step` drives transport and queue previews across platforms.
Previous restarts after three seconds. Repeat One applies to natural ends, not
manual skips. The player prerolls only a known, distinct queue occurrence;
shuffled Repeat All chooses the next pass at the boundary.

The mobile Music landing page puts its large title and the shell's shared circular
profile button in one scrolling header, unless the native vertical toolbar
pins the profile to the rail. The header remains available during
loading, empty, and failed states. Pushed music pages retain their own native
navigation and actions.
Header insets, action sizing and spacing come from
[the shared mobile header](../CoreUI/README.md), with no Music-specific top offset.
The mobile landing page and browse grids use the shared `AppBackground` inside
their navigation stack, following the app theme and Gradient Backgrounds setting.
Artwork-led detail pages and the player keep their separate backgrounds.
Mobile browsing rails reuse Home's section headings, adaptive page insets,
section spacing and scroll clearance. Album, playlist and recent-track captions
use the shared poster typography; artist labels use the same title metrics while
retaining their circular artwork.

Browse grids request the next page within one viewport of the end, including
when TV focus cannot reach the footer. Each source advances only after a
successful page. A failed source can be retried without losing loaded cards
or blocking other sources. Single-library artist grids keep the server's order.

On Apple TV, the Music landing page keeps the root sidebar inset during pushes
and returns so visible covers keep their size while the rail hides. Pushed
pages use the full width. Album and playlist pages center the artwork, details, controls
and optional Now Playing card together. The track list starts at the artwork's
top edge under all three navigation styles. Selecting a song opens the shell's
player directly. Back closes it without stopping playback; returning to a
retained Music or Search page must not present it again.

Development/TestFlight source selection also offers **Navidrome (Subsonic)**.
It joins the same music browser and player without adding video destinations.
Plex/Jellyfin/Emby music remains available through their normal account sign-in;
the additional entry is not required to enable it. See
[ProviderSubsonic](../ProviderSubsonic/README.md) for protocol support and limits.

## Responsibility

- **Browse UI** — `MusicTabView` and `MusicScreens` use the shared
  `FeatureMusicCore` landing and browse models. The Mac music library uses
  the same landing loader and Recently Played merge, scoped to its selected
  server and library.
- **Audio engine** — `AudioPlaybackController`:
  - owns a single long-lived `AVQueuePlayer` + manually-managed queue so it
    can resolve each track's stream URL on demand and support shuffle /
    repeat / next / previous; the upcoming track is resolved and
    *pre-enqueued* behind the current one (the "treadmill") so it prerolls
    while the current song plays, and track changes advance the queue
    (`advanceToNextItem()`) onto that already-buffered item rather than
    emptying/replacing the item, so the output route stays alive across songs
    (keeps AirPlay 2 from dropping to silence on skip); route-change /
    interruption observers recover playback if the system parks it after a
    jump the treadmill couldn't preroll;
  - configures `AVAudioSession` `.playback` + `setActive(true)` so audio
    keeps playing across screens / screensaver;
  - publishes `MPNowPlayingInfoCenter` (title / artist / album / artwork
    / duration) and registers `MPRemoteCommandCenter` handlers so Siri
    Remote play/pause/skip and tvOS Control Center work.
- **Mini-player & Now Playing** — `MiniPlayerView` + `NowPlayingView`
  observe the **same** injected `AudioPlaybackController` instance from
  the environment on tvOS. `iOS/` ports the Mozz player presentation onto this
  same engine on iPhone/iPad; it does not introduce another playback engine.
  Track artwork identity includes its source account on both platforms. The mobile
  adaptive palette refreshes when selected artwork arrives or changes, not only
  when the current track changes.
- **Artwork** — `MusicArtworkImage` + `MusicCard` render through
  `CoreUI.FallbackAsyncImage`. Server art is always tried first; if it's
  missing, `MusicArtworkFallback` produces an async closure that asks
  `MetadataKit.ArtworkRouter` for a Deezer / Cover Art Archive image.
  One provider path, one cache.
- **Cold landing.** While there is no usable snapshot, Music reserves the
  profile's visible rails in order, with category pills, square covers, and
  circular artist placeholders. A refresh keeps existing music on screen.

## Invariants

- **Independent of video playback.** `AudioPlaybackController` and
  `FeaturePlayback.PlayerViewModel` are separate lifecycles. They must
  not share state, AVPlayer instances, or audio session ownership in a
  way that causes one to interrupt the other unexpectedly.
- **Single shared controller.** The mini-player and Now Playing screen
  observe the same `AudioPlaybackController` injected at `AppShell`.
- **Server art first.** `MetadataKit` art is a fallback, not the
  default.
- **Capability-based sources.** Browsing detects optional `MusicProvider`
  conformance on the resolved `MediaProvider` for Plex, Jellyfin and Emby, plus
  Navidrome/Subsonic in development/TestFlight. A video, share or IPTV account
  does not automatically provide a music library.
- **Discovery failures are not empty libraries.** Retain cached availability for
  failed active accounts, while immediately applying disabled/removed accounts.
  Retry transient discovery failures twice (2s/8s); foreground activation and
  credential changes trigger a fresh probe. Cancelled/superseded probes cannot
  publish late results.
- **Landing failures are not empty content.** A cold landing retries temporary
  request failures twice (2s/8s), then shows the existing error/retry state.
  Authorization and rate-limit failures are not retried. Successful partial or
  cached content stays usable, with request failures logged. Cancelled or
  superseded loads cannot publish/cache their fetch results; re-entering the
  page starts a fresh load even if an old cancelled request is still unwinding.
  Account, credential, profile and library-scope changes replace the retained
  landing model instead of keeping its original provider context. A successful
  refresh with no results clears retained rows and the matching disk snapshot.
  A failed history read is not confirmation that the library is empty. Disk snapshots
  and prewarming use the same identity, including the Plozz profile, server user,
  Plex Home viewer and visible libraries. Older unscoped snapshots are discarded.
- **Playlist occurrences are distinct.** Preserve authored order and repeated
  songs. `MusicTrack.playlistEntryID` identifies a loaded occurrence for selection
  and shuffle; `id` remains the provider media ID used for playback/reporting.
- **Reporting owns its original sinks.** Capture provider and scrobble callbacks
  before a queue handoff and deliver lifecycle events in order, asynchronously
  from playback. Pending heartbeats coalesce and are discarded on stop; each
  account has an independent reporting lane so an offline server cannot delay a
  healthy one. Last.fm has its own globally ordered lane, independent of provider
  delivery. A delayed stop must never target the incoming provider.
- **Pending selection wins over outgoing completion.** If the old track ends
  while a selected track is resolving or buffering, report the old track's
  completion without advancing away from the requested selection. End events
  must belong to the actual current player item; the newly playing track still
  advances normally after the handoff.
- **Local mobile selections retire the old song immediately.** Stop/report the
  outgoing song before resetting progress, including explicit queue replacements.
  Keep the pending target's scrubber at zero until its item is installed; failed
  resolution and pause/resume must not revive the outgoing item. Local mobile
  output advances immediately without the HomePod prebuffer/debounce/session
  restart. tvOS (including invisible home-theater forwarding) and explicit mobile
  AirPlay retain the buffered route-preserving handoff.
- **Metadata is not playback readiness.** Mobile system artwork loads off the
  transport path. Duration and artwork completions cannot publish across a newer
  selection; cancelled readiness waits exit instead of spinning until timeout.
- **Queue edits preserve the playing occurrence.** `CoreModels.MusicQueueOrder`
  assigns each insertion a distinct identity, even for identical tracks.
  Reordering uses final
  positions relative to Up Next. Clearing history or upcoming tracks also
  updates the unshuffled order, and invalidates only the prepared next item.
- **Mobile authorization is live.** Profile, server-user/credential, offline
  mode and enabled-library changes invalidate the runtime, pending feedback
  writes, navigation and playback. Player feedback is keyed by account and
  provider track ID, never by display title.

## iOS music player

The presentation is ported from `brandomoore/Mozz` revision
`58dab0015d09a4978f2c484e072d1bc0e30f69dc`; see `iOS/Mozz-NOTICE.txt`.
The original morphing island/drawer, artwork transitions, press feedback,
transport glyph motion, scrubbing, queue reordering and immersive lyrics
presentation are retained. The host remains Plozz's native navigation rather
than Mozz's separate split tab bar.
Its light/dark monochrome accent is scoped to the player, including navigation
menus and active controls; the surrounding app keeps its own accent color.
The mobile shell reserves dock clearance only for a visible native bottom tab
bar, measured from its actual placement. iPad top tabs and sidebars leave the
dock near the bottom edge; compact windows with bottom tabs retain clearance.
The bridge observes the native bar's attachment and layout, including detachments
that occur after its child controller's layout callback during window resizing.
Every mobile tab's navigation container reserves the dock's full bottom
obstruction, including its tap area, after subtracting the native safe-area
inset. The reservation follows pushed detail pages as well as root lists and
grids, and disappears when playback stops or the music session is unauthorized.
The overlay stays outside that reservation so its position does not move.
Both docks emphasize play/pause (30-point glyph) over previous/next (22 in the
wide dock, 24 in the compact dock) and shuffle/repeat (18), without changing
control spacing or hit regions.
In regular-width windows the expanded player reserves space for the title,
scrubber and transport, then gives them the same width as the largest square
cover that fits. The group sits between the grabber and the output button,
centered in portrait and slightly above center in landscape. Landscape allows a wider
cover on larger windows. Pausing shrinks only the cover. The native AirPlay
picker fills the output button’s 44-point target in the bottom utility row.
Both dock sizes reuse the expanded player's scaling play/pause transition and
press feedback. Play/pause retains its press scaling and haptics without a
circular background highlight, in both the docks and expanded player.
Play/pause shows a loading indicator only after one uninterrupted second of
buffering. Short waits retain Pause and its normal tap feedback; playback,
pause, or view removal cancels the pending indicator without delaying audio.
Mobile player appearance is configured under Settings → Appearance →
Music player. The default Match App Theme follows both the active palette (including
system/circadian changes) and Gradient Backgrounds: artwork colors when enabled,
or flat Black, Dark or Light when disabled. Artwork, Black, Dark and Light are
independent player-only overrides. The visual cards use the actual platform
background renderer; Match App Theme updates with the app's settings. The legacy
colorful Dark preference retains its stored value and now appears as Artwork.
The collapsed dock always inherits the app's color scheme and native regular
Liquid Glass, matching the tab bar. Player-specific colors apply only to the
expanded backdrop and controls, not the dock's glass or text. Existing reduced
transparency and low-power fallbacks remain unchanged.
Measured artwork positions retain the panel spring when lyrics
or the queue shifts the wide player, rather than snapping after layout. The
existing Reduce Motion path keeps these transitions immediate.

Mobile album, artist and playlist details borrow Mozz's artwork-led presentation:
centered album/playlist covers on compact screens, horizontal heroes on wider screens,
an image-led artist header, and compact divided album tracks. Native Play and
Shuffle actions keep the existing provider/account-scoped playback path.
Playlists retain lazy artwork-and-artist rows, bounded thumbnail prefetch,
playlist-entry selection identity, and a neutral current-track highlight.
`iOS/MobileMusicDetail.swift` caps content width at 1,000 points and stacks the
hero/actions at accessibility text sizes. Page headings scroll with content;
Plozz's native navigation bar and back gesture remain in place.
Compact and wide framed heroes start with the artwork color through the top safe
area; the following content fades into a darker, muted base, including for dark
artwork. Only foreground content clears the native navigation inset, avoiding
a separate dark navigation band.
Framed heroes draw above the following section so artwork shadows can fade into
its background without a hard edge or extra layout spacing.
Native back controls remain, without an additional navigation-bar background or
iOS 26 top-edge scrim over the hero.

The detail backdrop uses the same policy-resolved, cached bitmap as its hero,
with a dark two-tone palette that keeps text legible when Gradient Backgrounds
is enabled. Black mode retains 75% of that background's color contribution using the
shared theme intensity, without dimming the artwork or controls.
Disabling gradients uses the flat app theme
and its foreground contrast, with framed artwork still visible. The player
override never changes these pages. Reduce Motion disables artist overscroll
stretch and the active-track equalizer animation. Video and tvOS details are
unchanged. No artist top-song fetching, downloads, or radio were added.
The presentation host's `--music-detail-fixture` opens the album preview;
`--music-artist`, `--music-light`, `--music-oled`, `--music-no-art`, and
`--music-large-text` exercise its detail variants without a server account.

`MusicPlayerSession` bridges the presentation to Plozz's audio controller,
profile-scoped appearance and shared artwork/lyrics services. Plex exposes
five-star ratings (translated to its ten-point API scale); Jellyfin/Emby expose
favorites. Writes are serialized per account-qualified track and failed
optimistic changes roll back. Unsupported feedback controls are omitted.
Album/artist actions retain their originating account when opening the Music
stack. Mozz downloads, radio, library synchronization and account storage are
not imported.

Player covers, queue rows and the bounded nearby-cover prefetch resolve through
`MusicArtworkFallback` and the shared first-paint policy before exposing a URL.
They do not briefly show the raw library cover while an online preference resolves.
The adapter retains that selection for an account-qualified track and artwork
policy; policy/profile changes invalidate it, and late results cannot restore a
previous scope. Music playback and the existing player motion remain independent
of artwork readiness.

Mobile browsing reuses the tvOS view models and provider aggregation with
touch-sized cards and vertically scrolling detail pages. The landing page uses
20-point content margins, Dynamic Type section headings, and one horizontally
scrolling row of compact native Liquid Glass category pills on iOS 26+.
Older systems and reduced-transparency/panel-glass settings retain the native
bordered fallback. Glass appearance follows the system preference without a
custom material, fill, or border. The pills use the theme's neutral
foreground (white in dark themes), not the app accent; they still open their
existing grids rather than behaving as selection filters. Rail headings and
first/last artwork align with those margins; tvOS keeps its title-safe insets
and focus clearance. Category grids share the mobile content margin.
`--music-landing-fixture` previews this layout in the presentation host, including
the `--music-light`, `--music-oled`, and `--music-large-text` variants.
Reduced-motion and
reduced-transparency preferences remain effective. The port's source copy is
not yet part of the reviewed translation pipeline.

`MusicPlayerPresentationTests` covers feedback rollback and delayed authorization,
mobile navigation gating, player accent isolation, and mounted expand/collapse/skip presentation. For a
local visual check, launch `PlozziOSPresentationHost` with
`--music-player-fixture` (add `--music-expanded` to start expanded). Add
`--music-light` or `--music-oled` to inspect those player appearances. The fixture
uses generated silent audio and navigable track labels without connecting to a media server.

## Where to look first

- `AudioPlaybackController.swift` — the queue / session / remote-command
  / Now-Playing wiring.
- `MusicArtworkFallback.swift` — how `MetadataKit` art is plugged in.
- [MusicViewModels.swift](../FeatureMusicCore/MusicViewModels.swift) — screen state coordination.

## AirPlay 2 / HomePod audio-drop recovery

Seeks, skips, and network blips could silently drop audio on a HomePod over
AirPlay 2. The root cause (progressive-download `AVPlayer` items forcing an
AirPlay stream renegotiation) and every mechanism that fixed it — the
deactivate→reactivate session cycle, gapless-vs-reactivate gating, the `.failed`
retry, and the self-heal watchdog — are documented in
[`docs/airplay-audio-recovery.md`](../../docs/airplay-audio-recovery.md). Read it
before touching the transition/seek/recovery paths in `AudioPlaybackController`.

## FLAC and spatial music

Plex, Jellyfin/Emby and Navidrome/Subsonic can deliver original stereo,
high-resolution and multichannel FLAC, and native E-AC-3 (including JOC) in
MP4/M4A or elementary EC3/EAC3 files. The server must index them as songs.
Plex uses the authenticated part; Jellyfin/Emby negotiate Universal Audio with
the existing bitrate limit; Subsonic requests the original with `format=raw`.
Unsupported carriers such as TrueHD or Matroska use the existing server
fallback where available. AAC/MP3 conversions do not carry JOC. Silo, shares
and IPTV do not implement `MusicProvider`.

`AudioPlaybackController` declares multichannel content on the long-form
playback session. The same `AVQueuePlayer` handles preroll, seeking, background
playback and AirPlay recovery. It leaves layout, resampling, spatial rendering
and head tracking to the system and the listener's settings. A stereo route is
not a reason to request a lossy server conversion. The quality display describes
delivery, not bit-perfect output: provider predictions are refined from the
playing track when available. The Now Playing badge below the scrubber uses
only the detected stream: Atmos requires an explicit Atmos layout on E-AC-3;
ordinary E-AC-3 shows its codec instead. FLAC, ALAC and linear PCM show
Lossless. AAC, MP3, AC-3 and Opus show their codec, including after a server
fallback. The badge clears on track changes. On Apple TV, track details
separately show technical metadata when enabled.

Protocol references: [Amperfy's original vs. MP3 requests](https://github.com/BLeeEZ/amperfy/blob/dd74c681e812caa73802b6092f4b786b1bb38b3c/AmperfyKit/Api/Subsonic/SubsonicServerApi.swift#L357-L380),
[Jellyfin Web's native audio profiles](https://github.com/jellyfin/jellyfin-web/blob/23b757caa784e28d195e3bed3e48c40e6075ee72/src/scripts/browserDeviceProfile.js#L812-L860)
and [Media3's distinction between EC-3 and JOC](https://github.com/androidx/media/blob/8c6678b657ede1e7883fc164ef73ed483c7796c3/libraries/extractor/src/main/java/androidx/media3/extractor/Ac3Util.java#L253-L258).
No decoder code is imported. See Apple's [multichannel session declaration](https://developer.apple.com/documentation/avfaudio/avaudiosession/setsupportsmultichannelcontent(_:))
and [player item spatialization](https://developer.apple.com/documentation/avfoundation/avplayeritem/allowedaudiospatializationformats).

`FLACMusicPlaybackHostedTests` runs in `PlozzFocusTests` and
`PlozziOSPresentationTests`. It mutes the player before starting, reads decoded
PCM from each FLAC channel and checks real clock progress, HTTP byte ranges,
pause/resume, seeking, manual changes and natural advancement. A passthrough
export of only the existing `live-boost-joc` fixture's audio track exercises
extensionless HTTP playback and checks the player's spatial format list before
advancing to an AAC fallback. These checks do not establish physical-device
or AirPlay output fidelity. For a hardware check, play an album with stereo
and 5.1 FLAC followed by a known JOC song, skip and seek, then change from
speakers to AirPlay and back. Check route output independently of the badge.

The shared FLAC tones and silent 5.1 E-AC-3 control contain no music or
third-party recordings. Regenerate them with:

```sh
ffmpeg -f lavfi -i 'anullsrc=r=48000:cl=5.1' -t 2 -c:a eac3 -b:a 96k -f mp4 Tests/SubtitlePresentationSupport/Fixtures/music-eac3-51.m4a
ffmpeg -f lavfi -i 'sine=frequency=440:sample_rate=44100:duration=8' -ac 2 -c:a flac -sample_fmt s16 -map_metadata -1 Tests/SubtitlePresentationSupport/Fixtures/music-flac-16-44100.flac
ffmpeg -f lavfi -i 'sine=frequency=660:sample_rate=96000:duration=8' -ac 2 -c:a flac -sample_fmt s32 -bits_per_raw_sample 24 -map_metadata -1 Tests/SubtitlePresentationSupport/Fixtures/music-flac-24-96000.flac
ffmpeg -f lavfi -i 'aevalsrc=0.03125*sin(2*PI*100*t)|0.03125*sin(2*PI*120*t)|0.03125*sin(2*PI*125*t)|0.03125*sin(2*PI*50*t)|0.03125*sin(2*PI*150*t)|0.03125*sin(2*PI*160*t):s=96000:d=8:c=5.1' -af 'volume=enable=gt(t\,0.1):volume=0' -c:a flac -sample_fmt s32 -bits_per_raw_sample 24 -map_metadata -1 Tests/SubtitlePresentationSupport/Fixtures/music-flac-51-24-96000.flac
```
