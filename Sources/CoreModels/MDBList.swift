import Foundation

/// Only the public owner/slug survives a paste or Home settings sync.
public struct MDBListPublicPath: RawRepresentable, Codable, Hashable, Sendable {
    public let rawValue: String

    public init?(rawValue: String) {
        let parts = rawValue.components(separatedBy: "/")
        guard parts.count == 2, !["user", "share", "official", "recommended"].contains(parts[0].lowercased()),
              parts.allSatisfy({ component in
                  !component.isEmpty && component.utf8.count <= 255 && component != "." && component != ".."
                      && component.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "-_.".contains($0)) }
              }) else { return nil }
        self.rawValue = rawValue
    }
}

public struct MDBListReference: Codable, Hashable, Sendable, Identifiable {
    public enum ID: Codable, Hashable, Sendable {
        case list(Int)
        case publicLink(MDBListPublicPath, listID: Int?)
    }

    public let id: ID
    public let title: String // l10n:content — list name supplied by MDBList

    public init(id: Int, title: String) {
        self.init(id: .list(id), title: title)
    }

    public init(id: ID, title: String) {
        self.id = id
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        self.title = name.contains("://") || name.localizedCaseInsensitiveContains("mdblist.com/") ? "MDBList" : name
    }
}

public struct MDBListTitle: Codable, Hashable, Sendable {
    public let title: String // l10n:content — catalog title
    public let year: Int?
    public let tmdbID: Int?
    public let imdbID: String?
    public let tvdbID: Int?
    public let isMovie: Bool

    public init(
        title: String, year: Int? = nil, tmdbID: Int? = nil,
        imdbID: String? = nil, tvdbID: Int? = nil, isMovie: Bool
    ) {
        self.title = title
        self.year = year
        self.tmdbID = tmdbID
        self.imdbID = imdbID
        self.tvdbID = tvdbID
        self.isMovie = isMovie
    }
}

public struct MDBListPage: Codable, Equatable, Sendable {
    public let items: [MDBListTitle]
    /// Raw continuation before library filtering or deduplication.
    public let nextOffset: Int?

    public init(items: [MDBListTitle], nextOffset: Int?) {
        self.items = items
        self.nextOffset = nextOffset
    }
}

public protocol MDBListReading: Sendable {
    func listItems(id: MDBListReference.ID, offset: Int, limit: Int) async throws -> MDBListPage
}

public extension Profile {
    /// Unmapped Plex owners use their own login. A linked Home user needs
    /// explicit evidence that they aren't managed, including after migration.
    func allowsMDBListDiscovery(on accounts: [Account]) -> Bool {
        guard !isKids, !accounts.isEmpty else { return false }
        return accounts.allSatisfy { account in
            guard account.server.provider == .plex,
                  let binding = homeUserBinding(forPlexAccount: account.id) else { return true }
            return binding.isManaged == false
        }
    }
}

/// One authorized Home generation. The runtime owns catalog-to-library proof.
public struct MDBListHomeContext: Sendable {
    package static let refreshInterval: TimeInterval = 12 * 60 * 60

    package typealias Load = @Sendable (
        _ list: MDBListReference, _ start: Int, _ limit: Int,
        _ accounts: [ResolvedAccount], _ visibility: HomeLibraryVisibility
    ) async throws -> HomeRowPage

    package let isCurrent: @MainActor @Sendable () -> Bool
    package let allowsDiscovery: @MainActor @Sendable () -> Bool
    private let load: Load

    package init(
        isCurrent: @escaping @MainActor @Sendable () -> Bool,
        allowsDiscovery: @escaping @MainActor @Sendable () -> Bool,
        load: @escaping Load
    ) {
        self.isCurrent = isCurrent
        self.allowsDiscovery = allowsDiscovery
        self.load = load
    }

    package func page(
        _ list: MDBListReference, start: Int, limit: Int, includesUnavailableTitles: Bool,
        accounts: [ResolvedAccount], visibility: HomeLibraryVisibility
    ) async throws -> HomeRowPage {
        guard await isCurrent() else { throw CancellationError() }
        let page = try await load(list, start, limit, accounts, visibility)
        try Task.checkCancellation()
        guard page.items.count <= limit, page.nextOffset.map({ $0 > start }) ?? true else {
            throw AppError.invalidResponse
        }
        let showAll = try await MainActor.run {
            guard isCurrent() else { throw CancellationError() }
            return includesUnavailableTitles && allowsDiscovery()
        }
        return HomeRowPage(
            items: showAll ? page.items : page.items.filter(\.locallyValidatedPlayableSource),
            nextOffset: page.nextOffset
        )
    }
}

public extension Notification.Name {
    static let mdbListCatalogDidChange = Notification.Name("Plozz.mdbListCatalogDidChange")
}
