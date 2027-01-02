# Plozz feature map

Start with what you want to do. Some links go straight to a section
of a larger feature. Routes use the default names; [availability](../../.github/CONTRIBUTING.md#supported-sources)
varies by device, profile and build.

## Setup & connections

[Set up a profile](profiles.md#set-up-a-profile) or add a source later
in **Settings → Sources**.

| Feature | What people do |
| --- | --- |
| [Media servers](media-servers.md) | Connect Plex, Jellyfin, Emby or Silo, choose libraries or [import Plex Home profiles](profiles.md#import-plex-home-profiles) |
| [Network shares](network-shares.md) | Browse files over SMB, WebDAV, NFS, SFTP, FTP or FTPS without a media server |
| [Music servers](music.md#connect-a-music-server) | Connect Navidrome or another Subsonic/OpenSubsonic server, or use a Plex, Jellyfin or Emby music library |
| [TV sources](live-tv.md#tv-sources) | Add M3U playlists, Xtream accounts and XMLTV guides, or watch Plex, Jellyfin or Emby channels |
| [Sync & Recovery](sync-and-recovery.md) | Restore with iCloud, opt out in Setup Options, transfer a setup once or recover a missing connection |

## Profiles & personalization

| Feature | What people do |
| --- | --- |
| [Profiles](profiles.md) | Create, edit or switch profiles, choose server users and manage automatic sign-in |
| [Kids & parental controls](profiles.md#kids-and-parental-controls) | Limit access, lock a profile or protect household changes with a PIN |
| [Settings](settings.md) | Find a control or check who a preference affects |
| [Language](settings.md#language) | Change the app language independently of audio and subtitles |
| [Navigation](navigation.md) | Choose a navigation style, arrange or rename shortcuts, preview mobile tabs and customize [tabs inside libraries](navigation.md#library-tabs) |
| [Appearance](appearance.md) | Choose a theme, customize card style, size and progress, adjust Apple TV focus or change labels by screen |
| [Circadian Mode](appearance.md#circadian-mode) | Warm and dim the whole app, including video, on a schedule or all the time |
| [Spoiler protection](appearance.md#spoiler-protection) | Hide revealing thumbnails, descriptions or scores until you’ve watched |
| [Metadata, Artwork & Logos](artwork-and-logos.md) | Choose and reorder metadata providers, use just your library or pick which artwork to prefer in each view |

## Discovery & browsing

| Feature | What people do |
| --- | --- |
| [Home](home.md) | Arrange rows, mix and filter sources, style each row and choose Classic or Showcase on Apple TV |
| [Search](search.md) | Find something to watch or listen to across servers, or browse Discover before typing |
| [Libraries](libraries.md) | Browse one library or all together, sort and filter titles, customize recommendations and open collections, playlists or folders |
| [Movie & Show Details](movie-and-show-details.md) | Explore episodes, ratings, guidance, trailers and extras. Discover related titles or open a cast member's page to see their other work |
| [Requests](seerr-requests.md) | Request missing movies, shows or seasons through Seerr or Silo and follow their status |
| [Upcoming](upcoming.md) | Check episode and digital movie dates, filter your calendar, hide a title or drop a show |

## Watch history, lists & tracking

| Feature | What people do |
| --- | --- |
| [Continue Watching](continue-watching.md) | Resume across libraries, find the next episode or dismiss a title |
| [Watch History](watch-history.md) | Mark titles watched or unwatched and choose server or tracker history |
| [Watchlist](watchlist.md) | Save movies and shows, combine connected lists, browse on Home or sort and filter the full list |
| [Trackers & ratings](trackers-and-ratings.md) | Share watches or listens, sync history to network shares or rate a title |
| [MDBList](mdblist.md) | Follow lists on Home, compare more scores on movie and show pages, rate titles or sync your Watchlist |

## Playback & entertainment

| Feature | What people do |
| --- | --- |
| [Video player](video-player.md) | Play or resume a video, jump to a chapter, look up the cast, switch episodes or choose which player tabs appear |
| [Audio & picture](video-player.md#audio-and-picture) | Switch tracks, sync audio, change zoom or adjust Ambient Mode |
| [Versions & streaming quality](video-player.md#versions-and-streaming-quality) | Choose a file or edition and control how much bandwidth playback uses |
| [Subtitles](subtitles.md) | Choose, find, combine, style and synchronize captions |
| [Trailers & theme music](trailers-and-theme-music.md) | Preview titles while browsing or choose what plays before a movie or episode |
| [Disc playback](disc-playback.md) | Play a Blu-ray folder or disc image, open a supported menu or pick a disc video |
| [Live TV](live-tv.md) | Organize channels, search the guide, watch a channel or use Multiview |
| [Plozz Channels](live-tv.md#plozz-channels) | Generate a lineup automatically from your libraries or create custom channels |
| [Music](music.md) | Pick something from Music Home or browse by category. Keep listening as you browse or open the full player |
| [Downloads & offline](downloads-and-offline.md) | Watch saved videos on iPhone, iPad or Mac, or use [local Plex without internet](downloads-and-offline.md#plex-without-internet) |

## Device integration & support

| Feature | What people do |
| --- | --- |
| [Other playback routes](other-playback-routes.md) | Open local files on Mac, use supported external players, AirPlay or Picture in Picture |
| [System entry points](system-entry-points.md) | Use Siri, Shortcuts, links, widgets, Top Shelf or CarPlay where available |
| [Diagnostics & updates](diagnostics-and-updates.md) | Check the installed build, read release notes, send diagnostics or update a direct Mac download |

## For contributors

For opt-in usage trends, run `python3 tools/insights.py --help` or open
[Community Insights](https://plozz.app/stats/). Missing figures aren’t zero.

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
