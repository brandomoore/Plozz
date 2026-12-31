import Foundation

import Observation

/// Only sources whose item lookup reads the current server record.
public protocol MetadataRefreshing: MediaProvider {}

extension MetadataRefreshing {
    public func refreshMetadata(itemID: String) async throws -> MediaItem {
        let result = try await item(id: itemID)
        try Task.checkCancellation()
        guard result.id == itemID else { throw AppError.invalidResponse }
        return result
    }
}

@MainActor @Observable
public final class RefreshedArtwork {
    public static let shared = RefreshedArtwork()
    private var revisions: [URL: String] = [:]
    private var replacements: [URL: URL] = [:]

    public init() {}

    public func refreshLibrary(_ original: MediaItem, from current: MediaItem) {
        for key in [\MediaItem.posterURL, \.backdropURL, \.heroBackdropURL, \.logoURL, \.seriesPosterURL, \.fallbackArtworkURL] {
            guard let old = original[keyPath: key], let new = current[keyPath: key] else { continue }
            for prior in replacements.keys where replacements[prior] == old {
                replacements[prior] = new
            }
            replacements[old] = new
        }
        refresh(original, from: current)
    }

    public func refresh(_ original: MediaItem, from current: MediaItem) {
        let revision = UUID().uuidString
        for url in original.remoteArtworkURLs + current.remoteArtworkURLs where url.scheme == "https" || url.scheme == "http" {
            revisions[url] = revision
        }
    }

    public func resolve(_ references: [ArtworkReference]) -> [ArtworkReference] {
        guard !revisions.isEmpty else { return references }
        return references.map { reference in
            guard case let .remote(source) = reference else { return reference }
            let url = replacements[source] ?? source
            guard let revision = revisions[url] else { return reference }
            return .remote(url.appending(queryItems: [.init(name: "plozzRefresh", value: revision)]))
        }
    }
}
