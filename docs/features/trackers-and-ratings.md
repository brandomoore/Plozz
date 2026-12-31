# Trackers & ratings

Connect a service to share what you watch or listen to. You can also
bring watch history into Plozz or give a title your own score.

## Sub-features

- `trackers-connect` Connect, pause or disconnect a service for this [profile](profiles.md).
- `trackers-report` Report playback and completed titles to the services you use.
- `trackers-sync` Bring existing and new watches and supported resume points into selected [network shares](network-shares.md).
- `trackers-rate` Set, change or remove a personal rating on [MDBList](mdblist.md#compare-scores-and-rate-a-title).

## How to get to it (user POV)

Open **Settings → Trackers**, choose a service and follow its sign-in steps.
Connecting starts tracking. Turn off the service’s switch to pause it
without signing out.
On iPhone and iPad, a checkmark means the account is connected, even when paused.

- **Movies and shows:** Trakt, Simkl, WeTrakr, MDBList and PublicMetaDB.
  To resume from tracker progress instead of server progress, see
  [Watch History](watch-history.md).
- **Anime:** AniList and MyAnimeList track progress through your list,
  such as how many episodes you’ve finished.
- **Music:** Last.fm records [listens](music.md) from Apple TV and Mac.

For **2-way sync**, open a connected tracker, choose eligible network
share libraries and confirm **Start sync**. Use **Sync now** to check
for later changes.

## Driving it with Plozz

Preconditions: Use a [test tracker](README.md#live-test-setup) that
reports completed movies and two matched, unwatched movies. Make sure
no server plugin is reporting the same plays.

On iPhone and iPad, return to Trackers after signing in and check the mark
beside the service. With tracker-only history on and a matching paused movie,
return to Home without relaunching. Check its progress in Continue Watching.

Finish one movie muted. Check the title and account on the tracker itself.
Pause tracking, finish the other movie and check that only the first
appears there. The account should still be connected. Restore the setting.

## Gotchas

- **2-way sync** is experimental. It doesn’t copy tracker history into
  Plex, Jellyfin, Emby or Silo. Turning it off doesn’t undo imports.
- Playback reporting, [Watchlist](watchlist.md) sync and personal ratings
  are separate. **Ratings & spoilers** changes which scores you see,
  not what you rated a title.
