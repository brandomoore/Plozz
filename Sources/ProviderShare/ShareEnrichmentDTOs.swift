import Foundation
import CoreModels

struct PendingEnrichment: Sendable, Equatable {
    var itemID: String
    var title: String  // l10n:content — media title from the pending item
    var year: Int?
    var isMovie: Bool
    var isAnime: Bool
    var discoveredAt: Date
}

struct EnrichmentRecord: Sendable, Equatable {
    var providerIDs: [String: String] = [:]
    var overview: String?
    var genres: [String] = []
    var runtime: TimeInterval?
    var posterURL: URL?
    var backdropURL: URL?
    var logoURL: URL?
    var title: String?  // l10n:content — resolved canonical media title from external provider
    var cast: [MediaPerson] = []
    var provenance = MetadataProvenance()

    static func sourced(
        providerIDs: [String: SourcedValue<String>] = [:],
        overview: SourcedValue<String>? = nil,
        genres: SourcedValue<[String]>? = nil,
        runtime: SourcedValue<TimeInterval>? = nil,
        posterURL: SourcedValue<URL>? = nil,
        backdropURL: SourcedValue<URL>? = nil,
        logoURL: SourcedValue<URL>? = nil,
        title: SourcedValue<String>? = nil,
        cast: SourcedValue<[MediaPerson]>? = nil
    ) -> EnrichmentRecord {
        var provenance = MetadataProvenance()
        for (namespace, value) in providerIDs {
            provenance[.providerID(namespace)] = value.attribution
        }
        provenance.set(overview, for: .overview)
        provenance.set(genres, for: .genres)
        provenance.set(runtime, for: .runtime)
        provenance.set(posterURL, for: .posterURL)
        provenance.set(backdropURL, for: .backdropURL)
        provenance.set(logoURL, for: .logoURL)
        provenance.set(title, for: .title)
        provenance.set(cast, for: .cast)
        return EnrichmentRecord(
            providerIDs: providerIDs.mapValues(\.value),
            overview: overview?.value,
            genres: genres?.value ?? [],
            runtime: runtime?.value,
            posterURL: posterURL?.value,
            backdropURL: backdropURL?.value,
            logoURL: logoURL?.value,
            title: title?.value,
            cast: cast?.value ?? [],
            provenance: provenance
        )
    }

    var isUsable: Bool {
        !providerIDs.isEmpty
            || (overview?.isEmpty == false)
            || posterURL != nil || backdropURL != nil || logoURL != nil
            || !cast.isEmpty
    }

    mutating func inferLegacyProvenanceForMissingFields() {
        let legacy = MetadataAttribution(source: .legacyUnknown)
        provenance.fillMissing(
            legacy,
            for: providerIDs.keys.map(MetadataField.providerID)
        )
        if overview?.isEmpty == false { provenance.fillMissing(legacy, for: [.overview]) }
        if !genres.isEmpty { provenance.fillMissing(legacy, for: [.genres]) }
        if runtime != nil { provenance.fillMissing(legacy, for: [.runtime]) }
        if posterURL != nil { provenance.fillMissing(legacy, for: [.posterURL]) }
        if backdropURL != nil { provenance.fillMissing(legacy, for: [.backdropURL]) }
        if logoURL != nil { provenance.fillMissing(legacy, for: [.logoURL]) }
        if title?.isEmpty == false { provenance.fillMissing(legacy, for: [.title]) }
    }
}
