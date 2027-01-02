# Upcoming

Find out when the next episode airs or when a movie comes out digitally.
Upcoming is your profile's release calendar, not everything coming to a
library. Select a release to open [details](movie-and-show-details.md).
A date doesn't mean there's a copy you can play.

## Sub-features

- `upcoming-interest` Follow shows you watch, saved titles and your own requests without duplicate releases.
- `upcoming-dates` Check air dates, episode batches and the first digital movie release in your region.
- `upcoming-home` Preview the next release for each title or make separate rows for movies and premieres.
- `upcoming-agenda` Jump to a day, browse nearby dates and return to Today.
- `upcoming-calendar` Compare a week or month and open a day's releases.
- `upcoming-filters` Narrow the calendar by type, reason for inclusion, premieres or watched movies.
- `upcoming-hide` Remove a title from Upcoming or restore hidden titles.
- `upcoming-drop` Stop following a show you've started without deleting its history.
- `upcoming-recovery` Tell a quiet day or filtered list from a source that couldn't refresh.

## How to get to it (user POV)

Open **Upcoming** in [navigation](navigation.md) on Apple TV, iPhone or
iPad. Check **More** or the sidebar if it isn't a visible tab. Without
a video library, saved movie or show, or Seerr connection, the shortcut
can hide automatically. You can explicitly show it in App Navigation.
A week with no releases doesn't hide it.

### Home or the full calendar

