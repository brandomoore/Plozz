# Profiles

**Goal:** Switch viewers without exposing a locked profile.

**Route:** Start at **Who's watching?** with two test profiles, one linked to
a protected Plex Home user. On Mac, use the sidebar profile menu.

**Check:** Select the protected viewer. Cancel at **Plex PIN**. The picker
should return without revealing the protected Home. Select again, complete
the required checks and confirm the active viewer and allowed libraries.

**iPhone fixture:** `ProfilePickerInteractionTests/testPlexPINStaysInsidePickerAndCancelReturnsToProfiles`

**Watch for:** A local profile lock and Plex PIN can both apply. Two Plozz
profiles using the same server user can share [watch history](watch-history.md); different
history is not a reliable isolation check. See [profile ownership](../../Sources/CoreModels/Profile.swift).
