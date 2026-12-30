import Foundation
import CoreModels

actor LyricsMemoCache {
    static let shared = LyricsMemoCache()

    private var entries: [String: Lyrics?] = [:]
    private var order: [String] = []
    private let limit = 64

    func value(for key: String) -> Lyrics?? {
        guard let entry = entries[key] else { return nil }
        return .some(entry)
    }

    func set(_ value: Lyrics?, for key: String) {
        if entries[key] == nil {
            order.append(key)
            if order.count > limit, let evicted = order.first {
                order.removeFirst()
                entries.removeValue(forKey: evicted)
            }
        }
        entries[key] = value
    }
}

public actor LyricsDiskCache {
    public static let shared = LyricsDiskCache()

    private struct Entry: Codable {
        let lyrics: Lyrics?
        let lastChecked: Date
    }

    private var entries: [String: Entry] = [:]
    private let fileURL: URL?
    private var loaded = false
    private var dirty = false
    private var persistTask: Task<Void, Never>?

    private static let cacheFileName = "plozz-lyrics-cache-v5.json"
    private static let cacheFilePrefix = "plozz-lyrics-cache"

    public init(directory: URL? = LyricsDiskCache.defaultDirectory()) {
        self.fileURL = directory?.appendingPathComponent(Self.cacheFileName)
        if let directory { Self.removeSupersededCaches(in: directory) }
    }

    /// Outer nil means a cache miss. An inner nil records a completed lookup that found no
    /// lyrics.
    public func cached(_ key: String) -> Lyrics?? {
        loadIfNeeded()
        guard let entry = entries[key] else { return nil }
        return .some(entry.lyrics)
    }

    public func entryAge(_ key: String) -> TimeInterval? {
        loadIfNeeded()
        guard let entry = entries[key] else { return nil }
        return Date().timeIntervalSince(entry.lastChecked)
    }

    public func store(_ lyrics: Lyrics?, for key: String) {
        loadIfNeeded()
        entries[key] = Entry(lyrics: lyrics, lastChecked: Date())
        dirty = true
        schedulePersist()
    }

    public func touch(_ key: String) {
        loadIfNeeded()
        guard let entry = entries[key] else { return }
        entries[key] = Entry(lyrics: entry.lyrics, lastChecked: Date())
        dirty = true
        schedulePersist()
    }

    private func loadIfNeeded() {
        guard !loaded else { return }
        loaded = true
        guard let fileURL,
              let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([String: Entry].self, from: data) else {
            return
        }
        entries = decoded
    }

    private func schedulePersist() {
        guard dirty else { return }
        persistTask?.cancel()
        persistTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            await self?.persist()
        }
    }

    private func persist() {
        guard dirty, let fileURL else { return }
        dirty = false
        guard let data = try? JSONEncoder().encode(entries) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }

    private static func removeSupersededCaches(in directory: URL) {
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil
        ) else { return }
        for file in files where file.lastPathComponent != cacheFileName
            && file.lastPathComponent.hasPrefix(cacheFilePrefix)
            && file.pathExtension == "json" {
            try? FileManager.default.removeItem(at: file)
        }
    }

    public static func defaultDirectory() -> URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
    }
}

func isExplicitlyInstrumental(title: String) -> Bool {   // l10n:content — track title used for lyric matching
    let pattern = "(?i)[\\(\\[\\-–—]\\s*(instrumental|karaoke|backing\\s+track|score\\s+version|instrumental\\s+version|karaoke\\s+version)\\s*[\\)\\]]?\\s*$"
    return title.range(of: pattern, options: .regularExpression) != nil
}
