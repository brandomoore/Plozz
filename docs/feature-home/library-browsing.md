# Library and row browsing

See [Libraries](../features/libraries.md) for the viewer's choices. Library
Browse queries a catalog. [See all](../features/home.md#see-all-titles-in-a-row)
continues one Home row, even when both use the same grid.

## Open a title with a link

Open a `plozz://` URL on the device running Plozz. It opens details unless
you append `?play`. Only copies accessible to the current profile qualify.

| URL | Target |
| --- | --- |
| `plozz://tmdb/movie/24428?play` | Play the movie with TMDB ID 24428. |
| `plozz://tmdb/1396` | Movie or series. The same number can identify both. |
| `plozz://series/1396` | Series only. |
| `plozz://series/1396-2?play` | Play within season 2. |
| `plozz://series/1396-2-3` | Season 2, episode 3. |
| `plozz://imdb/tt2543164` | Title with this IMDb ID. |
| `plozz://item/<key>` | A specific library copy or file. |

`plozz://movie/` is short for `plozz://tmdb/movie/`. Series links also
accept `plozz://tmdb/tv/` and `plozz://tmdb/series/`. Use the show's TMDB
ID, not an episode ID. Season 0 is valid. Either episode number in a
double episode selects the same file, not a position within it.

For an indexed NAS movie with a TMDB ID, use the movie link, not an SMB
path. To target a particular copy, use the [item URL encoder](../../Sources/CoreModels/MediaDeepLink.swift)
with the account's stable `mediaLinkSourceID`, not a device-local account ID.
For Plex the item ID is the numeric rating key. A version ID pins a file.

For example, this generates a link to `Family/Birthday.mp4` relative to
the root of the `Videos` share on `nas.local` with guest access:

```python
from base64 import urlsafe_b64encode
from hashlib import sha256
from unicodedata import normalize

def fingerprint(text):
    digest = sha256(normalize("NFC", text).encode()).digest()[:12]
    return urlsafe_b64encode(digest).decode()

owner = fingerprint("share:nas.local/videos#guest")
parts = [fingerprint(owner + "\0" + name) for name in ("Family", "Birthday.mp4")]
print(f"plozz://item/p1.{owner}.f.{'~'.join(parts)}")
```

Use the stored [share ID](../../Sources/ShareRuntimeCore/MediaShareAccountConfigurationService.swift)
for the configured root and login. Preserve path case. Resolve each component
against the receiving account's directory listing. A link grants no access
and must never supply a filesystem path or credentials.

## Inline library collections

Only unfiltered, name-sorted library titles opt into server grouping.
Keep indexing and member queries on individual items. Include grouping in
the page cache key and use grouped page positions for letter jumps.

Scope collection IDs to the account, even for two users on the same server.
Never merge collections through the title index or hide another source's
movie because one server grouped its copy.

## Browsing Home rows

Keep the continuation from the response that supplied the preview. The
saved row position cannot identify a feed. Advance by the provider's cursor,
not by the number of cards left after filtering or merging.

- Plex shelf keys can carry a shuffle seed. Preserve the validated relative
  key and its query across pages.
- Emby reshuffles movie recommendations without a cursor. Browse the
  captured suggestions rather than requesting a larger, different set.
- Default order can show partial results with an error. A sort or filter
  needs the whole row. Keep the last result if a source fails.
- On iOS 18, capturing the Home view in the row destination loops navigation
  updates in the tab shell. Capture the app model instead.

### MDBList rows

Cache list entries, not playback rights. The index suggests copies. Verify
each against a live record in an enabled library, matching kind and external
identity and rejecting conflicting IDs. Recheck discovery permission after
loading, before showing any unverified titles. Filtering them out must not
change the list's next offset.

## Library queries

Jellyfin supplies genres and years together from `/Items/Filters`. Emby
returns named items separately from `/Genres` and `/Years`.

An All Libraries inventory can recover from an unreachable source when
loading page zero. Never drop a source and silently shift later pages.

On tvOS, UIKit culls cells at the collection view's bounds even with
clipping disabled. Reserve header space with content insets rather than
shrinking the grid's viewport.
