# Plozz feature map

Choose a feature to see how to use it. Routes use the default names, not
fixed screen positions. If a shortcut is missing or renamed, see
[Navigation](navigation.md). If the same page looks different, see
[Appearance & Customization](appearance.md).

Features without links don't have their own page yet.

## Connect and personalize

| Feature | What people do |
| --- | --- |
| Setup & sources | Connect servers, music accounts and file shares; choose libraries and manage access |
| [Profiles](profiles.md) | Create, customize, protect and switch viewers; choose accounts and server users |
| Sync & recovery | Restore profiles, preferences and supported connections with iCloud; resolve sign-in gaps |
| Settings | Find controls and manage preferences for the current viewer or household |
| [Navigation](navigation.md) | Switch pages, choose a navigation style and arrange or rename shortcuts |
| [Appearance & Customization](appearance.md) | Choose a theme, adjust card size and tailor individual screens |
| [Card Appearance](card-appearance.md) | Change style, size, focus, labels, watch indicators and progress |
| [Artwork & Logos](artwork-and-logos.md) | Choose image sources, language and fallbacks by view |
| Diagnostics & updates | Check versions, share diagnostics and update direct Mac builds |

## Find and organize

| Feature | What people do |
| --- | --- |
| Home | Browse featured titles and trailers; arrange, filter and customize rows |
| [Continue Watching](continue-watching.md) | Resume across libraries, find the next episode or dismiss a title |
| [Search](search.md) | Find something to watch or listen to across servers, or browse Discover |
| Discover & requests | Explore suggestions, check availability, request missing titles or seasons and track requests |
| Libraries | Browse, sort and filter across sources or within one; open collections, playlists and folders |
| Details & people | Explore seasons, episodes, credits, ratings, guidance, extras, trailers and related titles |
| Upcoming | Find scheduled episodes and distinguish previews from playable copies |
| [Watchlist](watchlist.md) | Save, browse, filter, sort and reconcile titles across lists |
| [Watch History](watch-history.md) | Resume, mark watched or unwatched and choose server or tracker history |
| Trackers & ratings | Connect services, rate titles and choose what to share or import |

## Watch and listen

| Feature | What people do |
| --- | --- |
| Video player | Choose copies, versions and quality; seek, skip, change speed, browse chapters and autoplay episodes |
| Audio & picture | Choose tracks, sync audio, change framing and adjust picture and sound |
| [Subtitles](subtitles.md) | Choose, find, combine, style and synchronize captions |
| [Live TV](live-tv.md) | Set up sources and guides, organize channels, search, watch, use Multiview and schedule library channels |
| Music | Browse artists, albums and playlists; play, queue, shuffle, follow lyrics and identify songs |
| Downloads & offline | Save and manage local copies, play offline and reconcile progress on return |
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

## Live test setup

Use the private test-account registry to select a dedicated profile, media
source and, when needed, a tracker authorized for the intended read or write.
Keep account details, credentials and private results out of Git. If a required
account is missing, report that path as blocked. Never substitute personal
history. See [tracker acceptance](../testing-policy.md#opt-in-tracker-acceptance).
