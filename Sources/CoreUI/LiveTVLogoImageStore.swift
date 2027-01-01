import CryptoKit
import CoreModels
import Foundation
import ImageIO

public actor LiveTVLogoImageStore {
    public typealias Download = @Sendable (URL) async throws -> (Data, URLResponse)

    public static let defaultCapacityBytes = 200 * 1_024 * 1_024
    public static let maximumFileBytes = 12 * 1_024 * 1_024

    public static let shared = LiveTVLogoImageStore(
        directory: LiveTVLogoImageStore.defaultDirectory(), capacityBytes: defaultCapacityBytes
    )

    private let directory: URL
    private let capacityBytes: Int
    private let download: Download
    private let now: @Sendable () -> Date
    private var inFlight: [String: Task<Data?, Never>] = [:]
    private var totalBytes: Int?
    public private(set) var directoryScanCount = 0

    public init(
        directory: URL,
        capacityBytes: Int = LiveTVLogoImageStore.defaultCapacityBytes,
        download: @escaping Download = { try await ArtworkSession.data(from: $0) },
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.directory = directory
        self.capacityBytes = capacityBytes
        self.download = download
        self.now = now
    }

    public static func defaultDirectory() -> URL {
        let base = PlozzLocalStorage.baseDirectory()
        return base.appendingPathComponent("Plozz", isDirectory: true)
            .appendingPathComponent("LiveTVLogoImages", isDirectory: true)
    }

    public func data(for url: URL) async -> Data? {
        let name = Self.fileName(for: url)
        let file = directory.appendingPathComponent(name)
        if let stored = try? Data(contentsOf: file) {
            touch(file)
            return stored
        }
        if let running = inFlight[name] { return await running.value }
        let download = download
        let persists = Self.isStorable(url)
        let task = Task<Data?, Never> {
            guard let (data, response) = try? await download(url) else { return nil }
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) { return nil }
            guard Self.isImage(data) else { return nil }
            return data
        }
        inFlight[name] = task
        let result = await task.value
        inFlight[name] = nil
        if let result, persists, result.count <= Self.maximumFileBytes { store(result, at: file) }
        return result
    }

    public func storedBytes() -> Int {
        entries().reduce(0) { $0 + $1.size }
    }

    static func fileName(for url: URL) -> String {
        SHA256.hash(data: Data(url.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined() + ".logo"
    }

    private static func isStorable(_ url: URL) -> Bool {
        url.scheme == "https" || url.scheme == "http"
    }

    private static func isImage(_ data: Data) -> Bool {
        guard !data.isEmpty, let source = CGImageSourceCreateWithData(data as CFData, nil) else { return false }
        return CGImageSourceGetCount(source) > 0
    }

    private struct Entry {
        let url: URL
        let size: Int
        let used: Date
    }

    private func entries() -> [Entry] {
        directoryScanCount += 1
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: keys
        ) else { return [] }
        return urls.filter { $0.pathExtension == "logo" }.compactMap { url in
            guard let values = try? url.resourceValues(forKeys: Set(keys)) else { return nil }
            return Entry(url: url, size: values.fileSize ?? 0, used: values.contentModificationDate ?? .distantPast)
        }
    }

    private func store(_ data: Data, at file: URL) {
        if totalBytes == nil { totalBytes = entries().reduce(0) { $0 + $1.size } }
        let replaced = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int) ?? 0
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: file, options: .atomic)
            touch(file)
        } catch {
            return
        }
        totalBytes = (totalBytes ?? 0) - replaced + data.count
        evictIfOverCapacity(keeping: file)
    }

    private func touch(_ file: URL) {
        try? FileManager.default.setAttributes([.modificationDate: now()], ofItemAtPath: file.path)
    }

    private func evictIfOverCapacity(keeping file: URL) {
        guard let running = totalBytes, running > capacityBytes else { return }
        var all = entries()
        var total = all.reduce(0) { $0 + $1.size }
        let target = capacityBytes / 10 * 9
        all.sort { ($0.used, $0.url.lastPathComponent) < ($1.used, $1.url.lastPathComponent) }
        for entry in all where total > target && entry.url != file {
            if (try? FileManager.default.removeItem(at: entry.url)) != nil { total -= entry.size }
        }
        totalBytes = total
    }
}