On [Home](home.md#see-all-titles-in-a-row), choose **See all** on Apple TV
or the Upcoming heading's chevron on iPhone, iPad or Mac. This opens the
full calendar even from a movies-only row. On Mac, use **View → Upcoming**
from Home or right-click the Home background. If the command is missing,
enable the Upcoming row. An [Upcoming widget](system-entry-points.md)
opens the selected release, not the whole calendar.

Each [Upcoming row](home.md#build-a-custom-row) previews up to 20 distinct
titles. Hiding premieres doesn't promote episode two of a show that hasn't
started. Home skips watched episodes. When a
playable episode is already in the visible [Continue Watching](continue-watching.md)
row, Home leaves that show out of Upcoming until you catch up. A timed
episode leaves the preview at airtime; a date-only episode can stay
through its local air date. The calendar keeps the original dates and
groups episodes from the same season on the same day into one card.

### What gets a date

Open **Filters** to choose **All**, **Shows** or **Movies** and any
combination of these reasons. One matching reason is enough.

| Reason | What qualifies |
| --- | --- |
| Watching | Shows you've started, including caught-up shows, and movies in Continue Watching. Just having an unwatched show in a library isn't enough. |
| Watchlist | Movies and shows on your [Watchlist](watchlist.md), even if you haven't started them. |
| Requested | Your own [Seerr requests](seerr-requests.md), not everyone else's. Seerr is optional. |

**Season premieres only** (**Premieres only** on Mac) keeps series and
season openers **and movies**. Choose **Shows** too for openers alone.
**Hide watched movies** doesn't hide episodes. Calendar filters don't
change your Home rows.

For anime, Upcoming follows dated seasons linked as sequels on AniList.
You can keep following the original show even if the next season has
its own listing. When both listings identify the same broadcast, it
appears once, including episodes released together. Removing it hides
both listings. A side story or film doesn't count as a new season.

Movies appear once, on the first announced digital release in the
device's region. A cinema or disc date isn't a substitute. Without a
region or a matching digital date, a saved movie may have no entry.

### Browse dates

The schedule runs through 90 days ahead. Apple TV starts at Today.
iPhone, iPad and Mac also let you look back 30 days.

- **iPhone and iPad:** In the timeline, use **Calendar** to jump. A roomy
  iPad can show or hide an inline calendar; smaller windows use a popover.
  Scrolling back from later dates stops at Today. Lift, then pull down
  deliberately to see earlier dates. A short pull springs back. Reselect
  the Upcoming tab to return to Today.
- **Apple TV:** Select a date in the month grid to focus its first release
  or the next one available. Up and Down move through releases and update
  the date, even across months. Left returns to the date. If you see a
  week strip instead, page through it or open **Calendar** for a longer jump.
- **Mac:** Use the date picker or **Today**. If the chosen day is empty,
  the timeline goes to the next release date, or the last one available.

### Calendar layouts

On **iPhone and iPad**, use **View** in the toolbar. On **Mac**, use the
picker beside Upcoming. The profile remembers **Timeline** (the default),
**Week** or **Month**. Apple TV always shows the month. Use the arrows or
**Today**. Swipe sideways on mobile to change weeks or months. With the Mac
calendar focused, arrow keys move by a day horizontally or a week vertically.

- **Week** lists days on a compact screen and uses seven columns on
  wider screens. **Month** marks releases with up to five dots per day.
  Choose a date to see every matching release, including known air times,
  or **Nothing airs**. On portrait iPad the list is below the full-width
  month. A wide landscape iPad or Mac puts it beside the month.
- **Apple TV** has no view picker. In the month layout, **Filters** is
  beside the first week heading.

### Hide a title or drop a show

On Home or in the calendar, open a release's menu by holding Select,
touching and holding, or right-clicking. **Remove from Upcoming** hides
all its dates from this profile's calendar and Upcoming rows on this device.
It leaves Watchlist, Continue Watching and tracker history alone. Choose **Undo hide** where
offered, or **Restore hidden titles** in Filters (Mac: in the page header).

**Drop Show** appears when Plozz has viewing progress for the series.
Saving or requesting a show isn't enough. Dropping it also removes it from
Continue Watching, Next Up, the Home hero, widgets and Top Shelf.
The show stays in [Search](search.md), libraries and [Watch History](watch-history.md).
Choose **Undrop Show** there or finish another episode to follow it again.
A later watch reported by the server can also bring it back.
Drop decisions can sync through [iCloud](sync-and-recovery.md) and with
Trakt, Simkl, AniList and MyAnimeList where connected.

## Driving it with Plozz

Preconditions: Use a [test profile](README.md#live-test-setup) with a
scheduled show you're watching and have saved, plus a movie with a known
regional digital date.

- **Find a release:** Open Upcoming from Home. Leave only **Watchlist**
  on, then only **Watching**. The show's release should appear once in
  either case. Open it, go back and check the date. Reset filters.
- **Refresh tracker dates:** Connect Trakt with a long history and a
  caught-up show. Check that Home can show a verified release while older
  pages load, without first reporting an empty calendar. Relaunch with the
  same viewer and check that saved dates stay visible during refresh.
  Disconnect or change viewers; the old dates must not follow you.
- **Compare actions:** On an unstarted saved show, check that the menu
  offers **Remove from Upcoming** but not **Drop Show**. Remove a started
  show from Upcoming. Its dates should disappear from
  Home and the page, but its resume card should stay. Restore hidden
  titles. Now drop the show: the resume card should disappear too.
  Undrop it in the library and confirm its eligible dates return.
- **Change months:** In the Apple TV month grid, move between releases
  on opposite sides of month end. Check the month and selected day in
  both directions, then press Left. Focus should land on that date.
- **Switch views:** On [iPhone and iPad](../../.github/skills/plozz-verification/mobile.md),
  use **View** to switch from Week to Month. Select tomorrow. Its releases
  should replace today's. Rotate iPad and open the same release from
  beside the calendar.

Use the matching command with a simulated schedule. On Apple TV,
[install FocusHost](../../.github/skills/plozz-verification/tv.md#focushost) first.

```bash
tools/xcbuild.sh tvos -scheme PlozzHomeFixtureTests test \
  -only-testing:PlozzHomeRemoteTests/UpcomingNavigationTests/testReleaseFocusPagesTheCalendarAcrossMonthEndAndBack

tools/xcbuild.sh ios -scheme PlozziOSInteractionTests test \
  -only-testing:PlozziOSInteractionTests/TouchFeedbackInteractionTests/testUpcomingWeekAndMonthOpenTheSelectedDaysReleases
```

## Gotchas

- **Nothing airs** can describe one day. For **No matching releases**,
  check filters and hidden titles separately. Restoring hidden titles
  doesn't undrop a show.
- If a source fails, other dates or the same viewer's last results may
  remain. Use **Retry** and compare with a successful empty refresh.
  On iPhone, iPad or Apple TV, refresh tracker history with a populated
  Home row. Dates should stay visible while that viewer's schedule
  updates, but not carry over to a different viewer. If a server denies
  access, its copies disappear. If a tracker denies access, dates based
  only on that history disappear; saved and requested titles can remain.
  On mobile Home, dismissing **No upcoming releases** affects that row's
  message, not the schedule.
- [Search → Discover](search.md) can show upcoming titles you don't
  follow. Seeing a title there doesn't put it on this calendar.
