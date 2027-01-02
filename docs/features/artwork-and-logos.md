# Metadata, Artwork & Logos

Keep your library's information, fill gaps from online sources or choose
different artwork for different screens. The household chooses which
providers Plozz can use. Each viewer chooses which artwork to see first.

## Sub-features

- `metadata-priority` Use Plozz's recommended order for each kind of information or set one custom priority list.
- `metadata-library` Turn off individual providers or disable them all to use only the metadata in your library.
- `metadata-diagnostics` Check provider health and manage the space used by artwork and lookups.
- `artwork-credits` Find Wikimedia Commons file credits in Settings → Attributions.
- `artwork-source` Prefer library or provider artwork, or let Plozz choose by view.
- `artwork-views` Choose backgrounds, logos, posters and thumbnails for specific screens without changing the rest.
- `plain-text-titles` Show library titles instead of logos without changing artwork sources.
- `personal-video-previews` Turn automatic [network share thumbnails](network-shares.md) on or off.

## How to get to it (user POV)

**Settings → Metadata Providers → Custom:** Put preferred sources first.
Move a provider below **Disabled** to turn it off. **Recommended** uses
Plozz's priorities again without erasing the saved custom list. A source
can only supply what it has: a logo provider won't fill a missing synopsis.

In **Metadata Providers**, you can also verify or replace a personal TMDB
token. Open **Diagnostics** to check providers, change cache limits or
clear cached artwork and lookups. They rebuild as you browse.

**Settings → [Appearance](appearance.md) → Artwork:** Choose a preset or
customize by view. For example, choose the source for **Continue Watching
rows** here and choose **Artwork + logo** in [Continue Watching](continue-watching.md)
to show the logo. The [Watchlist](watchlist.md) page has its own choice;
its Home row uses **Other Home rows**.

Turn on **Replace logos with plain text titles** in **Artwork**. Lettering
embedded in a background image stays visible.

## Driving it with Plozz

Preconditions: Use an isolated household with distinguishable library and
online logos for the same title. Note the current settings.

For a Commons image, check **Attributions** for its file and license.

Switch only the Continue Watching source. Compare the visible logo on Home
and in the player panel; the detail page should keep its own preference.
For an episode, look for the series logo. With the preferred logo missing,
check that the other source fills the gap if enabled.

Turn on plain text titles with a logo already visible. Check that the title
replaces it on Home and details. Turn it off and check the logo returns.

To check provider priority, use a title missing library art that two providers
can supply. Prefer online art, move the first provider below **Disabled**,
then reopen the title. The second provider's image should appear. Restore
the original order and artwork preferences.

## Gotchas

- Download artwork choices apply to new downloads, not existing copies.
- **Prefer my library's artwork** still allows online fallback. To prevent
  those lookups, disable the providers in **Custom**. This isn't an offline
  switch for the whole app.
- Selecting an artwork preset replaces per-view choices. Changing artwork
  doesn't enable a disabled provider.
- Poster language depends on available translations. The optional Fanart.tv
  personal key appears only in builds with a project key. For a logo fallback,
  check the movie's TMDB or IMDb ID, or the show's TVDB ID.
