import Foundation

public enum HeroArtworkOrigin: String, Codable, Hashable, Sendable {
    case server
    case external
}

public enum HeroArtworkTextPresence: Int, Codable, Hashable, Sendable, Comparable {
    case textless = 0
    case unknown = 1
    case titled = 2

    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

public struct HeroArtworkCandidate: Hashable, Sendable {
    public let reference: ArtworkReference
    public let origin: HeroArtworkOrigin
    public let text: HeroArtworkTextPresence
    public let score: Double

    public init(
        reference: ArtworkReference,
        origin: HeroArtworkOrigin,
        text: HeroArtworkTextPresence = .unknown,
        score: Double = 0
    ) {
        self.reference = reference
        self.origin = origin
        self.text = text
        self.score = score
    }
}

public enum HeroArtworkPlanner {

    public static func selections(for candidates: [HeroArtworkCandidate]) -> [ArtworkSelection] {
        let ranked = rank(candidates)
        guard let home = ranked.first else { return [] }
        let detail = detailPick(from: ranked, home: home) ?? home

        HeroArtDiagnostics.emit(
            "plan pool=\(ranked.count) "
            + "home=\(HeroArtDiagnostics.brief(home.reference)) [\(home.origin.rawValue)/\(home.text)] "
            + "detail=\(HeroArtDiagnostics.brief(detail.reference)) [\(detail.origin.rawValue)/\(detail.text)] "
            + "different=\(home.reference != detail.reference)"
        )

        return [
            ArtworkSelection(placement: .homeHero, references: ladder(from: ranked, leading: home)),
            ArtworkSelection(placement: .detailBackdrop, references: ladder(from: ranked, leading: detail))
        ]
    }

    static func rank(_ candidates: [HeroArtworkCandidate]) -> [HeroArtworkCandidate] {
        var seen = Set<ArtworkReference>()
        let unique = candidates.filter { seen.insert($0.reference).inserted }
        return unique.enumerated()
            .sorted { lhs, rhs in
                if lhs.element.text != rhs.element.text { return lhs.element.text < rhs.element.text }
                if lhs.element.score != rhs.element.score { return lhs.element.score > rhs.element.score }
                return lhs.offset < rhs.offset
            }
            .map(\.element)
    }

    private static func detailPick(
        from ranked: [HeroArtworkCandidate],
        home: HeroArtworkCandidate
    ) -> HeroArtworkCandidate? {
        let others = ranked.filter { $0.reference != home.reference }
        return others.first { $0.origin != home.origin } ?? others.first
    }

    private static func ladder(
        from ranked: [HeroArtworkCandidate],
        leading: HeroArtworkCandidate
    ) -> [ArtworkReference] {
        [leading.reference] + ranked.map(\.reference).filter { $0 != leading.reference }
    }
}
