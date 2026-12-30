import Foundation

public struct CrossSourceSelection: Sendable, Hashable {
    public var source: MediaSourceRef
    public var version: MediaVersion?

    public init(source: MediaSourceRef, version: MediaVersion?) {
        self.source = source
        self.version = version
    }
}

public enum CrossSourceSelector {
    private struct Candidate {
        var order: Int
        var source: MediaSourceRef
        var version: MediaVersion?
        var localityRank: Int
        var supportedInput: Bool
        var hasVersions: Bool
        var qualityScore: Int
        var isPreferred: Bool
        var richnessRank: Int
    }

    public static func bestSelection(
        for item: MediaItem,
        capabilities: MediaCapabilities,
        engine: PlaybackEngineKind = .plozzigen
    ) -> CrossSourceSelection? {
        bestSelection(from: item.sources, capabilities: capabilities, engine: engine)
    }

    public static func bestSelection(
        from sources: [MediaSourceRef],
        capabilities: MediaCapabilities,
        preferring preferredAccountID: String? = nil,
        excluding excludedAccountIDs: Set<String> = [],
        engine: PlaybackEngineKind = .plozzigen
    ) -> CrossSourceSelection? {
        let pool = excludedAccountIDs.isEmpty
            ? sources
            : sources.filter { !excludedAccountIDs.contains($0.accountID) }
        guard !pool.isEmpty else { return nil }

        let candidates = pool.enumerated().map { offset, source -> Candidate in
            let localityRank = (source.locality ?? .unknown).rank
            let isPreferred = preferredAccountID != nil && source.accountID == preferredAccountID
            if let best = source.versions.recommendedSelection(for: capabilities, engine: engine) {
                let assessment = best.selectionAssessment(for: capabilities, engine: engine)
                return Candidate(
                    order: offset,
                    source: source,
                    version: best,
                    localityRank: localityRank,
                    supportedInput: assessment.hasSupportedInput,
                    hasVersions: true,
                    qualityScore: assessment.qualityScore,
                    isPreferred: isPreferred,
                    richnessRank: source.providerKind?.metadataRichnessRank ?? 0
                )
            }
            return Candidate(
                order: offset,
                source: source,
                version: nil,
                localityRank: localityRank,
                supportedInput: false,
                hasVersions: false,
                qualityScore: Int.min,
                isPreferred: isPreferred,
                richnessRank: source.providerKind?.metadataRichnessRank ?? 0
            )
        }

        let winner = candidates.max { lhs, rhs in
            if (lhs.version?.isExternalSource == true) != (rhs.version?.isExternalSource == true) {
                return lhs.version?.isExternalSource == true
            }
            if lhs.localityRank != rhs.localityRank { return lhs.localityRank < rhs.localityRank }
            if lhs.richnessRank != rhs.richnessRank { return lhs.richnessRank < rhs.richnessRank }
            if lhs.supportedInput != rhs.supportedInput {
                return !lhs.supportedInput && rhs.supportedInput
            }
            if lhs.hasVersions != rhs.hasVersions { return !lhs.hasVersions && rhs.hasVersions }
            if lhs.qualityScore != rhs.qualityScore { return lhs.qualityScore < rhs.qualityScore }
            if lhs.isPreferred != rhs.isPreferred { return !lhs.isPreferred && rhs.isPreferred }
            return lhs.order > rhs.order
        }

        guard let winner else { return nil }
        return CrossSourceSelection(source: winner.source, version: winner.version)
    }
}
