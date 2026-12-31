# FeatureAuth

FeatureAuth presents sign-in and recovery. FeatureAuthCore stores household
accounts. Saving a credential does not grant every profile access to it.

## Recovery

An account change during launch must not skip the shell's profile and PIN
checks. Leave the session in `launching` until bootstrap restores it.

Sign In Again replaces the session on the original account. Check provider,
server and authenticated user, not the address or display name. After sign-in,
recheck profile authorization and replace only the expected account revision.
A cancelled flow or failed save must not report success.

Emby Connect addresses are candidates, not proof of server identity. Verify
the server ID before sending its exchange key. Keep the server grant and
local user token, not the cloud login.

## Plex Home

A shared server's library token can work there and fail at plex.tv. Use
the linked account token for Home membership and every other plex.tv
request, such as Watchlist, and the server token for browsing. A rejected roster is not an empty Home. Relinking the account
does not authorize entry as its owner.

Only Plex's explicit `protected` field establishes Home PIN status.
An account password is unrelated. Missing protection metadata is unknown.
Before clearing a PIN requirement, verify the user is unprotected and
complete a PIN-less switch.

Servers can share an in-memory Home authorization only for the same Plex
login and Home user within the verified credential scope. Resolve a separate
server token for each. Never retain the entered PIN for sibling servers.

## Automatically Sign In

Startup restoration is device-local and attempted once per process. Match
the profile, lock revision, account credentials and Home bindings. Enabling
the preference does not prove a protected Plex PIN was entered. Manual
profile switches cannot spend startup authorization.

Offline Plex entry needs separate local proof from a successful sign-in.
A server rejecting access is not evidence that it is offline.

## IPTV

Catalogue cleanup needs the full household inventory, including disabled
sources. A missing household record can mean Keychain migration is pending.
Only a stored empty list proves there are no accounts. Defer cleanup if an
IPTV credential cannot be read or decoded.

Capture a bound guide, address or header row's ID before `removeAll`.
Reading the binding inside the predicate can overlap Swift's exclusive
write to the collection and crash.
