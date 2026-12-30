import CoreModels
import Foundation

public struct NativeWatchlistEntry: Codable, Hashable, Sendable {
    public let aliasID: MediaAliasID
    public let kind: MediaItemKind
    public let presentation: MediaAliasPresentation?
    public let presentationAccountID: String?
    public let attribution: MetadataAttribution?
    public let index: Int
    public let addedAt: Date?
    public let ownedSource: MediaSourceRef?
    public let ownedPresentation: MediaAliasPresentation?

    public init?(
        aliasID: MediaAliasID,
        kind: MediaItemKind,
        presentation: MediaAliasPresentation? = nil,
        presentationAccountID: String? = nil,
        index: Int,
        ownedSource: MediaSourceRef? = nil,
        ownedPresentation: MediaAliasPresentation? = nil,
        attribution: MetadataAttribution? = nil,
        addedAt: Date? = nil
    ) {
        guard kind == .movie || kind == .series else { return nil }
        self.aliasID = aliasID
        self.kind = kind
        self.presentation = presentation?.sanitizedForSync()
        self.presentationAccountID = presentationAccountID
        self.attribution = attribution
        self.index = index
        self.addedAt = addedAt
        self.ownedSource = ownedSource
        self.ownedPresentation = ownedPresentation?.sanitizedForSync()
    }

    public var ownedCopy: WatchlistLibraryCopy? {
        ownedSource.map {
            WatchlistLibraryCopy(source: $0, presentation: ownedPresentation)
        }
    }

    private enum CodingKeys: String, CodingKey {
        case aliasID, kind, presentation, presentationAccountID
        case index, ownedSource, ownedPresentation, attribution, addedAt
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        aliasID = try container.decode(MediaAliasID.self, forKey: .aliasID)
        kind = try container.decode(MediaItemKind.self, forKey: .kind)
        guard kind == .movie || kind == .series else {
            throw DecodingError.dataCorruptedError(
                forKey: .kind,
                in: container,
                debugDescription:
                    "Native watchlists support movies and series only."
            )
        }
        presentation = try container.decodeIfPresent(
            MediaAliasPresentation.self,
            forKey: .presentation
        )?.sanitizedForSync()
        presentationAccountID = try container.decodeIfPresent(
            String.self,
            forKey: .presentationAccountID
        )
        index = try container.decode(Int.self, forKey: .index)
        addedAt = try container.decodeIfPresent(Date.self, forKey: .addedAt)
        attribution = try container.decodeIfPresent(MetadataAttribution.self, forKey: .attribution)
        ownedSource = try container.decodeIfPresent(
            MediaSourceRef.self,
            forKey: .ownedSource
        )
        ownedPresentation = try container.decodeIfPresent(
            MediaAliasPresentation.self,
            forKey: .ownedPresentation
        )?.sanitizedForSync()
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(aliasID, forKey: .aliasID)
        try container.encode(kind, forKey: .kind)
        try container.encodeIfPresent(
            presentation?.sanitizedForSync(),
            forKey: .presentation
        )
        try container.encodeIfPresent(
            presentationAccountID,
            forKey: .presentationAccountID
        )
        try container.encode(index, forKey: .index)
        try container.encodeIfPresent(addedAt, forKey: .addedAt)
        try container.encodeIfPresent(attribution, forKey: .attribution)
        try container.encodeIfPresent(ownedSource, forKey: .ownedSource)
        try container.encodeIfPresent(
            ownedPresentation?.sanitizedForSync(),
            forKey: .ownedPresentation
        )
    }
}

public struct NativeWatchlistBucket: Codable, Hashable, Sendable {
    public var entries: [NativeWatchlistEntry]
    public var lastSuccessfulReadAt: Date?
    public var identityScope: String?
    public var isStale: Bool

    public init(
        entries: [NativeWatchlistEntry] = [],
        lastSuccessfulReadAt: Date? = nil,
        identityScope: String? = nil,
        isStale: Bool = false
    ) {
        self.entries = entries.sorted {
            if $0.index != $1.index { return $0.index < $1.index }
            return $0.aliasID < $1.aliasID
        }
        self.lastSuccessfulReadAt = lastSuccessfulReadAt
        self.identityScope = identityScope
        self.isStale = isStale
    }
}

public struct NativeWatchlistView: Codable, Hashable, Sendable {
    public static let currentVersion = 1

    public var version: Int
    public var bucketsByDestinationID: [String: NativeWatchlistBucket]
    /// Plex destination IDs identify accounts, not Home users. Discard entries from another
    /// user even if the new user's refresh fails.
    public var identityScope: String?

    public init(
        version: Int = currentVersion,
        bucketsByDestinationID: [String: NativeWatchlistBucket] = [:],
        identityScope: String? = nil
    ) {
        self.version = version
        self.bucketsByDestinationID = bucketsByDestinationID
        self.identityScope = identityScope
    }

    public func scoped(to scope: String) -> Self {
        guard identityScope == scope else {
            return NativeWatchlistView(identityScope: scope)
        }
        return self
    }

