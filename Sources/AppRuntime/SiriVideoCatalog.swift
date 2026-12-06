import CoreModels
import Foundation

@MainActor
public protocol SiriVideoCatalogSource: AnyObject {
    var siriVideoSession: SiriVideoCatalog.Session? { get }
}

/// Queries the running viewer's live providers. Never index household titles or credentialed artwork.
@MainActor
public final class SiriVideoCatalog {
    public static let shared = SiriVideoCatalog()
    public weak var source: (any SiriVideoCatalogSource)?

    public struct Session {
        public let profile: String
        public let authorization: String
        public let accounts: [ResolvedAccount]
        public let scope: LibraryMatchScope
        public let index: IdentityIndexModel

        public init(profile: String, authorization: String, accounts: [ResolvedAccount],
                    disabledLibraries: Set<String>, index: IdentityIndexModel) {
            self.profile = profile
            self.authorization = authorization
            self.accounts = accounts
            scope = LibraryMatchScope(accountIDs: Set(accounts.map(\.account.id)), disabledKeys: disabledLibraries)
            self.index = index
        }

        fileprivate func owns(_ other: Self?) -> Bool {
            guard let other else { return false }
            return profile == other.profile && authorization == other.authorization && scope == other.scope
                && index === other.index
        }
    }

    public struct Entry {
        public let id: String
        public let item: MediaItem
        public let serverName: String
    }

    public init() {}

    public func matches(_ term: String, kind: MediaItemKind) async throws -> [Entry] {
        guard let session = source?.siriVideoSession else { throw AppError.accessRestricted }
        let link = try MediaDeepLink.spokenTitle(term, action: .play)
        let items: [MediaItem]
        do { items = try await session.index.resolveMediaLink(link, accounts: session.accounts, scope: session.scope) }
        catch AppError.notFound { return [] }
        guard session.owns(source?.siriVideoSession) else { throw AppError.accessRestricted }
        return items.filter { $0.kind == kind }.compactMap { entry(for: $0, in: session) }
    }

    public func resolve(_ identifiers: [String], kind: MediaItemKind) async throws -> [Entry] {
        guard let session = source?.siriVideoSession else { throw AppError.accessRestricted }
        var entries: [Entry] = []
        for id in identifiers {
            if let (entry, _) = try await resolve(id, kind: kind, in: session) { entries.append(entry) }
        }
        guard session.owns(source?.siriVideoSession) else { throw AppError.accessRestricted }
        return entries
    }

    public func perform(_ action: MediaDeepLink.VideoAction, id: String, kind: MediaItemKind,
                        inbox: VideoActionInbox = .shared) async throws {
        guard let session = source?.siriVideoSession else { throw AppError.accessRestricted }
        guard let (_, link) = try await resolve(id, kind: kind, in: session) else { throw AppError.notFound }
        guard session.owns(source?.siriVideoSession) else { throw AppError.accessRestricted }
        inbox.submit(try link.selectingVideoAction(action, kind: kind), for: session.profile) { [weak self] in
            session.owns(self?.source?.siriVideoSession)
        }
    }

    private func resolve(_ id: String, kind: MediaItemKind, in session: Session) async throws -> (Entry, MediaDeepLink)? {
        guard let separator = id.firstIndex(of: "|"), id.utf8.count <= 8250,
              let url = URL(string: String(id[id.index(after: separator)...])),
              let link = MediaDeepLink.parse(url), case let .exact(owner, _, nil) = link.target, !link.play,
              let account = session.accounts.first(where: { MediaDeepLink.fingerprint($0.account.mediaLinkSourceID) == owner }),
              id[..<separator] == viewerKey(session.profile, account: account)
        else { return nil }
        let items: [MediaItem]
        do {
            items = try await session.index.resolveMediaLink(link.selectingVideoAction(.play, kind: kind),
                                                            accounts: [account], scope: session.scope)
        }
        catch AppError.notFound { return nil }
        guard session.owns(source?.siriVideoSession) else { throw AppError.accessRestricted }
        guard items.count == 1, let item = items.first, item.kind == kind, !item.isExtra, !item.isUpcomingUnaired,
              let current = entry(for: item, in: session), current.id == id else { return nil }
        return (current, link)
    }

    private func entry(for item: MediaItem, in session: Session) -> Entry? {
        guard let account = session.accounts.first(where: { $0.account.id == item.sourceAccountID }),
              let url = MediaDeepLink.itemURL(accountID: account.account.mediaLinkSourceID, itemID: item.id) else { return nil }
        return Entry(id: viewerKey(session.profile, account: account) + "|" + url.absoluteString,
                     item: item, serverName: account.account.server.name)
    }

    private func viewerKey(_ profile: String, account: ResolvedAccount) -> String {
        MediaDeepLink.fingerprint(profile + "\u{0}" + (account.plexHomeUserID ?? ""))
    }
}
