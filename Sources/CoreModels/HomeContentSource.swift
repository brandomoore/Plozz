import Foundation

/// A feed reference, not a copy of its contents. Server feeds retain the viewer
/// that selected them; shared feeds follow the currently active profile.
public struct HomeContentSource: Codable, Hashable, Sendable, Identifiable {
    public enum Feed: Codable, Hashable, Sendable {
        case collection(String)
        case playlist(String)
        case library(MediaItemKind)
        case recommendation(sectionID: String, kind: MediaItemKind)
        case server(ServerHomeSection)
        case home(HomeGlobalRow)
        case mdbList(Int)
    }

    public struct ID: Hashable, Sendable {
        let accountID: String?
        let serverUserID: String?
        let libraryID: String?
        let key: String
    }

    public let feed: Feed
    public let accountID: String?
    public let serverUserID: String?
    public let libraryID: String?
    public let title: String // l10n:content — source title supplied by the server
    private var allTitles: Bool?

    private enum CodingKeys: String, CodingKey {
        case feed, accountID, serverUserID, libraryID, title
        case allTitles = "includesUnavailableTitles"
    }

    package var isMDBList: Bool {
        if case .mdbList = feed { return true }
        return false
    }

    public var includesUnavailableTitles: Bool {
        get { isMDBList && (allTitles ?? true) }
        set { allTitles = isMDBList ? newValue : nil }
    }

    /// Full inventories can amortize round trips; Home feeds retain their endpoint limits.
    var inventoryPageLimit: Int {
        switch feed {
        case .library, .collection, .playlist: return 200
        case .recommendation, .server, .home, .mdbList: return PageRequest.defaultLimit
        }
    }

    public init(
        feed: Feed, accountID: String? = nil, serverUserID: String? = nil,
        libraryID: String? = nil, title: String
    ) {
        self.feed = feed
        self.accountID = accountID
        self.serverUserID = serverUserID
        self.libraryID = libraryID
        if case let .mdbList(id) = feed {
            self.title = MDBListReference(id: id, title: title).title
        } else {
            self.title = title
        }
    }

    public init(collection: HeroCollectionSelection) {
        self.init(
            feed: .collection(collection.collectionID), accountID: collection.accountID,
            serverUserID: collection.serverUserID, libraryID: collection.libraryID, title: collection.title
        )
    }

    public init(home: HomeGlobalRow) {
        self.init(feed: .home(home), title: home.rawValue)
    }

    public init?(choice: HomeRowChoice, accounts: [ResolvedAccount]) {
        let owner = choice.serverRow?.accountID ?? choice.library?.accountID
        guard let account = accounts.first(where: { $0.account.id == owner }) else { return nil }
        let feed: Feed
        if let server = choice.serverRow {
            guard ![.libraries, .liveTV].contains(server.section.kind) else { return nil }
            feed = .server(server.section)
        } else if let library = choice.library, case let .library(_, section) = choice.id {
            feed = .recommendation(sectionID: section, kind: library.library.kind)
        } else { return nil }
        self.init(feed: feed, accountID: account.account.id,
                  serverUserID: account.plexHomeUserID ?? account.provider.session.userID,
                  libraryID: choice.serverRow?.section.libraryID ?? choice.library?.library.id, title: choice.title)
    }

    public init(mdbList: MDBListReference) {
        self.init(feed: .mdbList(mdbList.id), title: mdbList.title)
    }

    public var mdbList: MDBListReference? {
        guard case let .mdbList(id) = feed else { return nil }
        return MDBListReference(id: id, title: title)
    }

    public var id: ID {
        let key: String
        switch feed {
        case let .collection(value): key = "collection:\(value)"
        case let .playlist(value): key = "playlist:\(value)"
        case let .library(kind): key = "library:\(kind.rawValue)"
        case let .recommendation(sectionID, _): key = "recommendation:\(sectionID)"
        case let .server(section): key = "server:\(section.id)"
        case let .home(kind): key = "home:\(kind.rawValue)"
        case let .mdbList(id): key = "mdblist:\(id)"
        }
        return ID(accountID: accountID, serverUserID: serverUserID, libraryID: libraryID, key: key)
    }

