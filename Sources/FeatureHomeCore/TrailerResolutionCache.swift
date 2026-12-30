import Foundation

public final class TrailerResolutionCache: @unchecked Sendable {
    public enum Outcome: Equatable, Codable {
        case working(String)
        case none
    }

    public static let shared = TrailerResolutionCache(directory: TrailerResolutionCache.defaultDirectory())

    private struct Entry: Codable {
        let outcome: Outcome
        let expires: Date
    }

    private let lock = NSLock()
    private var store: [String: Entry] = [:]
    private let fileURL: URL?
    private let ttl: TimeInterval
    private var loaded = false

    private static let cacheFileName = "plozz-trailer-links-v2.json"

    public init() {
        self.fileURL = nil
        self.ttl = 60 * 60 * 24 * 30
    }

    public init(directory: URL?, ttl: TimeInterval = 60 * 60 * 24 * 30) {
        self.fileURL = directory?.appendingPathComponent(Self.cacheFileName)
        self.ttl = ttl
    }

    public func outcome(for itemID: String) -> Outcome? {
        lock.lock(); defer { lock.unlock() }
        loadIfNeeded()
        guard let entry = store[itemID], entry.expires > Date() else { return nil }
        return entry.outcome
    }

    public func record(_ outcome: Outcome, for itemID: String) {
        lock.lock()
        loadIfNeeded()
        let lifetime = outcome == .none ? min(ttl, 10 * 60) : ttl
        store[itemID] = Entry(outcome: outcome, expires: Date().addingTimeInterval(lifetime))
        let snapshot = store
        let url = fileURL
        lock.unlock()
        persist(snapshot, to: url)
    }

    public func reset(_ itemID: String) {
        lock.lock(); defer { lock.unlock() }
        loadIfNeeded()
        store[itemID] = nil
    }

    /// The caller must hold `lock` throughout this load.
    private func loadIfNeeded() {
        guard !loaded else { return }
        loaded = true
        guard let fileURL, let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([String: Entry].self, from: data) else {
            return
        }
        let now = Date()
        store = decoded.filter { $0.value.expires > now }
    }

    private func persist(_ snapshot: [String: Entry], to url: URL?) {
        guard let url, let data = try? JSONEncoder().encode(snapshot) else { return }
        DispatchQueue.global(qos: .utility).async {
            try? data.write(to: url, options: .atomic)
        }
    }

    public static func defaultDirectory() -> URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
    }
}
