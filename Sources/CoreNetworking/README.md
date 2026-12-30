# CoreNetworking

Providers own endpoint semantics. The HTTP transport cannot tell from the
method alone whether a request is safe to share or repeat.

## Sharing and retry

- Opt in to `allowsRequestCoalescing` at the individual read, not in a
  provider wrapper. Some GETs change server state or consume a challenge.
  Even a read that authorizes a write needs a fresh transfer: joining a
  metadata request started before playback could let a stale reset through.
- The coalescing key includes effective headers. Its fingerprint contains
  raw credentials. Keep it out of logs and persistent storage.
- Address failover is separate. `ServerAddressHTTPClient` retries an eligible
  GET once on another approved address. Set `allowsAutomaticAddressRetry`
  to `false` when repeating the work could have side effects.
- A failed route lookup proves the authenticated request was not sent.
  A timeout after dispatch does not. Preserve that distinction for one-time
  exchanges such as Silo token rotation.
- Manual discovery must distinguish certificate rejection from a TLS
  handshake failure on an HTTP-only port. A rejected certificate must not
  cause a fallback to HTTP.

## IPTV playlist compatibility

Detect HLS by its directives, not the `.m3u8` suffix or an `EXT-X-` prefix.
XUI channel lists can include `EXT-X-SESSION-DATA`. A playable HLS manifest
is a stream, not a list of channels to import.

## Local watch state

Marking an item watched or unwatched clears progress, not measured duration.
Resume imports need the duration for comparison. For files, duration alone
does not establish identity without a matching revision.
