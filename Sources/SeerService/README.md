# Seerr connections

The browsing server and request destination are separate choices per Plozz
profile. With multiple connections, a browsing default does not authorize
requests there. Never retry a failed request as another user.

## Sign-in

- Seerr can reject managed Plex Home users without an email address.
  Offer another sign-in method, never the household owner's token.
  When reusing a media account, check the returned media user ID against
  the selected identity and recheck the account revision.
- Probe Jellyfin Quick Connect with no secret at
  `/api/v1/auth/jellyfin/quickconnect/check`. A 400 confirms the route
  exists. A 404 means password sign-in is needed. Other failures do not
  establish that the server lacks Quick Connect.
- Validate the session or API key with `/api/v1/auth/me`. Discovery alone
  does not establish identity.

## Requests

Use `hasRequestDestination` for requests and `isConfigured` for Seerr feeds.
Silo can accept requests without Seerr. Save a destination only after acceptance,
on this device for this profile. Never retry on another server.

An unmapped API key can act as administrator. Recheck Kids restrictions
and the current identity before submission. A saved user mapping belongs
to its server. Replacing the API key must not bypass required relinking.

Standard and 4K have separate request status. A 4K receipt must not mark
the standard copy requested. Keep fixed server and quality choices scoped
to the connection that supplied them. Omit overrides for ordinary users
so Seerr applies their defaults.

## Display language

Omit `language` on Popular movie and TV routes. Seerr treats it as an
original-language filter there, not the display locale.

## Device transfer

Transfer only profile-bound API-key connections, not cookies or setup
drafts. An empty but configured profile can mean an intentional disconnect.
Do not repopulate it from a pairing import or legacy household key.
