import CoreModels
import Foundation

/// Jellyfin has no native Next Up exclusion. Store only the excluded episode
/// and its play timestamp, never a copy of the server's watch history.
struct JellyfinHomeDismissals: Sendable {
    struct Snapshot: DurableLocalStateValue {
        static let durableLocalStateSchemaID = "com.plozz.jellyfin-home-dismissals.v1"
        var dates: [String: Date] = [:]

        func admits(_ item: BaseItemDto) -> Bool {
            guard let date = dates[item.Id] else { return true }
            return (JellyfinProvider.parseDate(item.UserData?.LastPlayedDate) ?? .distantPast) > date
        }

        func fetchLimit(_ limit: Int) -> Int {
            limit > Int.max - dates.count ? .max : limit + dates.count
        }
    }

    let context: LocalMediaContext
    let session: UserSession
    let store: DurableLocalStateStore
    private static let lock = NSLock()

    private var key: DurableLocalStateKey {
        get throws {
            let viewer = [session.server.id, session.userID].map { Data($0.utf8).base64EncodedString() }.joined(separator: ":")
            return try DurableLocalStateKey(collection: .localMediaWatch,
                scope: .source(profileID: context.profileID, sourceID: context.accountID),
                recordID: "jellyfin-home:\(viewer)")
        }
    }

    func snapshot() throws -> Snapshot { try store.load(for: key) ?? Snapshot() }

    func hide(_ id: String, asOf date: Date) throws {
        try Self.lock.withLock {
            var snapshot = try snapshot()
            snapshot.dates[id] = max(date, snapshot.dates[id] ?? .distantPast)
            try store.save(snapshot, for: key)
        }
    }
}
