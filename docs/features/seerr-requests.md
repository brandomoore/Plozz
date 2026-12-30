# Seerr Requests

Request movies, shows or missing seasons through a connected Seerr account.
You can browse [Discover in Search](search.md) without connecting Seerr.

## Sub-features

- `seerr-connect` Connect Seerr for the active profile and choose request defaults where permitted.
- `seerr-request` Request a missing title or select missing seasons of a show you already watch.
- `seerr-status` Tell what's available, what you can request and what's already been requested.

## How to get to it (user POV)

Connect during [profile setup](profiles.md#set-up-a-profile) when offered,
or later under **Settings → Seerr**. Open a missing title from Search or
Discover and use the request action on its [details](movie-and-show-details.md).
For a playable show, open **Season Requests** beside the playback controls.

## Driving it with Plozz

Preconditions: Use a [test profile](README.md#live-test-setup) allowed to
request a series with one available season and one missing season.

Open **Season Requests**. The available season shouldn't be offered again.
Request the missing season once. Check the account, show and season in
Seerr, then reopen the show in Plozz and check the status. Without a
connection, the viewer shouldn't be able to submit a request.

## Gotchas

- Check the selected Seerr account and permissions before submitting. If
  the result is unclear, check Seerr before trying again.
- **Requested** doesn't mean playable. [Downloads](downloads-and-offline.md) saves a local copy;
  it doesn't send a request to Seerr.
