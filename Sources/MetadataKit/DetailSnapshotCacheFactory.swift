import Foundation

@MainActor
public final class DetailSnapshotCacheFactory {
    private let baseDirectory: URL?
    private let makeCache: (URL?, String) -> DetailSnapshotCache
    private var caches: [String: DetailSnapshotCache] = [:]

    public init(baseDirectory: URL? = DetailSnapshotCache.defaultDirectory()) {
        self.baseDirectory = baseDirectory
        self.makeCache = { base, scope in
            DetailSnapshotCache(directory: base, scope: scope)
        }
    }

    init(
        baseDirectory: URL?,
        makeCache: @escaping (URL?, String) -> DetailSnapshotCache
    ) {
        self.baseDirectory = baseDirectory
        self.makeCache = makeCache
    }

    public func cache(for scope: DetailSnapshotCacheScope) -> DetailSnapshotCache {
        if let existing = caches[scope.directoryComponent] {
            return existing
        }
        let cache = makeCache(baseDirectory, scope.directoryComponent)
        caches[scope.directoryComponent] = cache
        return cache
    }
}
