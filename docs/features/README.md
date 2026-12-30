# Plozz feature map

Choose a feature to see how to use it. Routes use the default names, not
fixed screen positions. If a shortcut is missing or renamed, see
[Navigation](navigation.md). If the same page looks different, see
[Appearance](appearance.md).

Features without links don't have their own page yet.

## Set up Plozz

[Set up a profile](profiles.md#set-up-a-profile) to choose your libraries
and theme. On Apple TV you can also choose a navigation style. Already
using Plozz? See [Sync & Recovery](sync-and-recovery.md) to set up another device.

### Set up sources

Connect a source during setup or in **Settings → Sources**, then choose
which libraries each profile can use. [Availability](../../.github/CONTRIBUTING.md#supported-sources)
varies by device and build.

| Feature | What people do |
| --- | --- |
| Media servers | Connect Plex, Jellyfin, Emby or Silo and choose libraries. When adding Plex, [import Plex Home profiles](profiles.md#import-plex-home-profiles) |
| Network shares | Browse files over SMB, WebDAV, NFS, SFTP, FTP or FTPS without a media server |
| [Music servers](music.md#connect-a-music-server) | Connect Navidrome or another Subsonic/OpenSubsonic server, or use a Plex, Jellyfin or Emby music library |
| [TV sources](live-tv.md#tv-sources) | Add M3U playlists, Xtream accounts and XMLTV guides, or watch Plex, Jellyfin or Emby channels |
| [Plozz Channels](live-tv.md#plozz-channels) | Generate a lineup automatically from your libraries or create custom channels |

## Personalize and manage Plozz

| Feature | What people do |
| --- | --- |
| [Profiles](profiles.md) | Create, edit and switch Plozz profiles, link server users and protect access. Each Apple TV user can have a different profile selected |
| [Sync & Recovery](sync-and-recovery.md) | Keep profiles and most personal settings in sync through iCloud, set up another device or reconnect a missing account |
| Settings | Find controls and manage preferences for the current profile or household |
| [Navigation](navigation.md) | Choose a navigation style, arrange or rename shortcuts, preview mobile tabs and customize [tabs inside libraries](navigation.md#library-tabs) |
| [Appearance](appearance.md) | Choose a theme, customize card style, size and progress, adjust Apple TV focus or change labels by screen |
| [Metadata, Artwork & Logos](artwork-and-logos.md) | Choose and reorder metadata providers, use just your library or pick which artwork to prefer in each view |
| Diagnostics & updates | Check the installed version and share diagnostics. Only [direct Mac downloads](../release-versioning.md#direct-mac-downloads) offer automatic updates under **Settings → General → Software Updates** |

## Find and organize

| Feature | What people do |
| --- | --- |
| [Home](home.md) | Arrange rows, mix and filter sources, style each row and choose Classic or Showcase on Apple TV |
| [Continue Watching](continue-watching.md) | Resume across libraries, find the next episode or dismiss a title |
| [Search](search.md) | Find something to watch or listen to across servers, or browse Discover before typing |
| [Libraries](libraries.md) | Browse one library or all together, sort and filter titles, customize recommendations and open collections, playlists or folders |
| [Movie & Show Details](movie-and-show-details.md) | Explore episodes, ratings, guidance, trailers and extras. Discover related titles or open a cast member's page to see their other work |
| [Seerr Requests](seerr-requests.md) | Connect Seerr to request missing movies, shows or seasons and follow their status |
| [Upcoming](upcoming.md) | Check episode and digital movie dates, filter your calendar, hide a title or drop a show |
| [Watchlist](watchlist.md) | Save movies and shows, combine connected lists, browse on Home or sort and filter the full list |
| [Watch History](watch-history.md) | Resume, mark watched or unwatched and choose server or tracker history |
| [MDBList](mdblist.md) | Follow lists on Home, compare more scores on movie and show pages, rate titles or sync your Watchlist |
| Trackers & ratings | Choose what to track, rate or import in **Settings → Trackers**. Video: Trakt, Simkl, WeTrakr, [MDBList](mdblist.md) and PublicMetaDB. Anime: AniList and MyAnimeList. Music: Last.fm |

## Watch and listen

| Feature | What people do |
| --- | --- |
| [Video player](video-player.md) | Play or resume a video, jump to a chapter, look up the cast, switch episodes or choose which player tabs appear |
| [Audio & picture](video-player.md#audio-and-picture) | Switch tracks, sync audio, change zoom or adjust Ambient Mode and Circadian Mode while watching |
| [Subtitles](subtitles.md) | Choose, find, combine, style and synchronize captions |
| [Live TV](live-tv.md) | Organize channels, search the guide, watch a channel or use Multiview |
| [Music](music.md) | Pick something from Music Home or browse by category. Keep listening as you browse or open the full player |
| [Downloads & offline](downloads-and-offline.md) | Watch saved videos on iPhone, iPad or Mac, or use [local Plex without internet](downloads-and-offline.md#plex-without-internet) |
| Other playback routes | Open local files on Mac, use supported external players, AirPlay or Picture in Picture |
| System entry points | Use voice, links, widgets, Top Shelf or CarPlay where available |

## For contributors

Follow [Lauren Tan's approach](https://youtu.be/O_zcc6Xl12g?t=613):
[describe the feature](../../.github/skills/maintain-plozz-verification/SKILL.md)
in the viewer's words and [verify the actual task](../../.github/skills/plozz-verification/SKILL.md).
**Driving it with Plozz** gives you a way to check the behavior, not a
checklist to run for every edit. Pick the path that could break.
For example, to prove Search combines servers, find a title unique to each
and one shared title with both copies. A keyboard check can't prove that.

**Builds and updates:** Keep public versions aligned for shared changes.
For a platform-specific fix, the goal is to ship just that platform. The
[current release tools](../release-versioning.md) pair iOS/iPadOS with tvOS;
Mac TestFlight and direct downloads ship separately. A release on one
platform doesn't prove the fix is available on another.

## Live test setup

Use the private test-account registry to select a dedicated profile, media
source and, when needed, a tracker authorized for the intended read or write.
Keep account details, credentials and private results out of Git. If a required
account is missing, report that path as blocked. Never substitute personal
history. See [tracker acceptance](../testing-policy.md#opt-in-tracker-acceptance).
