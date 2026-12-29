# Profiles

**Goal:** Switch viewers without exposing a locked profile.

**Route:** Start at **Who's watching?** with two test profiles, one linked to
a protected Plex Home user. On Mac, use the sidebar profile menu.

**Check:** Select the protected viewer. Cancel at **Plex PIN**. The picker
should return without revealing the protected Home. Select again, complete
the required checks and confirm the active viewer and allowed libraries.

**Apple TV startup:** Launch behind the system profile picker, not Plozz's
own picker. With Home trailer autoplay enabled, check that no trailer lookup
starts behind the picker. Dismiss it and confirm startup progresses past the
logo, the correct viewer appears and the remote moves focus. Repeat without
the system picker. Silence alone doesn't prove there was no lookup.

**Watch for:** A local profile lock and Plex PIN can both apply. Two Plozz
profiles using the same server user can share [watch history](watch-history.md); different
history is not a reliable isolation check.
