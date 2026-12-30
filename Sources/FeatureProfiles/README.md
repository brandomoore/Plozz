# FeatureProfiles

The picker and editor present a Plozz identity. The shell owns admission.
Neither a lock badge nor completion of a PIN animation grants access.

## Source membership

An empty selection means no sources, even after the last selected account
disappears. Never substitute the household roster. Keep unavailable IDs for
reconnection. If migration cannot confirm a selection, preserve its last
copy for sync without using it to grant access.

Match imported Plex users by account owner and Home user, not by name.
Local bindings take precedence over import metadata. A match can identify
a profile to reuse but cannot authorize it. See [Plex Home](../FeatureAuth/README.md#plex-home).

## Presentation

- On tvOS, a picker can mount while its scene is in the background.
  Wait for visible layout in the active key window and a presented frame
  before requesting entry focus. Keep other actions from winning focus
  until a profile receives it. An empty picker still needs usable actions.
- On mobile, hand off the new profile draft after the editor dismisses.
  Wait for Settings to dismiss before activating it. Activation rebuilds
  the profile-scoped shell and can tear down the presenting hierarchy.
- A mobile Plex chooser owns its exact pending PIN request. Suppress that
  request in the root presenter, not a different account's request.
- Native navigation controls can extract an avatar image without its SwiftUI
  frame and crop. Use `rendersAsImage` so the image itself has the intended
  size, shape and colors.
