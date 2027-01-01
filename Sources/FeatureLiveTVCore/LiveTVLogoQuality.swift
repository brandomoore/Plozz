import Foundation

public enum LiveTVLogoSize: Equatable, Sendable {
    case vector
    case raster(width: Int, height: Int)
}

public struct LiveTVLogoTarget: Equatable, Sendable {
    public let width: Int
    public let height: Int

    public static let guide = LiveTVLogoTarget(width: 328, height: 104)
    public static let hero = LiveTVLogoTarget(width: 702, height: 248)
}

public enum LiveTVLogoSource: Int, Comparable, Sendable {
    case override, curated, tmdb, wikidata, xmltv
    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

public struct LiveTVLogoCandidate: Equatable, Sendable {
    public let source: LiveTVLogoSource
    public let url: URL
    public let size: LiveTVLogoSize?

    public init(source: LiveTVLogoSource, url: URL, size: LiveTVLogoSize?) {
        self.source = source
        self.url = url
        self.size = size
    }
}

public enum LiveTVLogoQuality {
    public static func isCrisp(_ size: LiveTVLogoSize, for target: LiveTVLogoTarget) -> Bool {
        switch size {
        case .vector: true
        case .raster(let width, let height):
            width > 0 && height > 0 && (width >= target.width || height >= target.height)
        }
    }

    public static func renditionWidth(for size: LiveTVLogoSize?, target: LiveTVLogoTarget) -> Int {
        let wanted = min(target.width, 1_024)
        if case .raster(let width, _)? = size { return min(wanted, width) }
        return wanted
    }

    private static func tier(_ candidate: LiveTVLogoCandidate, target: LiveTVLogoTarget) -> Int {
        guard let size = candidate.size else { return 1 }
        return isCrisp(size, for: target) ? 0 : 2
    }

    public static func choose(
        _ candidates: [LiveTVLogoCandidate], target: LiveTVLogoTarget = .hero,
        tmdbIsNetworkMatch: Bool = false,
        isMonochrome: (URL) -> Bool? = { _ in nil }
    ) -> LiveTVLogoCandidate? {
        if let override = candidates.first(where: { $0.source == .override }) { return override }
        if tmdbIsNetworkMatch, let network = candidates.first(where: { $0.source == .tmdb }) { return network }
        let real = candidates.filter { candidate in
            guard candidate.source == .xmltv else { return true }
            guard let size = candidate.size else { return false }
            return isCrisp(size, for: target)
        }
        return real.min(by: { lhs, rhs in
            let (left, right) = (tier(lhs, target: target), tier(rhs, target: target))
            if left != right { return left < right }
            if left == 2, area(lhs) != area(rhs) { return area(lhs) > area(rhs) }
            let (leftColour, rightColour) = (colourRank(lhs, isMonochrome), colourRank(rhs, isMonochrome))
            if leftColour != rightColour { return leftColour < rightColour }
            return lhs.source < rhs.source
        })
    }

    private static func colourRank(_ candidate: LiveTVLogoCandidate, _ isMonochrome: (URL) -> Bool?) -> Int {
        switch isMonochrome(candidate.url) {
        case false?: 0
        case nil: 1
        case true?: 2
        }
    }

    private static func area(_ candidate: LiveTVLogoCandidate) -> Int {
        if case .raster(let width, let height)? = candidate.size { return width * height }
        return 0
    }
}
