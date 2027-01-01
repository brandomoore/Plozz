import Foundation

public struct CatalogTitleQuery: Hashable, Sendable {
    public var title: String
    public var alternateTitle: String?
    public var year: Int?
    public var isSeries: Bool

    public init(title: String, alternateTitle: String? = nil, year: Int? = nil, isSeries: Bool) {
        self.title = title
        self.alternateTitle = alternateTitle
        self.year = year
        self.isSeries = isSeries
    }
}

public enum CatalogTitleMatch: Equatable, Sendable {
    case matched(tmdbID: String)
    case notFound
    case unavailable
}

public protocol CatalogTitleMatching: Sendable {
    func match(_ query: CatalogTitleQuery) async -> CatalogTitleMatch
}
