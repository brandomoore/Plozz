import Foundation
import os

public enum DiscoverFeed: String, CaseIterable, Codable, Hashable, Sendable, Identifiable {
    case trending, popularMovies, upcomingMovies, popularSeries, upcomingSeries

    public var id: String { rawValue }
    public static let defaultOrder = allCases

    public var title: LocalizedStringResource {
        switch self {
        case .trending: "Trending"
        case .popularMovies: "Popular Movies"
        case .upcomingMovies: "Upcoming Movies"
        case .popularSeries: "Popular Series"
        case .upcomingSeries: "Upcoming Series"
        }
    }

    public var kind: MediaItemKind? {
        switch self {
        case .trending: nil
        case .popularMovies, .upcomingMovies: .movie
        case .popularSeries, .upcomingSeries: .series
        }
    }
}

public struct DiscoverPage: Sendable {
    public let items: [MediaItem]
    public let nextPage: Int?

    public init(items: [MediaItem], nextPage: Int?) {
        self.items = items
        self.nextPage = nextPage
    }
}

/// Page-local chart policy. Region is the viewer's market, not a language filter.
public struct DiscoverChartPolicy: Sendable {
    public let feed: DiscoverFeed
    public let region: String?
    public let dates: ClosedRange<String>?
    public let minimumVotes: Int?
    public let minimumRating: Int?

    public init(feed: DiscoverFeed, region: String? = Locale.current.region?.identifier, now: Date = Date()) {
        self.feed = feed
        self.region = region?.uppercased()
        let days: ClosedRange<Int>?
        switch feed {
        case .trending:
            days = nil
            minimumVotes = nil
        case .popularMovies:
            days = -180...0
            minimumVotes = 70
        case .popularSeries:
            days = -1825...0
            minimumVotes = 50
        case .upcomingMovies, .upcomingSeries:
            days = 1...90
            minimumVotes = nil
        }
        minimumRating = minimumVotes == nil ? nil : 6
        let format = Date.ISO8601FormatStyle(timeZone: .gmt).year().month().day()
        func day(_ offset: Int) -> String { now.addingTimeInterval(Double(offset) * 86_400).formatted(format) }
        dates = days.map { day($0.lowerBound)...day($0.upperBound) }
    }

    public func ranked<T>(_ page: [T], genres: (T) -> [Int]?, countries: (T) -> [String]?,
                          votes: (T) -> Int?, poster: (T) -> String?) -> [T] {
        var established: [T] = [], other: [T] = []
        for item in page {
            if let genres = genres(item), genres.contains(10763) || genres.contains(10767) { continue }
            if (poster(item)?.isEmpty ?? true) || (feed == .trending && (votes(item) ?? 0) < 20) {
                other.append(item)
            } else {
                established.append(item)
            }
        }
        // Make room for one relevant local production, not a local-language chart.
        // Keep the first five global leaders and never promote an artwork-less placeholder.
        if feed.kind == .series, let region,
           let local = established.firstIndex(where: { countries($0)?.contains(region) == true }),
           local > 5 {
            let item = established.remove(at: local)
            established.insert(item, at: 5)
        }
        return established + other
    }
}

public enum DiscoverFeedError: Error, Equatable, Sendable {
    case metadataUnavailable
    case service(AppError)

    public var userMessage: LocalizedStringResource {
        switch self {
        case .metadataUnavailable:
            "Discover is unavailable. Connect Seerr or check your metadata settings."
        case .service(let error):
            error.userMessage
        }
    }
}

public struct DiscoverFilters: Codable, Hashable, Sendable {
    public var availableNow: Bool
    public var hideWatched: Bool

    public init(availableNow: Bool = false, hideWatched: Bool = false) {
        self.availableNow = availableNow
        self.hideWatched = hideWatched
    }

    public var activeCount: Int { (availableNow ? 1 : 0) + (hideWatched ? 1 : 0) }

    public func shows(_ feed: DiscoverFeed) -> Bool {
        !availableNow || (feed != .upcomingMovies && feed != .upcomingSeries)
    }

    public func includes(_ item: MediaItem) -> Bool {
        (!availableNow || item.locallyValidatedPlayableSource)
            && (!hideWatched || (!item.hasBeenPlayed && !item.isPlayed))
    }
}

public struct DiscoverFiltersStore {
    public static let storageKey = "com.plozz.discoverFilters"
    private static let logger = Logger(subsystem: "com.plozz.app", category: "settings")
    private let defaults: UserDefaults
    private let key: String

    public init(namespace: String? = nil, defaults: UserDefaults = .standard) {
        self.defaults = defaults
        key = SettingsKey.scoped(Self.storageKey, namespace: namespace)
    }

    public func load() -> DiscoverFilters {
        guard let data = defaults.data(forKey: key) else { return .init() }
        do {
            return try JSONDecoder().decode(DiscoverFilters.self, from: data)
        } catch {
            Self.logger.error("Unable to read Discover filters")
            return .init()
        }
    }

    public func save(_ filters: DiscoverFilters) {
        do {
            defaults.set(try JSONEncoder().encode(filters), forKey: key)
        } catch {
            Self.logger.error("Unable to save Discover filters")
        }
    }
}