    public func scoped(
        to scope: String,
        destinationIdentityScopes: [String: String],
        legacyValidatedDestinationIDs: Set<String> = []
    ) -> Self {
        var result = self
        let legacyAggregateScopeMatches = identityScope == scope
        for (destinationID, bucket) in bucketsByDestinationID {
            guard let expectedScope =
                    destinationIdentityScopes[destinationID] else {
                result.bucketsByDestinationID[destinationID] = nil
                continue
            }
            if let bucketScope = bucket.identityScope {
                if bucketScope != expectedScope {
                    result.bucketsByDestinationID[destinationID] = nil
                }
            } else if !legacyAggregateScopeMatches
                        || !legacyValidatedDestinationIDs.contains(destinationID) {
                result.bucketsByDestinationID[destinationID] = nil
            } else {
                var migrated = bucket
                migrated.identityScope = expectedScope
                result.bucketsByDestinationID[destinationID] = migrated
            }
        }
        result.identityScope = scope
        return result
    }

    public static let empty = Self()

    public func bucket(
        for destinationID: WatchlistDestinationID
    ) -> NativeWatchlistBucket? {
        bucketsByDestinationID[destinationID.rawValue]
    }

    public mutating func applySuccess(
        destinationID: WatchlistDestinationID,
        entries: [NativeWatchlistEntry],
        identityScope: String? = nil,
        at date: Date = Date()
    ) {
        bucketsByDestinationID[destinationID.rawValue] = NativeWatchlistBucket(
            entries: entries,
            lastSuccessfulReadAt: date,
            identityScope: identityScope,
            isStale: false
        )
    }

    public mutating func applyFailure(
        destinationID: WatchlistDestinationID,
        identityScope: String? = nil
    ) {
        guard var bucket = bucketsByDestinationID[destinationID.rawValue] else {
            return
        }
        if let identityScope,
           bucket.identityScope != identityScope {
            bucketsByDestinationID[destinationID.rawValue] = nil
            return
        }
        guard !bucket.isStale else { return }
        bucket.isStale = true
        bucketsByDestinationID[destinationID.rawValue] = bucket
    }

    public mutating func discardCachedEntries(
        for destinationID: WatchlistDestinationID,
        unlessIdentityScopeMatches identityScope: String
    ) {
        guard let bucket = bucketsByDestinationID[destinationID.rawValue],
              bucket.identityScope != identityScope else {
            return
        }
        bucketsByDestinationID[destinationID.rawValue] = nil
    }

    public mutating func retainOnly(
        destinationIDs: Set<WatchlistDestinationID>
    ) {
        let keep = Set(destinationIDs.map(\.rawValue))
        bucketsByDestinationID = bucketsByDestinationID.filter {
            keep.contains($0.key)
        }
    }
}

public protocol NativeWatchlistViewStoring: Sendable {
    func load() throws -> NativeWatchlistView
    func save(_ view: NativeWatchlistView) throws
    func destructiveRemove() throws
}

public final class InMemoryNativeWatchlistViewStore:
    NativeWatchlistViewStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var value: NativeWatchlistView

    public init(_ value: NativeWatchlistView = .empty) {
        self.value = value
    }

    public func load() throws -> NativeWatchlistView {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    public func save(_ view: NativeWatchlistView) throws {
        lock.lock()
        defer { lock.unlock() }
        value = view
    }

    public func destructiveRemove() throws {
        lock.lock()
        defer { lock.unlock() }
        value = .empty
    }
}

public final class AtomicNativeWatchlistViewStore:
    NativeWatchlistViewStoring, @unchecked Sendable {
    private let fileManager: FileManager
    public let fileURL: URL
    private let lock = NSLock()

    public init(
        directoryURL: URL,
        profileID: String,
        fileManager: FileManager = .default
    ) throws {
        guard !profileID.isEmpty,
              profileID == profileID.trimmingCharacters(
                in: .whitespacesAndNewlines
              )
        else { throw DurableLocalStateError.invalidKey }
        self.fileManager = fileManager
        let encoded = Data(profileID.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        fileURL = directoryURL
            .appendingPathComponent("v1", isDirectory: true)
            .appendingPathComponent(encoded, isDirectory: true)
            .appendingPathComponent("native-view.json")
    }

    public func load() throws -> NativeWatchlistView {
        lock.lock()
        defer { lock.unlock() }
        guard fileManager.fileExists(atPath: fileURL.path) else { return .empty }
        guard let data = try? Data(
            contentsOf: fileURL,
            options: [.mappedIfSafe]
        ), let value = try? JSONDecoder().decode(
            NativeWatchlistView.self,
            from: data
        ), value.version == NativeWatchlistView.currentVersion else {
            try fileManager.removeItem(at: fileURL)
            return .empty
        }
        // Older Plex artwork URLs can hide credentials inside a nested transcoder URL.
        // Rewrite sanitized bytes immediately rather than waiting for a successful refresh.
        if let cleaned = CanonicalJSON.encode(value), cleaned != data {
            do {
                try fileManager.createDirectory(
                    at: fileURL.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                try cleaned.write(to: fileURL, options: [.atomic])
            } catch {
                try? fileManager.removeItem(at: fileURL)
                throw error
            }
        }
        return value
    }

    public func save(_ view: NativeWatchlistView) throws {
        lock.lock()
        defer { lock.unlock() }
        guard let data = CanonicalJSON.encode(view) else {
            throw DurableLocalStateError.malformedPayload
        }
        try fileManager.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try data.write(to: fileURL, options: [.atomic])
    }

    public func destructiveRemove() throws {
        lock.lock()
        defer { lock.unlock() }
        if fileManager.fileExists(atPath: fileURL.path) {
            try fileManager.removeItem(at: fileURL)
        }
    }
}
