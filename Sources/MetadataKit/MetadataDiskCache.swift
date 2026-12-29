import Foundation

/// Persistent, on-disk cache of *resolved artwork URLs* (not image bytes — those
/// stay in `URLCache`/`ArtworkImageCache`).
///
/// Why this matters for scale: a resolved URL is the expensive part (a title
/// search + an images lookup, 1–2 third-party API calls). Caching the *result*
/// across app launches means a user's library is enriched with a small one-time
/// burst of calls, then effectively zero — so even the per-IP keyless APIs are
/// touched lightly, and the optional TMDb proxy sees almost no upstream traffic.
///
/// Negative results are cached too (with a shorter TTL) so a title nothing could
/// resolve isn't re-queried on every scroll.
public actor MetadataDiskCache {
    public static let shared = MetadataDiskCache()

    struct Entry: Codable, Sendable {
        /// `nil` is a remembered negative result.
        let url: String?
        let expires: Date
        /// Actor-local: entries loaded from disk predate every write in this instance.
        var storedRevision = 0

        private enum CodingKeys: String, CodingKey { case url, expires }
    }

    protocol FileIO: Sendable {
        func removeSupersededCaches(
            in directory: URL,
            currentFileName: String,
            filePrefix: String
        )
        func read(from url: URL) -> Data?
        func write(_ data: Data, to url: URL) throws
    }

    protocol Coding: Sendable {
        func decode(_ data: Data) -> [String: Entry]?
        func encode(_ entries: [String: Entry]) -> Data?
    }

    private struct FoundationFileIO: FileIO {
        func removeSupersededCaches(
            in directory: URL,
            currentFileName: String,
            filePrefix: String
        ) {
            guard let files = try? FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: nil
            ) else { return }
            for file in files where file.lastPathComponent != currentFileName
                && file.lastPathComponent.hasPrefix(filePrefix)
                && file.pathExtension == "json" {
                try? FileManager.default.removeItem(at: file)
            }
        }

        func read(from url: URL) -> Data? {
            try? Data(contentsOf: url)
        }

        func write(_ data: Data, to url: URL) throws {
            try data.write(to: url, options: .atomic)
        }
    }

    private struct JSONCoding: Coding {
        func decode(_ data: Data) -> [String: Entry]? {
            try? JSONDecoder().decode([String: Entry].self, from: data)
        }

        func encode(_ entries: [String: Entry]) -> Data? {
            try? JSONEncoder().encode(entries)
        }
    }

    private var entries: [String: Entry] = [:]
    private let directory: URL?
    private let fileURL: URL?
    private let positiveTTL: TimeInterval
    private let negativeTTL: TimeInterval
    /// User-adjustable byte budget (Step 6). A `var` so `setMaxBytes(_:)` can lower
    /// or raise it at runtime and trigger an immediate eviction pass; the write path
    /// prunes the serialized map to this value atomically on the IO queue.
    private(set) var maxBytes: Int
    private let io: MetadataCacheFileIO
    private var loaded = false
    /// The single in-flight initial load. Concurrent `cached`/`store` callers all
    /// await this one task and its result is applied to the actor exactly once.
    private var loadTask: Task<MetadataCacheFileIO.LoadResult, Never>?
    /// Monotonically increasing revision shared by entries and the snapshots that include them.
    private var revision = 0
    /// Returns the revision attempted, even if persistence failed.
    private var writer: Task<Int, Never>?
    private var scheduledWrite: Task<Void, Never>?
    private var persistedRevision = 0

    /// The on-disk cache filename carries a schema version. **Bump this whenever
    /// the provider set or chain order changes**: resolved URLs (including
    /// remembered *negatives*, which have only a 3-day TTL) are keyed without any
    /// provider fingerprint, so a device that cached `nil` for a hero/logo before a
    /// new provider existed would otherwise keep showing nothing until the entry
    /// expired. A version bump starts a fresh file, giving the new providers a
    /// clean shot immediately on every device. (v2: added keyless Wikidata +
    /// Wikipedia artwork providers. v3: added the bundled TheTVDB backdrop + poster
    /// tiers to the hero/poster chains — without this bump, negatives cached before
    /// TheTVDB existed would suppress it for up to the 3-day negative TTL. v4:
    /// posters resolve through a stamped TMDb id instead of a title search, so
    /// every title whose name or year did not match — anything carrying a season
    /// suffix, in particular — has a cached negative that predates the fix.)
    /// Exposed so tests assert against the version actually in use rather than
    /// duplicating the literal — a bump is a routine part of changing artwork
    /// resolution and should not require editing tests that aren't about naming.
    public static let cacheFileName = "plozz-metadata-cache-v5.json"
    /// Matches every versioned cache file (current and superseded) so a bump can
    /// delete its predecessors instead of orphaning them on disk.
    private static let cacheFilePrefix = "plozz-metadata-cache"

    public init(
        directory: URL? = MetadataDiskCache.defaultDirectory(),
        positiveTTL: TimeInterval = 60 * 60 * 24 * 30,
        negativeTTL: TimeInterval = 60 * 60 * 24 * 3,
        maxBytes: Int = 16 * 1024 * 1024
    ) {
        self.directory = directory
        self.fileURL = directory?.appendingPathComponent(Self.cacheFileName)
        self.positiveTTL = positiveTTL
        self.negativeTTL = negativeTTL
        self.maxBytes = max(0, maxBytes)
        self.io = MetadataCacheFileIO(fileIO: FoundationFileIO(), coding: JSONCoding())
    }

    init(
        directory: URL?,
        positiveTTL: TimeInterval = 60 * 60 * 24 * 30,
        negativeTTL: TimeInterval = 60 * 60 * 24 * 3,
        maxBytes: Int = 16 * 1024 * 1024,
        fileIO: any FileIO,
        coding: any Coding
    ) {
        self.directory = directory
        self.fileURL = directory?.appendingPathComponent(Self.cacheFileName)
        self.positiveTTL = positiveTTL
        self.negativeTTL = negativeTTL
        self.maxBytes = max(0, maxBytes)
        self.io = MetadataCacheFileIO(fileIO: fileIO, coding: coding)
    }

    /// Looks up a cached result for `key`.
    /// - Returns: `.some(url)` for a fresh positive hit, `.some(nil)` for a fresh
    ///   remembered negative, and `nil` when there is no fresh entry (caller should
    ///   resolve from the network).
    public func cached(_ key: String) async -> URL?? {
        await loadIfNeeded()
        guard let entry = entries[key], entry.expires > Date() else { return nil }
        guard let raw = entry.url else { return .some(nil) }
        return .some(URL(string: raw))
    }

    /// Stores a resolved result (positive or negative) for `key`.
    public func store(_ url: URL?, for key: String) async {
        await storeForLookup(url, for: key)
        await flush()
    }

    /// Make a reproducible provider answer available now. Persistence may finish
    /// after the artwork is presented; a subsequent launch can refetch if interrupted.
    func storeForLookup(_ url: URL?, for key: String) async {
        await loadIfNeeded()
        // Providers also return nil when a card disappears or another source wins.
        // Cancellation is not evidence that the artwork is missing.
        guard url != nil || !Task.isCancelled else { return }
        let ttl = url == nil ? negativeTTL : positiveTTL
        revision += 1
        entries[key] = Entry(url: url?.absoluteString, expires: Date().addingTimeInterval(ttl), storedRevision: revision)
        scheduleLookupWrite()
    }

    /// The current serialized size of the cache in bytes (Step 6 diagnostics). It
    /// encodes the live snapshot on the IO queue — the same encoder the write path
    /// uses — so the number matches what the on-disk file would occupy right now.
    public func currentByteSize() async -> Int {
        await loadIfNeeded()
        return await io.byteSize(of: entries)
    }

    /// Applies a new user-chosen byte budget and immediately evicts down to it.
    ///
    /// The eviction happens atomically on the serial IO queue via the normal write
    /// path (oldest-expiring first — idempotent), and any evicted keys are
    /// reconciled back into the in-memory map, so a lowered budget takes effect at
    /// once rather than waiting for the next `store`.
    public func setMaxBytes(_ bytes: Int) async {
        await loadIfNeeded()
        maxBytes = max(0, bytes)
        revision += 1
        await flush()
    }

    /// Drops every cached entry and persists the empty map (Step 6 "Clear cache
    /// now"). Distinct from a budget change: it removes all data regardless of size.
    public func clear() async {
        await loadIfNeeded()
        entries = [:]
        revision += 1
        await flush()
    }

    /// Performs (or joins) the one-time load off the actor executor. Cleanup and
    /// the current-file read happen on the I/O queue; the decoded result is
    /// applied to actor state exactly once even under concurrent callers.
    private func loadIfNeeded() async {
        if loaded { return }
        let task: Task<MetadataCacheFileIO.LoadResult, Never>
        if let existing = loadTask {
            task = existing
        } else {
            let io = self.io
            let directory = self.directory
            let fileURL = self.fileURL
            let maxBytes = self.maxBytes
            let name = Self.cacheFileName
            let prefix = Self.cacheFilePrefix
            task = Task {
                await io.firstLoad(
                    directory: directory,
                    fileURL: fileURL,
                    currentFileName: name,
                    filePrefix: prefix,
                    maxBytes: maxBytes
                )
            }
            loadTask = task
        }
        let result = await task.value
        guard !loaded else { return }
        loaded = true
        loadTask = nil
        entries = result.entries
        // An oversized legacy file is pruned once, immediately after load.
        if result.wasOversized {
            revision += 1
            await flush()
        }
    }

    // A fixed window from the first lookup batches artwork bursts without
    // starving eviction during continuous browsing. Explicit flushes bypass it.
    private func scheduleLookupWrite() {
        guard fileURL != nil, writer == nil, scheduledWrite == nil else { return }
        scheduledWrite = Task(priority: .utility) {
            do { try await Task.sleep(for: .milliseconds(250)) }
            catch { return }
            guard !Task.isCancelled else { return }
            scheduledWrite = nil
            startWriterIfNeeded()
        }
    }

    private func startWriterIfNeeded() {
        guard let fileURL, writer == nil, persistedRevision < revision else { return }
        writer = Task(priority: .utility) { await writeLatest(to: fileURL) }
    }

    /// Wait for one attempt covering the mutations present on entry. A later
    /// flush can retry a failed snapshot without requiring another mutation.
    func flush() async {
        let target = revision
        while persistedRevision < target {
            scheduledWrite?.cancel()
            scheduledWrite = nil
            startWriterIfNeeded()
            guard let writer else { return }
            if await writer.value >= target { return }
        }
    }

    private func writeLatest(to fileURL: URL) async -> Int {
        let rev = revision
        let budget = maxBytes
        let result = await io.write(
            snapshot: entries,
            revision: rev,
            fileURL: fileURL,
            maxBytes: budget
        )
        if maxBytes == budget {
            for key in result.evicted {
                guard let entry = entries[key], entry.storedRevision <= rev else { continue }
                entries.removeValue(forKey: key)
            }
        }
        if result.didWrite { persistedRevision = rev }
        writer = nil
        if revision > rev { scheduleLookupWrite() }
        return rev
    }

    public static func defaultDirectory() -> URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
    }
}