    public var localizedTitle: LocalizedStringResource? {
        if case let .home(kind) = feed { return kind.title }
        if case let .recommendation(id, _) = feed,
           id == LibraryHomeRowKind.recentlyAdded.rawValue || id == LibraryHomeRowKind.nextUp.rawValue {
            return LibraryHomeRowKind(rawValue: id)?.displayName
        }
        if case let .server(section) = feed, section.title == nil { return section.kind.title }
        return nil
    }

    public var libraryKey: String? {
        guard let accountID, let libraryID else { return nil }
        return "\(accountID):\(libraryID)"
    }

    public var collection: HeroCollectionSelection? {
        guard case let .collection(id) = feed, let accountID else { return nil }
        return .init(
            accountID: accountID, libraryID: libraryID, collectionID: id,
            title: title, serverUserID: serverUserID
        )
    }

    public var home: HomeGlobalRow? {
        if case let .home(kind) = feed { return kind }
        return nil
    }

    package var recentLibrary: (id: String, kind: MediaItemKind)? {
        guard case let .recommendation(id, kind) = feed, id == LibraryHomeRowKind.recentlyAdded.rawValue,
              kind == .movie || kind == .series, let libraryID else { return nil }
        return (libraryID, kind)
    }

    package func expandsForSavedQuery(in accounts: [ResolvedAccount]) -> Bool {
        home == .recentlyAdded || accounts.contains { matches($0) && recentInventoryLoader(for: $0.provider) != nil }
    }

    package func recentInventoryLoader(for provider: any MediaProvider) -> (@Sendable () async throws -> HomeRowInventory)? {
        if let library = recentLibrary, let native = provider as? any HomeLibraryRecentInventoryProviding {
            return { try await native.libraryRecentInventory(in: library.id, kind: library.kind) }
        }
        if case .server = feed, let libraryID,
           let load = (provider as? any HomeGroupedRecentShelfProviding)?.completeRecentShelf(in: libraryID, feed: feed) {
            return { try await HomeRowInventory(load()) }
        }
        return nil
    }

    public var isAccountWideHistory: Bool {
        if home == .continueWatching { return true }
        if case let .server(section) = feed { return section.isAccountWideHistory }
        return false
    }

    package var isHistoryFeed: Bool {
        switch feed {
        case .home(.continueWatching): true
        case .server(let section): section.kind.isWatchHistory
        case .recommendation(let id, _): id == LibraryHomeRowKind.nextUp.rawValue || id == "continueWatching"
        default: false
        }
    }

    public var isValid: Bool {
        if case .home = feed { return accountID == nil && serverUserID == nil && libraryID == nil }
        if let mdbList {
            return accountID == nil && serverUserID == nil && libraryID == nil
                && mdbList.id > 0 && !mdbList.title.isEmpty && mdbList.title == title
        }
        guard accountID?.isEmpty == false, serverUserID?.isEmpty == false,
              libraryID?.isEmpty != true, !title.isEmpty else { return false }
        switch feed {
        case let .collection(id), let .playlist(id): return !id.isEmpty
        case .library: return libraryID != nil
        case let .recommendation(id, _): return libraryID != nil && !id.isEmpty
        case let .server(section): return !section.id.isEmpty && section.libraryID == libraryID
        case .home, .mdbList: return false
        }
    }

    public func matches(_ account: ResolvedAccount) -> Bool {
        accountID == account.account.id
            && serverUserID == (account.plexHomeUserID ?? account.provider.session.userID)
    }

    public func isAvailable(accounts: [ResolvedAccount], visibility: HomeLibraryVisibility) -> Bool {
        isValid && libraryKey.map(visibility.isEnabled) != false
            && (home != nil || isMDBList ? !accounts.isEmpty : accounts.contains(where: matches))
    }

    public static func normalized(_ sources: [Self]) -> [Self] {
        var seen = Set<ID>()
        return sources.filter { seen.insert($0.id).inserted }
    }
}
