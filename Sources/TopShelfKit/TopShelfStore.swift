import Foundation
import OSLog
import Security

/// Shared constants and deep-link helpers that bridge the main app and the Top
/// Shelf extension. Both targets compile this file.
public enum TopShelf {
    /// App Group shared between the app and the Top Shelf extension. Must match
    /// the `com.apple.security.application-groups` entitlement on both targets.
    public static let appGroupID = "group.com.thatcube.Plozz"

    /// File name of the snapshot inside the shared container.
    public static let snapshotFileName = "topshelf-snapshot.json"

    /// Custom URL scheme Plozz registers for deep links.
    public static let deepLinkScheme = "plozz"

    /// Deep-link host used for "play this item" links.
    public static let itemHost = "item"

    /// A title addressed by a deep link: the server's local id plus **which**
    /// server it came from.
    ///
    /// The account matters. A bare item id is unique only within one server — Plex
    /// ratingKeys are small per-server integers — so a link carrying only an id can
    /// open the wrong title, or nothing at all, on a device signed in to more than
    /// one server. The app is multi-account by design, so the account travels with
    /// the link.
    public struct ItemReference: Hashable, Sendable {
        public enum Action: String, Hashable, Sendable {
            case play
            case details
        }

        public let id: String
        public let accountID: String?
        public let action: Action

        public init(id: String, accountID: String? = nil, action: Action = .play) {
            self.id = id
            self.accountID = accountID
            self.action = action
        }
    }

    /// Builds the deep link that launches Plozz straight into an item.
    /// Example: `plozz://item/abc123?account=jf-1`.
    public static func itemDeepLink(
        id: String, accountID: String? = nil, action: ItemReference.Action = .play
    ) -> URL {
        var components = URLComponents()
        components.scheme = deepLinkScheme
        components.host = itemHost
        components.path = "/" + id
        var queryItems: [URLQueryItem] = []
        if let accountID, !accountID.isEmpty {
            queryItems.append(URLQueryItem(name: accountQueryItem, value: accountID))
        }
        if action != .play { queryItems.append(URLQueryItem(name: "action", value: action.rawValue)) }
        if !queryItems.isEmpty { components.queryItems = queryItems }
        return components.url ?? URL(string: "\(deepLinkScheme)://\(itemHost)/\(id)")!
    }

    /// Query-item name carrying the owning account in an item deep link.
    public static let accountQueryItem = "account"

    /// Extracts the title a deep link addresses, or `nil` if the URL is not a
    /// recognised item link. Links written by older builds carry no account and
    /// decode with `accountID == nil`.
    public static func itemReference(from url: URL) -> ItemReference? {
        guard let id = itemID(from: url) else { return nil }
        let queryItems = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let actions = queryItems.filter { $0.name == "action" }
        guard actions.count <= 1 else { return nil }
        let action: ItemReference.Action
        if let query = actions.first {
            guard let value = query.value, let parsed = ItemReference.Action(rawValue: value) else { return nil }
            action = parsed
        } else {
            action = .play
        }
        let accounts = queryItems.filter { $0.name == accountQueryItem }
        guard accounts.count <= 1 else { return nil }
        let accountID = accounts.first?.value
        return ItemReference(
            id: id,
            accountID: accountID.flatMap { $0.isEmpty ? nil : $0 },
            action: action
        )
    }

    /// Extracts the item id from a deep link, or `nil` if the URL is not a
    /// recognised item link.
    public static func itemID(from url: URL) -> String? {
        guard url.scheme?.lowercased() == deepLinkScheme,
              url.host?.lowercased() == itemHost
        else { return nil }

        let id = url.path
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return id.isEmpty ? nil : id
    }
}

