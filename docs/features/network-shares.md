# Network shares

Watch videos straight from a shared folder on a computer or NAS. You
don’t need to run a [media server](media-servers.md).

## Sub-features

- `shares-connect` Connect over SMB (including Windows shares), WebDAV, NFS, SFTP, FTP or FTPS.
- `shares-library` Turn a folder into a movie, TV, anime or mixed library with artwork and details.
- `shares-files` Browse folders and play files without needing a title match.
- `shares-previews` Identify personal recordings by their thumbnails without scanning the share.

## How to get to it (user POV)

During setup or in **Settings → Sources → Add Source**, choose
**Media Share** (**Add Share** on Mac). Choose a detected device or
enter its address, select the protocol and sign in if needed.
If prompted, check the certificate or SSH fingerprint before approving.

Choose the share or NFS export, then browse to the folder you want.
Pick a library type and choose **Use This Folder**. **Mixed (Automatic)**
uses filenames to tell movies and episodes apart. **Personal Videos**
keeps the folders without looking up movies or shows.

Personal Videos shows folders and recordings in a consistent landscape grid,
even across pages. Portrait recordings fit inside the card without cropping.
Plozz uses a matching image such as `clip.jpg` or
`clip-thumb.jpg` before reading `clip.mov`. By default, Plozz
looks for embedded artwork, then samples a video frame as cards appear.
Turn off **Generate thumbnails for Personal Videos** under **Appearance →
Artwork** to use only separate image files. Previews are cached locally;
nothing is written to the share.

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

Add a **Personal Videos** folder with a subfolder and two recordings, one
with a matching image. Check that all three cards are wide and the same
height. Open a nested folder and check that the grid stays wide. Back at
the root, one recording should show the image and the other a frame.
Turn generation off and reopen the folder: only the matching
image should appear. Turn it back on and replace the other recording at the
same path. Reopen the folder and check for the new frame.

## Gotchas

- A missing device in discovery doesn’t rule out a working address.
- Plozz builds the catalog and tracks progress, not the file server.
  A poster can still appear when the share is unreachable.
- If the server refuses to open a folder, Plozz keeps the titles it already knew
  there and finishes scanning the rest.
