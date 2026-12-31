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

extension MediaItem {
    mutating func updateLibraryPresentation(from fresh: MediaItem) {
        func update<Value>(_ key: WritableKeyPath<MediaItem, Value>, _ field: MetadataField) {
            guard metadataProvenance[field]?.source ?? .server == .server else { return }
            self[keyPath: key] = fresh[keyPath: key]
            metadataProvenance[field] = fresh.metadataProvenance[field]
        }
        update(\.title, .title)
        update(\.originalTitle, .originalTitle)
        update(\.overview, .overview)
        update(\.productionYear, .productionYear)
        update(\.runtime, .runtime)
        update(\.genres, .genres)
        update(\.releaseDate, .premiereDate)
        update(\.studios, .studios)
        update(\.taglines, .taglines)
        update(\.tags, .tags)
        update(\.people, .cast)
        officialRating = fresh.officialRating
        var selections = fresh.artworkSelections
        for selection in artworkSelections {
            let retained = selection.references.filter {
                guard case .remote(let url) = $0 else { return true }
                return libraryArtworkURL(url) == nil
            }
            guard !retained.isEmpty else { continue }
            if let index = selections.firstIndex(where: { $0.placement == selection.placement }) {
                selections[index] = .init(placement: selection.placement, references: selections[index].references + retained)
            } else {
                selections.append(.init(placement: selection.placement, references: retained))
            }
        }
        artworkSelections = selections
        func replaceArtwork(_ key: WritableKeyPath<MediaItem, URL?>, _ field: MetadataField) {
            if let url = self[keyPath: key], libraryArtworkURL(url) == nil { return }
            self[keyPath: key] = fresh[keyPath: key]
            metadataProvenance[field] = fresh.metadataProvenance[field]
        }
        if posterURL == nil || libraryArtworkURL(posterURL) != nil { primaryImageAspectRatio = fresh.primaryImageAspectRatio }
        replaceArtwork(\.seriesPosterURL, .seasonPoster)
        replaceArtwork(\.posterURL, .posterURL)
        replaceArtwork(\.heroBackdropURL, .homeHero)
        replaceArtwork(\.fallbackArtworkURL, .detailBackdrop)
        replaceArtwork(\.backdropURL, .backdropURL)
        replaceArtwork(\.logoURL, .logoURL)
        let keys = Set(remoteArtworkURLs.map { SyncURLSanitizer.sanitize($0).absoluteString })
        artworkSourceAccountIDsByURL = artworkSourceAccountIDsByURL.filter { keys.contains($0.key) }
        artworkMetadataSourcesByURL = artworkMetadataSourcesByURL.filter { keys.contains($0.key) }
        artworkSourceAccountIDsByURL.merge(fresh.artworkSourceAccountIDsByURL) { _, new in new }
        artworkMetadataSourcesByURL.merge(fresh.artworkMetadataSourcesByURL) { _, new in new }
    }
}

@MainActor @Observable
public final class RefreshedArtwork {
    public static let shared = RefreshedArtwork()
    private var revisions: [String: UUID] = [:]
    private var requests: [ArtworkReference: ArtworkReference] = [:]
    private var originals: [ArtworkReference: ArtworkReference] = [:]
    public init() {}

    public func revision(for subject: String) -> UUID? { revisions[subject] }

    public func refresh(_ original: MediaItem, from current: MediaItem) {
        let revision = UUID()
        for item in [original, current] {
            revisions[item.stablePresentationID] = revision
            for url in item.remoteArtworkURLs where item.libraryArtworkURL(url) != nil &&
                (url.scheme == "https" || url.scheme == "http") {
                let reference = ArtworkReference.remote(url)
                let request = ArtworkReference.remote(url.appending(queryItems: [.init(name: "plozzRefresh", value: revision.uuidString)]))
                if let old = requests.updateValue(request, forKey: reference) { originals[old] = nil }
                originals[request] = reference
            }
        }
    }

    public func resolve(_ references: [ArtworkReference]) -> [ArtworkReference] {
        guard !requests.isEmpty else { return references }
        return references.map { requests[$0] ?? $0 }
    }

    public func original(for request: ArtworkReference) -> ArtworkReference {
        originals[request] ?? request
    }
}
