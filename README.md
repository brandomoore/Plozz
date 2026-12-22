<p align="center">
  <a href="https://plozz.app"><picture>
    <source media="(prefers-reduced-motion: reduce)" srcset="docs/assets/readme/hero-still.webp" />
    <img src="docs/assets/readme/hero.webp" width="100%" alt="Plozz — A free, open-source media player for Apple TV, Mac, iPhone and iPad. The Movies library on Mac." />
  </picture></a>
</p>

<p align="center">
  <a href="https://apps.apple.com/app/plozz-player/id6782668147"><img src="docs/assets/readme/app-store.png" alt="View Plozz for Apple TV, iPhone and iPad in the App Store" width="208" /></a>
  <a href="#mac-beta"><img src="docs/assets/readme/mac-beta.png" alt="Download for Mac — beta options" width="216" /></a>
</p>

<p align="center">
  <a href="https://plozz.app">Website</a> &nbsp; · &nbsp;
  <a href="https://docs.plozz.app">Guides</a> &nbsp; · &nbsp;
  <a href="https://plozz.app/discord">Discord</a> &nbsp; · &nbsp;
  <a href="https://github.com/brandomoore/Plozz/releases">Releases</a>
</p>

## Get started

**Apple TV, iPhone and iPad** (OS 18 or later) · [App Store](https://apps.apple.com/app/plozz-player/id6782668147) or [TestFlight](https://testflight.apple.com/join/EKfReNMu)

### Mac beta

macOS 15 or later · [Apple silicon DMG](https://github.com/brandomoore/Plozz/releases/download/release/080.2/Plozz-AppleSilicon.dmg) · [Intel DMG](https://github.com/brandomoore/Plozz/releases/download/release/080.2/Plozz-Intel.dmg) · [TestFlight](https://testflight.apple.com/join/EKfReNMu)

<details>
<summary>Which Mac download should I use?</summary>

Open the Apple menu and choose **About This Mac**. If you see **Chip**, choose Apple silicon or TestFlight. For an Intel **Processor**, choose Intel. [Check the download](https://github.com/brandomoore/Plozz/releases/tag/release/080.2), open the DMG and drag Plozz into Applications.

Both DMGs are signed and notarized. Turn on **iCloud Sync** to restore profiles, settings, Watchlist and supported sign-ins from your other Plozz devices. You may need to reconnect unsynced accounts. Some third-party integrations are unavailable in direct downloads.

**Mac updates:** TestFlight updates copies installed through Apple. Direct downloads check automatically. Enable automatic installation in **Settings → General → Software Updates**, or choose **Plozz → Check for Updates…**. Intel build 80 needs one manual upgrade to get the updater. Switching between Apple and direct downloads does not move local downloads.

</details>

## Connect your library

Connect a media server, network share or IPTV source. **Plozz supplies no movies, music, channels or subscriptions.** Your server’s access rules and any subscriptions it requires still apply.

Availability varies by device and release. Mobile music and Navidrome/Subsonic onboarding are in development and TestFlight builds, not yet in the App Store version.

### Media servers

<p>
  <a href="https://jellyfin.org"><picture><source media="(prefers-color-scheme: light)" srcset="docs/assets/integrations/jellyfin-light.png" /><img src="docs/assets/integrations/jellyfin.png" height="40" alt="Jellyfin" /></picture></a>
  <a href="https://www.plex.tv"><picture><source media="(prefers-color-scheme: light)" srcset="docs/assets/integrations/plex-light.png" /><img src="docs/assets/integrations/plex.png" height="40" alt="Plex" /></picture></a>
  <a href="https://emby.media"><picture><source media="(prefers-color-scheme: light)" srcset="docs/assets/integrations/emby-light.png" /><img src="docs/assets/integrations/emby.png" height="40" alt="Emby" /></picture></a>
  <a href="https://plozz.app/silo/"><picture><source media="(prefers-color-scheme: light)" srcset="docs/assets/integrations/silo-light.png" /><img src="docs/assets/integrations/silo.png" height="40" alt="Silo" /></picture></a>
</p>

Search Jellyfin, Plex, Emby, Silo and network shares together, or browse each
source separately. Continue Watching keeps your place.

Development/TestFlight builds also offer **Navidrome / Subsonic / OpenSubsonic**
for music-only libraries. Protocol compatibility and features vary by server;
see [supported sources](.github/CONTRIBUTING.md#supported-sources) and
[Subsonic limits](Sources/ProviderSubsonic/README.md).

### Network shares

<p>
  <a href="https://plozz.app/network-shares/"><picture><source media="(prefers-color-scheme: light)" srcset="docs/assets/integrations/smb-light.png" /><img src="docs/assets/integrations/smb.png" height="40" alt="SMB" /></picture></a>
  <a href="https://plozz.app/network-shares/"><picture><source media="(prefers-color-scheme: light)" srcset="docs/assets/integrations/webdav-light.png" /><img src="docs/assets/integrations/webdav.png" height="40" alt="WebDAV" /></picture></a>
  <a href="https://plozz.app/network-shares/"><picture><source media="(prefers-color-scheme: light)" srcset="docs/assets/integrations/nfs-light.png" /><img src="docs/assets/integrations/nfs.png" height="40" alt="NFS" /></picture></a>
  <a href="https://plozz.app/network-shares/"><picture><source media="(prefers-color-scheme: light)" srcset="docs/assets/integrations/sftp-light.png" /><img src="docs/assets/integrations/sftp.png" height="40" alt="SFTP" /></picture></a>
  <a href="https://plozz.app/network-shares/"><picture><source media="(prefers-color-scheme: light)" srcset="docs/assets/integrations/ftp-light.png" /><img src="docs/assets/integrations/ftp.png" height="40" alt="FTP" /></picture></a>
</p>

Play directly from your NAS or file server over **SMB, WebDAV, NFS, SFTP or FTP/FTPS**.
Windows shared folders use SMB. If your PC doesn't appear in discovery, enter
its local IP address and use a Windows account that has access to the folder.
Find artwork and details for your movies and shows, use your own artwork and metadata files,
or browse personal videos as folders. No media server required.

See [local artwork and metadata](https://docs.plozz.app/metadata-and-ratings/#use-local-metadata-for-network-shares) for filenames and setup.

### Live TV and IPTV

<p>
  <a href="https://plozz.app/live-tv/"><picture><source media="(prefers-color-scheme: light)" srcset="docs/assets/integrations/m3u-light.png" /><img src="docs/assets/integrations/m3u.png" height="40" alt="M3U playlists" /></picture></a>
  <a href="https://plozz.app/live-tv/"><picture><source media="(prefers-color-scheme: light)" srcset="docs/assets/integrations/xtream-light.png" /><img src="docs/assets/integrations/xtream.png" height="40" alt="Xtream accounts" /></picture></a>
  <a href="https://plozz.app/live-tv/"><picture><source media="(prefers-color-scheme: light)" srcset="docs/assets/integrations/xmltv-light.png" /><img src="docs/assets/integrations/xmltv.png" height="40" alt="XMLTV guides" /></picture></a>
</p>

Bring your M3U playlists, Xtream accounts, or Plex, Jellyfin and Emby channels
you have access to. Browse the guide, search channels, save favorites, watch up to four channels
in **Multiview**, or build scheduled channels from your own library.
Live TV is experimental; Plozz supplies no channels or IPTV subscription.

## Watch, listen and take it with you

<p align="center">
  <picture>
    <source media="(prefers-reduced-motion: reduce)" srcset="docs/assets/readme/tv-home.webp" />
    <img src="docs/assets/readme/tv-playback.gif" width="800" alt="Plozz on Apple TV: Sol Levante on Home, Big Buck Bunny in Continue Watching, and Sprite Fright in the player" />
  </picture>
</p>

On Mac, open local files with **⌘O**, play music from your library, or jump to a
line in synced lyrics. Download movies and shows for offline viewing from supported sources.

<details>
<summary><strong>Explore playback and library features</strong></summary>

| Feature | What you get |
| --- | --- |
| **Music on iOS, iPadOS and tvOS** | Browse albums, artists, songs and playlists from Plex, Jellyfin and Emby, plus Navidrome/Subsonic in development/TestFlight. Use the mini-player, queue, shuffle or repeat, and keep listening in the background. |
| **Video playback** | Pick an audio track, change playback speed and resume where you stopped. Enjoy HDR and surround sound with compatible files and equipment. |
| **Playback shortcuts** | Skip intros and credits yourself or automatically, jump between chapters where available, and choose whether the next episode starts on its own. |
| **Picture in Picture and AirPlay** | Watch while using other apps on iPhone and iPad, or send video to another screen. Availability depends on how the video plays; separately saved subtitles stay in Plozz. |
| **Subtitles** | Show two tracks at once and adjust their font, size, color, background and position. Search during playback using your server or opt in to OpenSubtitles, including for media shares. |
| **Versions and quality** | Switch between files or editions on the same server without leaving the player. Choose streaming quality on iPhone and iPad. |
| **Offline downloads** | Save movies and episodes on iPhone and iPad, choose their quality, and browse saved artwork and details without a connection. |
| **Library details** | Explore cast, ratings, collections, extras and trailers, depending on what your server provides. |
| **[Deep links](docs/feature-home/library-browsing.md#open-a-title-with-a-link)** | Open or play movies, shows, seasons, and episodes by TMDB ID. IMDb title IDs and links to a specific library copy also work. |
| **Watchlists and history** | Keep a watchlist across services, mark episodes or seasons watched, and optionally sync watch history across servers. |

</details>

<details>
<summary><strong>Supported formats, codecs and HDR</strong></summary>

| Type | Formats |
| --- | --- |
| **Video files** | MKV, MP4/M4V, MOV, WebM, AVI, MPEG-TS (TS, M2TS, MTS, M2T), MPEG-PS (MPG, VOB), 3GP/3G2, OGG/OGV, ASF/WMV, FLV, RealMedia (RM/RMVB). Decrypted DVD/Blu-ray ISO images and Blu-ray folders. |
| **Video codecs** | H.264/AVC, H.265/HEVC, AV1, VP9, VP8, MPEG-2, MPEG-4 Part 2 (Xvid/DivX), VC-1, WMV 1–3, MS-MPEG4 v1–3, QuickTime RLE, FLV1 (Sorenson Spark), VP6, RealVideo 1–4, H.263, Theora. |
| **Audio codecs** | AAC, HE-AAC/v2, AC-3 (Dolby Digital), E-AC-3 (Dolby Digital Plus, including JOC), TrueHD, MLP, DTS, DTS-HD MA, FLAC, ALAC, MP3, MP2, PCM/LPCM (including G.711), Opus, Vorbis, WMA (Standard, Pro, Lossless, Voice), Nellymoser, ADPCM-SWF, Speex, RealAudio (Cook, ATRAC3, Sipro, Lossless, 14.4/28.8), AMR-NB/WB. |
| **HDR** | HDR10, HDR10+ and HLG. |
| **Dolby Vision** | Profiles 5, 8.1, 8.4 and AV1 10.1 on compatible devices and displays. AV1 profiles 10.0 and 10.4 also need built-in AV1 support in your device's chip. |

Profile 7 (MEL/FEL) plays as HDR10; profiles 8.2 and AV1 10.2 play as SDR.
Without that chip support, AV1 10.4 plays as HLG instead of Dolby Vision,
and 10.0 won't play correctly.

Your file, device, display and speakers all affect playback. TrueHD and DTS-HD MA
play as regular surround audio, not height channels or bitstream passthrough.
Some formats need more processing power; server conversion can change picture
and sound quality. [Format details and limits](https://plozz.app/formats/).

</details>

<details>
<summary><strong>See Plozz on iPhone and iPad</strong></summary>

<p align="center">
  <img src="docs/assets/app-store/iphone-downloads-72b644fffb.jpg" width="28%" alt="Plozz on iPhone: download movies and episodes to watch offline, from the App Store gallery" />
  &nbsp;&nbsp;
  <img src="docs/assets/app-store/ipad-live-tv-bb4b2090d4.jpg" width="46%" alt="Plozz on iPad: Live TV playback and channel guide, from the App Store gallery" />
</p>

</details>

<p align="center">
  <sub><a href="https://plozz.app/media-credits/">Screenshot media credits</a></sub>
</p>

## Profiles and sync

<p>
  <a href="https://docs.plozz.app/profiles-and-sync/"><picture><source media="(prefers-color-scheme: light)" srcset="docs/assets/integrations/icloud-light.png" /><img src="docs/assets/integrations/icloud.png" height="40" alt="iCloud sync" /></picture></a>
</p>

**iCloud sync across Apple TV, iPhone and iPad** keeps profiles, settings,
server connections, watchlists and supported Live TV settings together. Add
another device with nearby-device setup, a QR code or a pairing code.

Your media files and downloads don't move between devices. You may need to
sign in again, depending on the service; Silo needs approval on each device.
[Sync controls and limits](https://docs.plozz.app/profiles-and-sync/).

## Trackers and requests

<p>
  <a href="https://trakt.tv"><picture><source media="(prefers-color-scheme: light)" srcset="docs/assets/integrations/trakt-light.png" /><img src="docs/assets/integrations/trakt.png" height="40" alt="Trakt" /></picture></a>
  <a href="https://simkl.com"><picture><source media="(prefers-color-scheme: light)" srcset="docs/assets/integrations/simkl-light.png" /><img src="docs/assets/integrations/simkl.png" height="40" alt="Simkl" /></picture></a>
  <a href="https://wetrakr.com"><picture><source media="(prefers-color-scheme: light)" srcset="docs/assets/integrations/wetrakr-light.png" /><img src="docs/assets/integrations/wetrakr.png" height="40" alt="WeTrakr" /></picture></a>
  <a href="https://anilist.co"><picture><source media="(prefers-color-scheme: light)" srcset="docs/assets/integrations/anilist-light.png" /><img src="docs/assets/integrations/anilist.png" height="40" alt="AniList" /></picture></a>
  <a href="https://myanimelist.net"><picture><source media="(prefers-color-scheme: light)" srcset="docs/assets/integrations/myanimelist-light.png" /><img src="docs/assets/integrations/myanimelist.png" height="40" alt="MyAnimeList" /></picture></a>
  <a href="https://www.last.fm"><picture><source media="(prefers-color-scheme: light)" srcset="docs/assets/integrations/lastfm-light.png" /><img src="docs/assets/integrations/lastfm.png" height="40" alt="Last.fm" /></picture></a>
</p>

Connect **Trakt, Simkl, WeTrakr or [MDBList](https://mdblist.com)** for movies and TV, **AniList and
MyAnimeList** for anime, and **Last.fm** to log the music you play.
Tracking and watchlist features vary by service and account. Connect only
the services you want, separately for each profile.

With MDBList connected, choose **Add row → Custom row → MDBList** to use
one of your lists, a liked list or a public list link on Home. Playback
tracking and watchlist sync are separate, optional settings.

<p>
  <a href="https://seerr.dev"><picture><source media="(prefers-color-scheme: light)" srcset="docs/assets/integrations/seerr-light.png" /><img src="docs/assets/integrations/seerr.png" height="40" alt="Seerr" /></picture></a>
</p>

**Request missing movies and shows with Seerr**, including individual seasons,
without leaving Plozz.

## Make it yours

- **Profiles:** give everyone their own library choices, playback preferences
  and subtitle settings. Server accounts still control access and watch history.
- **Viewing controls:** Kids profiles, parental PINs, profile locks and
  spoiler protection.
- **Appearance:** choose light, dark or Pure Black, and make room for more
  posters or bigger artwork. Arrange navigation your way.
- **Circadian mode:** automatically dim and warm Plozz, including video
  playback, from sunset to sunrise or on your own schedule.
- **Apple TV Top Shelf:** Continue Watching and Recently Added on the Home Screen.
- **iPhone and iPad widgets:** Continue Watching shows artwork, episode numbers and time left,
  and follows your Home tap preference. Upcoming uses the Home row’s release dates
  and adds a seven-day calendar in the large and extra-large sizes. Both widgets
  support the tall extra-large layout on iOS 27 and iPadOS 27 where available.
  Its featured artwork expands when there are fewer titles to show. Widgets refresh
  from the active profile in Plozz. The widget picker previews those same titles and
  artwork, even before you add a widget. PIN-protected profiles do not publish personal cards.

## Diagnostics, with your permission

<p>
  <a href="https://sentry.io"><picture><source media="(prefers-color-scheme: light)" srcset="docs/assets/integrations/sentry-light.png" /><img src="docs/assets/integrations/sentry.png" height="40" alt="Sentry diagnostics" /></picture></a>
</p>

**Optional diagnostics powered by Sentry** help us troubleshoot crashes,
freezes and playback problems. Sharing is **off unless you turn it on** in
Help &amp; Diagnostics. Reports can include app, device and filtered technical
details; messages you send are included as written. No advertising or usage analytics.
[Privacy and diagnostic controls](https://plozz.app/privacy/#diagnostics).

## AI Disclaimer: How Plozz is built

My day job is as a full-time designer. Plozz is a side project for me and I've spent hundreds and hundreds of hours designing, developing, and thinking about Plozz. I decide how it looks, behaves, and the scope of the features. I use coding agents powered by large language models (LLMs) to help write and debug the code. Without these AI agents, I couldn’t build a media player anywhere near this scope.

I write most of the app’s English text myself. LLMs translate it for all 38 other localizations, so I can keep them up to date as Plozz changes.

## Help and contribute

[Report a bug or request a feature](https://github.com/brandomoore/Plozz/issues/new/choose) ·
[Build and contribute](.github/CONTRIBUTING.md) ·
[Release notes](https://github.com/brandomoore/Plozz/releases)

If you send diagnostics from **Settings → Help & Diagnostics → Send Diagnostics**,
include the **Report code** in your GitHub or Discord bug report. Keep passwords,
tokens and private server URLs out of public posts.
If Plozz is useful to you, [donations are welcome](https://github.com/sponsors/brandomoore).
It's free either way.

## Contributors

Thank you to the people helping improve Plozz.

<p>
  <a href="https://github.com/tresby"><picture><source media="(prefers-color-scheme: light)" srcset="docs/assets/contributors/profiles/tresby-light.png" /><img src="docs/assets/contributors/profiles/tresby.png" width="148" alt="tresby" /></picture></a>
  <a href="https://github.com/moofone"><picture><source media="(prefers-color-scheme: light)" srcset="docs/assets/contributors/profiles/moofone-light.png" /><img src="docs/assets/contributors/profiles/moofone.png" width="148" alt="moofone" /></picture></a>
  <a href="https://github.com/kristofferR"><picture><source media="(prefers-color-scheme: light)" srcset="docs/assets/contributors/profiles/kristofferR-light.png" /><img src="docs/assets/contributors/profiles/kristofferR.png" width="148" alt="kristofferR" /></picture></a>
  <a href="https://github.com/mossline"><picture><source media="(prefers-color-scheme: light)" srcset="docs/assets/contributors/profiles/mossline-light.png" /><img src="docs/assets/contributors/profiles/mossline.png" width="148" alt="mossline" /></picture></a>
  <a href="https://github.com/MargeyShah"><picture><source media="(prefers-color-scheme: light)" srcset="docs/assets/contributors/profiles/MargeyShah-light.png" /><img src="docs/assets/contributors/profiles/MargeyShah.png" width="148" alt="MargeyShah" /></picture></a>
  <a href="https://github.com/lenisko"><picture><source media="(prefers-color-scheme: light)" srcset="docs/assets/contributors/profiles/lenisko-light.png" /><img src="docs/assets/contributors/profiles/lenisko.png" width="148" alt="lenisko" /></picture></a>
  <a href="https://github.com/Fletcher-Alderton"><picture><source media="(prefers-color-scheme: light)" srcset="docs/assets/contributors/profiles/Fletcher-Alderton-light.png" /><img src="docs/assets/contributors/profiles/Fletcher-Alderton.png" width="148" alt="Fletcher-Alderton" /></picture></a>
  <a href="https://github.com/gbballpack"><picture><source media="(prefers-color-scheme: light)" srcset="docs/assets/contributors/profiles/gbballpack-light.png" /><img src="docs/assets/contributors/profiles/gbballpack.png" width="148" alt="gbballpack" /></picture></a>
  <a href="https://github.com/pkajaba"><picture><source media="(prefers-color-scheme: light)" srcset="docs/assets/contributors/profiles/pkajaba-light.png" /><img src="docs/assets/contributors/profiles/pkajaba.png" width="148" alt="pkajaba" /></picture></a>
  <a href="https://github.com/sumps71"><picture><source media="(prefers-color-scheme: light)" srcset="docs/assets/contributors/profiles/sumps71-light.png" /><img src="docs/assets/contributors/profiles/sumps71.png" width="148" alt="sumps71" /></picture></a>
  <a href="https://github.com/teymourb"><picture><source media="(prefers-color-scheme: light)" srcset="docs/assets/contributors/profiles/teymourb-light.png" /><img src="docs/assets/contributors/profiles/teymourb.png" width="148" alt="teymourb" /></picture></a>
  <a href="https://github.com/tobiasosDev"><picture><source media="(prefers-color-scheme: light)" srcset="docs/assets/contributors/profiles/tobiasosDev-light.png" /><img src="docs/assets/contributors/profiles/tobiasosDev.png" width="148" alt="tobiasosDev" /></picture></a>
</p>

[Contributions and original references](CONTRIBUTORS.md) ·
[Commit contributors](https://github.com/brandomoore/Plozz/graphs/contributors)

## License and credits

[GPL-3.0](LICENSE) with an [App Store Exception](LICENSE-EXCEPTION.md).
© 2026 Brandon Moore. See [NOTICE.md](NOTICE.md) for bundled software notices.

<details>
<summary>Service acknowledgments and media attribution</summary>

Plozz is an unofficial client and is not affiliated with, endorsed, or certified
by any of the services below.

- **AetherEngine** — on-device playback engine by Vincent Herbst,
  LGPL-3.0 with an App Store exception.
  [superuser404notfound/AetherEngine](https://github.com/superuser404notfound/AetherEngine).
  Its bundled FFmpeg is a decode-only, LGPL-3.0 build (see [NOTICE.md](NOTICE.md)).
- **The Movie Database (TMDB)** — some artwork and metadata is provided by the
  TMDB API. This product uses the TMDB API but is not endorsed or certified by
  TMDB. TMDB's marks and logos are trademarks of TMDB.

  <a href="https://www.themoviedb.org"><img src="https://www.themoviedb.org/assets/2/v4/logos/v2/blue_short-8e7b30f73a4020692ccca9c88bafe5dcb6f8a62a4c6bc55cd9ba82bb2cd95f6c.svg" alt="The Movie Database (TMDB)" height="24" /></a>

- **[TheTVDB](https://thetvdb.com)** — some metadata and artwork is provided by
  TheTVDB. Please consider adding missing information or subscribing at
  [thetvdb.com](https://thetvdb.com). This product uses the TheTVDB API but is
  not endorsed or certified by TheTVDB.

  <a href="https://thetvdb.com/subscribe"><img src="https://www.thetvdb.com/images/attribution/logo1.png" alt="TheTVDB" height="24" /></a>

- **OMDb API** — optional IMDb ratings enrichment (requires your own OMDb key).
- **AniList** — keyless community scores for anime titles.
- **Plex, Jellyfin, Emby and Silo** — compatible media servers. Names and logos
  belong to their respective owners.
- **Screenshot artwork** — [creators, licenses and adaptations](https://plozz.app/media-credits/);
  [image provenance](docs/screenshots.md). Demonstration media is not bundled
  with Plozz and is not covered by the app's license.
  The [Mac demo library](docs/assets/readme/poster-credits.json) uses resized posters.
  The Apple TV captures use film frames and high-contrast white title lettering:
  [Sol Levante](https://opencontent.netflix.com/) by Netflix / Production I.G. and
  [Sprite Fright](https://studio.blender.org/films/sprite-fright/) by Blender Studio
  ([CC BY 4.0](https://creativecommons.org/licenses/by/4.0/)), and
  [Big Buck Bunny](https://peach.blender.org/about/) © 2008 Blender Foundation
  ([CC BY 3.0](https://creativecommons.org/licenses/by/3.0/)). The GIF cycles through
  three stills from a local demo library, not a recording of playback speed.
- **Integration badges** — [logo sources and icon licenses](docs/assets/integrations/provenance.json).
  Logos identify compatible services, not sponsorship or endorsement.
  Network and playlist formats use generic storage and TV symbols.

</details>
