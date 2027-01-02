# Requests

Ask Seerr or Silo to add a missing movie, show or season to your server.
To save something you already have for offline viewing, use
[Downloads](downloads-and-offline.md) instead.

## Sub-features

- `seerr-connect` Connect Seerr for the active profile and choose request defaults where permitted.
- `request-destination` Use an authorized Silo server without Seerr, or choose where to send requests.
- `seerr-request` Request a missing title or select missing seasons of a show you already watch.
- `seerr-episodes` Check for missing episodes on iPhone, iPad and Mac.
- `seerr-status` Tell what's available, what you can request and what's already been requested.

## How to get to it (user POV)

Connect Seerr during [profile setup](profiles.md#set-up-a-profile) or in
**Settings → Seerr**. When offered, choose **Continue as [name]** to sign
in with your existing Plex or Jellyfin account without re-entering your
password. Emby also offers this during initial setup if you just signed
in with your Emby password.

With several connected accounts, choose a request account or **Ask each
time**. Where permitted, set separate server and quality defaults for
movies and TV.

If your Silo profile allows requests, use **Request** without connecting
Seerr. With multiple destinations, choose a default or **Ask each time**.
Change it in **Settings → Seerr → Requests → Default server**. The choice
applies to this profile on this device.

You can browse [Search and Discover](search.md) without Seerr.
To request a missing title, open its
[details](movie-and-show-details.md) and use the request button.

### Requests and Downloads

On iPhone, iPad and Mac, a show's **Season Requests** and **Downloads**
buttons open separate panes with the same season and episode layout.
A show with every season available has no **Season Requests** button.
On Mac, the status check starts as the page opens. The title, details and
buttons come in together without waiting for it. If the
status arrives late, the request button fades in beside **Downloads**. Plozz remembers the last status
while it stays open. A failed or declined
request shows a warning even when other seasons can still be requested.

- **Requests:** See what's available, missing or already requested.
  Open a season to check for missing episodes. Request that season or
  all eligible missing seasons. Progress here is for the server.
- **Downloads:** Choose available episodes to save on this device.
  Progress here is for your offline copy.

On Apple TV, use the show's request menu to check status or request
missing seasons. There's no offline Downloads pane.

## Driving it with Plozz

Preconditions: Use a [test profile](README.md#live-test-setup) allowed to
request a show with one complete season and one missing season.

Open the show's requests. Only the missing season should be requestable.
On iPhone, iPad and Mac, open **Downloads** for the same show. Only the
available season should be offered for download.

In **Requests**, submit the missing season once. Check the account, show
and season on the chosen server, then reopen the show in Plozz and check the status.
No local download should have started.

## Gotchas

- Check the selected account and permissions before submitting. If the
  result is unclear, check the chosen server before trying again.
- **Requested** doesn't mean playable. A request may still be waiting for
  approval or release.
