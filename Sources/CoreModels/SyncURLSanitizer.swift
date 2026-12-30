import Foundation

// MARK: - Sync URL sanitizer (strip credentials before anything is synced)
public enum SyncURLSanitizer {

    static let sensitiveQueryKeys: Set<String> = [
        "api_key", "apikey",
        "token", "access_token", "accesstoken", "id_token", "refresh_token",
        "x-emby-token", "x-mediabrowser-token", "x-emby-authorization",
        "x-plex-token", "plextoken", "plex-token",
        "auth", "authorization", "authtoken", "auth_token",
        "password", "passwd", "pwd", "secret", "sig", "signature", "st",
        "awsaccesskeyid", "key-pair-id", "policy",
    ]

    public static func sanitize(_ url: URL) -> URL {
        guard var comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        var changed = false

        if comps.user != nil || comps.password != nil {
            comps.user = nil
            comps.password = nil
            changed = true
        }

        if let items = comps.queryItems, !items.isEmpty {
            var kept: [URLQueryItem] = []
            kept.reserveCapacity(items.count)
            for item in items {
                if sensitiveQueryKeys.contains(item.name.lowercased())
                    || item.name.lowercased().hasPrefix("x-amz-")
                    || item.name.lowercased().hasPrefix("x-goog-") {
                    changed = true
                    continue
                }

                // Plex's photo transcoder can embed a second X-Plex-Token inside
                // the url query value, beyond the outer query's credential fields.
                if item.name.lowercased() == "url",
                   let value = item.value,
                   let nestedURL = URL(string: value) {
                    let cleaned = sanitize(nestedURL)
                    if cleaned != nestedURL {
                        kept.append(URLQueryItem(
                            name: item.name,
                            value: cleaned.absoluteString
                        ))
                        changed = true
                        continue
                    }
                }
                kept.append(item)
            }
            if changed {
                comps.queryItems = kept.isEmpty ? nil : kept
            }
        }

        guard changed, let out = comps.url else { return url }
        return out
    }

    public static func sanitize(_ url: URL?) -> URL? {
        url.map(sanitize)
    }

    public static func sanitize(string: String?) -> String? {
        guard let string, !string.isEmpty else { return string }
        guard let url = URL(string: string) else { return string }
        let cleaned = sanitize(url)
        return cleaned == url ? string : cleaned.absoluteString
    }

    public static func containsCredential(_ url: URL) -> Bool {
        sanitize(url) != url
    }
}

public extension MediaItem {
    func sanitizingArtworkCredentials() -> Self {
        var copy = mappingArtworkURLs { SyncURLSanitizer.sanitize($0) }
        copy.discoveryURLs = HeroDiscoverySource.validatedURLs(discoveryURLs)
        let sanitizedProvenance: [String: String] = Dictionary(
            artworkSourceAccountIDsByURL.compactMap {
                key, accountID -> (String, String)? in
                guard let url = URL(string: key) else { return nil }
                return (
                    SyncURLSanitizer.sanitize(url).absoluteString,
                    accountID
                )
            },
            uniquingKeysWith: { first, _ in first }
        )
        copy.artworkSourceAccountIDsByURL = Dictionary(
            copy.remoteArtworkURLs.compactMap {
                url -> (String, String)? in
                let key = SyncURLSanitizer.sanitize(url).absoluteString
                return sanitizedProvenance[key].map { (key, $0) }
            },
            uniquingKeysWith: { first, _ in first }
        )
        return copy
    }

    /// Fallback art on a merged title can belong to a different server. Only the artwork owner
    /// may attach credentials.
    func restoringArtwork(using providers: [String: any MediaProvider]) -> Self {
        mappingArtworkURLs { url in
            guard let owner = artworkSourceAccountID(for: url) ?? sourceAccountID,
                  let provider = providers[owner] else { return nil }
            guard provider.ownsPersistedImageURL(url) else { return url }
            return provider.reauthenticatedImageURL(url, maxWidth: nil)
        }
    }

    private func mappingArtworkURLs(_ transform: (URL) -> URL?) -> Self {
        var copy = self
        copy.posterURL = posterURL.flatMap(transform)
        copy.seriesPosterURL = seriesPosterURL.flatMap(transform)
        copy.backdropURL = backdropURL.flatMap(transform)
        copy.heroBackdropURL = heroBackdropURL.flatMap(transform)
        copy.fallbackArtworkURL = fallbackArtworkURL.flatMap(transform)
        copy.logoURL = logoURL.flatMap(transform)
        copy.people = people.map { person in
            var person = person
            person.imageURL = person.imageURL.flatMap(transform)
            return person
        }
        copy.artworkSelections = artworkSelections.map { selection in
            ArtworkSelection(
                placement: selection.placement,
                references: selection.references.compactMap { reference in
                    switch reference {
                    case .remote(let url):
                        return transform(url).map(ArtworkReference.remote)
                    case .networkFile:
                        return reference
                    }
                }
            )
        }
        return copy
    }
}
