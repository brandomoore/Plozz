# Network shares

Watch videos straight from a shared folder on a computer or NAS. You
don’t need to run a [media server](media-servers.md).

## Sub-features

- `shares-connect` Connect over SMB (including Windows shares), WebDAV, NFS, SFTP, FTP or FTPS.
- `shares-library` Turn a folder into a movie, TV, anime or mixed library with artwork and details.
- `shares-files` Browse folders and play files without needing a title match.

## How to get to it (user POV)

During setup or in **Settings → Sources → Add Source**, choose
**Media Share** (**Add Share** on Mac). Choose a detected device or
enter its address, select the protocol and sign in if needed.
If prompted, check the certificate or SSH fingerprint before approving.

Choose the share or NFS export, then browse to the folder you want.
Pick a library type and choose **Use This Folder**. **Mixed (Automatic)**
uses filenames to tell movies and episodes apart. **Personal Videos**
keeps the folders without looking up movies or shows.

Open the [library](libraries.md) to browse titles. Choose **Browse Files**
to see the actual folders, even if Plozz hasn’t matched a title. On Apple TV,
iPhone and iPad, select the share in **Settings → Sources** and choose
**Scan now** to refresh the catalog. For a Blu-ray folder or ISO, see
[Disc playback](disc-playback.md).

## Driving it with Plozz

Preconditions: Use a [test share](README.md#live-test-setup) with two
folders containing different videos.

Add just one folder as **Movies**. In **Browse Files**, find and play its
video muted. Check that the other folder isn’t included. Once the scan
finishes, open the movie from the library and check it plays the same file.

## Gotchas

- A missing device in discovery doesn’t rule out a working address.
- Plozz builds the catalog and tracks progress, not the file server.
  A poster can still appear when the share is unreachable.