/// Reads and writes the Top Shelf snapshot in the shared App Group container.
public enum TopShelfStore {
    private static var containerURL: URL? {
        FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: TopShelf.appGroupID
        )
    }

    /// Directory inside the shared container where the snapshot lives.
    ///
    /// tvOS keeps the App Group container *root* read-only — only
    /// subdirectories such as `Library/Caches` are writable. Writing the
    /// snapshot to the root fails with `NSFileWriteNoPermissionError` (513), so
    /// it is stored under `Library/Caches` instead. Both the app and the
    /// extension resolve the same path through this property.
    private static var snapshotDirectoryURL: URL? {
        containerURL?
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Caches", isDirectory: true)
    }

    /// Directory holding composited Continue-Watching posters (poster art with
    /// the progress bar burned in — see `TopShelfPosterComposer`). Lives beside
    /// the snapshot under the writable `Library/Caches` subtree so both the app
    /// (which writes) and the extension (which loads the files referenced by the
    /// snapshot) resolve the same absolute paths.
    @TaskLocal static var publicationArtworkDirectory: URL?
    public static var artworkDirectoryURL: URL? {
        publicationArtworkDirectory ?? files?.artworkDirectory(for: nil)
    }

    static func pruneArtwork(in directory: URL, keeping keepFilenames: Set<String>) {
        let fileManager = FileManager.default
        guard let files = try? fileManager.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil
        ) else { return }
        for file in files where !keepFilenames.contains(file.lastPathComponent) {
            try? fileManager.removeItem(at: file)
        }
    }

    // Both targets can use their App Group as a Keychain access group. Unlike
    // the household sign-in, this one random, device-local value belongs to the
    // current tvOS user. The extension must never mint it or guess a default.
    private static func systemUserID(create: Bool) throws -> (id: UUID, created: Bool)? {
        let key: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccessGroup as String: TopShelf.appGroupID,
            kSecAttrService as String: "com.thatcube.Plozz.TopShelf.partition",
            kSecAttrAccount as String: "local",
            kSecAttrSynchronizable as String: false
        ]
        var query = key
        query[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound {
            guard create else { return nil }
            let id = UUID()
            var item = key
            item[kSecValueData as String] = Data(id.uuidString.utf8)
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            let added = SecItemAdd(item as CFDictionary, nil)
            if added == errSecDuplicateItem { return try systemUserID(create: false) }
            guard added == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(added)) }
            return (id, true)
        }
        guard status == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
        guard let data = result as? Data, let id = UUID(uuidString: String(decoding: data, as: UTF8.self)) else {
            throw CocoaError(.coderReadCorrupt)
        }
        return (id, false)
    }

    static var files: SnapshotFiles? { resolveFiles(create: false, legacyOwner: nil) }

    static func bindFiles(legacyOwner: Data?) -> SnapshotFiles? {
        resolveFiles(create: true, legacyOwner: legacyOwner)
    }

    private static func resolveFiles(create: Bool, legacyOwner: Data?) -> SnapshotFiles? {
        guard let root = snapshotDirectoryURL else { return nil }
        do {
            guard let partition = try systemUserID(create: create) else { return nil }
            let files = SnapshotFiles(groupDirectory: root, systemUser: partition.id)
            if partition.created, let legacyOwner {
                do { try files.importLegacyViewer(legacyOwner, from: SnapshotFiles(directory: root)) }
                catch {
                    Logger(subsystem: "com.plozz.app", category: "top-shelf")
                        .error("Could not import the selected viewer's legacy shelf; awaiting live Home content.")
                }
            }
            return files
        } catch {
            Logger(subsystem: "com.plozz.app", category: "top-shelf")
                .error("Current user's shelf storage unavailable (code \((error as NSError).code)).")
            return nil
        }
    }

    /// The extension never falls back to another user, an unowned legacy snapshot,
    /// or the last readable snapshot when the current viewer's grant is missing.
    public static func load() -> TopShelfSnapshot? { files?.load() }

    public static func isAuthorized(_ snapshot: TopShelfSnapshot) -> Bool {
        files?.isAuthorized(snapshot) == true
    }

    struct SnapshotFiles {
        let directory: URL
        init(directory: URL) { self.directory = directory }

        init(groupDirectory: URL, systemUser: UUID) {
            self.init(directory: groupDirectory.appendingPathComponent("topshelf-system-users", isDirectory: true)
                .appendingPathComponent(systemUser.uuidString, isDirectory: true))
        }
        private struct Selection: Codable, Equatable {
            let owner: Data
            let authorization: UUID
        }

        private var legacySnapshotURL: URL { directory.appendingPathComponent(TopShelf.snapshotFileName) }
        private var grantURL: URL { directory.appendingPathComponent("topshelf-authorization") }
        private var grant: Data? { try? Data(contentsOf: grantURL) }
        private var viewersDirectory: URL { directory.appendingPathComponent("topshelf-viewers", isDirectory: true) }

        private func viewerDirectory(_ owner: Data) -> URL {
            viewersDirectory.appendingPathComponent(owner.map { String(format: "%02x", $0) }.joined(), isDirectory: true)
        }

        func artworkDirectory(for owner: Data?) -> URL {
            (owner.map(viewerDirectory) ?? directory).appendingPathComponent("topshelf-art", isDirectory: true)
        }

        private func snapshotURL(for owner: Data) -> URL {
            viewerDirectory(owner).appendingPathComponent(TopShelf.snapshotFileName)
        }

        func isAuthorized(_ snapshot: TopShelfSnapshot) -> Bool {
            guard let owner = snapshot.displayOwner, !owner.isEmpty, let id = snapshot.authorizationID,
                  let grant else { return false }
            if let selection = try? JSONDecoder().decode(Selection.self, from: grant) {
                return selection.owner == owner && selection.authorization == id
            }
            // An installed previous build may already have published this user's shelf.
            return grant == Data(id.uuidString.utf8)
        }

        func save(_ snapshot: TopShelfSnapshot) throws {
            guard let owner = snapshot.displayOwner, !owner.isEmpty, let id = snapshot.authorizationID else {
                throw CocoaError(.fileWriteInvalidFileName)
            }
            try FileManager.default.createDirectory(at: viewerDirectory(owner), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            try encoder.encode(snapshot).write(to: snapshotURL(for: owner), options: .atomic)
            let selection = Selection(owner: owner, authorization: id)
            if grant.flatMap({ try? JSONDecoder().decode(Selection.self, from: $0) }) != selection {
                try encoder.encode(selection).write(to: grantURL, options: .atomic)
            }
            let retained = snapshot.sections.flatMap(\.items).compactMap(\.imageURL).filter(\.isFileURL)
            TopShelfStore.pruneArtwork(in: artworkDirectory(for: owner), keeping: Set(retained.map(\.lastPathComponent)))
        }

        func suspendDisplay() {
            remove([grantURL, legacySnapshotURL])
        }

        func revoke() {
            suspendDisplay()
            remove([viewersDirectory, artworkDirectory(for: nil)])
        }

        func retainViewers(_ owners: Set<Data>) {
            if owners.isEmpty { remove([viewersDirectory, artworkDirectory(for: nil)]); return }
            do {
                let keep = Set(owners.map { viewerDirectory($0).lastPathComponent })
                let directories = try FileManager.default.contentsOfDirectory(at: viewersDirectory, includingPropertiesForKeys: nil)
                remove(directories.filter { !keep.contains($0.lastPathComponent) })
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile { return }
            catch {
                Logger(subsystem: "com.plozz.app", category: "top-shelf").error("Could not enumerate cached viewer shelves.")
            }
        }

        private func remove(_ urls: [URL]) {
            for url in urls {
                do { try FileManager.default.removeItem(at: url) }
                catch let error as CocoaError where error.code == .fileNoSuchFile { continue }
                catch {
                    Logger(subsystem: "com.plozz.app", category: "top-shelf")
                        .error("Unable to remove a revoked Top Shelf file.")
                }
            }
        }

        private func decode(at url: URL) -> TopShelfSnapshot? {
            guard let data = try? Data(contentsOf: url) else { return nil }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return try? decoder.decode(TopShelfSnapshot.self, from: data)
        }

        /// App-side only: a saved shelf is not itself a grant to display it.
        func cached(for owner: Data) -> TopShelfSnapshot? {
            guard !owner.isEmpty, let snapshot = decode(at: snapshotURL(for: owner)),
                  snapshot.displayOwner == owner, snapshot.authorizationID != nil else { return nil }
            return snapshot
        }

        /// App-only, once, for the verified Plozz viewer. Never adopt the
        /// former container-wide selection or guess a viewer from its files.
        func importLegacyViewer(_ owner: Data, from legacy: Self) throws {
            guard var shelf = legacy.cached(for: owner) ?? legacy.load(), shelf.displayOwner == owner else { return }
            let manager = FileManager.default
            let sourceDirectories = [legacy.artworkDirectory(for: owner), legacy.artworkDirectory(for: nil)]
                .map(\.standardizedFileURL)
            let newArt = artworkDirectory(for: owner)
            var imported = Set<URL>()
            for section in shelf.sections.indices {
                for index in shelf.sections[section].items.indices {
                    guard let image = shelf.sections[section].items[index].imageURL, image.isFileURL else { continue }
                    guard sourceDirectories.contains(image.deletingLastPathComponent().standardizedFileURL) else {
                        throw CocoaError(.fileReadInvalidFileName)
                    }
                    let destination = newArt.appendingPathComponent(image.lastPathComponent)
                    if imported.insert(image).inserted {
                        try manager.createDirectory(at: newArt, withIntermediateDirectories: true)
                        try manager.linkItem(at: image, to: destination)
                    }
                    shelf.sections[section].items[index].imageURL = destination
                }
            }
            shelf.authorizationID = UUID()
            try save(shelf)
        }

        func load() -> TopShelfSnapshot? {
            guard let grant else { return nil }
            let snapshot: TopShelfSnapshot?
            if let selection = try? JSONDecoder().decode(Selection.self, from: grant) {
                snapshot = cached(for: selection.owner)
            } else {
                snapshot = decode(at: legacySnapshotURL)
            }
            guard let snapshot, isAuthorized(snapshot) else { return nil }
            return snapshot
        }
    }
}
