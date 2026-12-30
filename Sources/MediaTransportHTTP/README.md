# MediaTransportHTTP

WebDAV has two identities: the stable path in the share and the resource
that serves the bytes. Keep them separate even if their ETags look alike.

## Browsing and authentication

Validate a folder with `PROPFIND`, not `OPTIONS` or a DAV header. Some
servers ignore `Depth: 0` and return only children. Accept that as a folder
only for a nonempty set of immediate children with a resource type on every
response. File stat still needs the file's own unambiguous entry.

IIS can offer Negotiate or NTLM before Basic or Digest. Decline unsupported
protection spaces in both URLSession challenge callbacks so the next scheme
can be offered. Never send credentials to Windows authentication or let a
Digest-only account fall back to Basic.

## HTTPS media delivery redirects

Browsing stays on the DAV origin. Media GETs may leave it for an approved
HTTPS destination. From that hop on, use a separate anonymous session with
system trust, even if a later hop returns to the DAV server. Never forward
account credentials, cookies or a certificate override.

Delivery URLs can contain short-lived signatures. Do not log or persist
them. Pin the URL and validator for the open source. Reopen the stable path
after expiry rather than following a redirect mid-read.

## File identity and compatibility

- When DAV lacks a usable validator, a GET can establish file identity only
  at the exact stable URL. A redirected file needs its own DAV validator.
  Revalidate DAV metadata at open. A different delivery origin can use a
  different ETag namespace.
- Use `bytes=0-1` for a small probe. Nextcloud can return the entire file
  for `bytes=0-0` with status 206. Check identity encoding, offsets, total
  and body length even on 206.
- Prefer strong ETags. Last-Modified cannot detect a same-size replacement
  with the same timestamp. A weak ETag alone is not a validator.
- Only anonymous playback delivery may omit both validator headers after
  DAV validation. Malformed headers do not qualify. Exact ranges still
  cannot detect same-size edits, so never cache these bytes for reuse or
  resume a partial download. A download must start from byte zero and
  receive the whole file in one exact-length HTTP 200 response.

## Opt-in real-server checks

Set `PLOZZ_WEBDAV_LIVE_CONFIG` in the test scheme environment for
[WebDAVLiveServerTests](../../Tests/MediaTransportWebDAVTests/WebDAVLiveServerTests.swift).
Use its `Configuration` JSON shape. Seed identical files on each owned
target and supply the first 1,024 bytes as a base64 `prefix`. Keep the
configuration out of Git.
