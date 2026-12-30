import CoreNetworking
import Foundation

/// Cards pin their artwork on first paint, before the asynchronous metadata cache can answer. The
/// initial lookup must be synchronous.
@MainActor
public final class TextlessBackdropIndex {
    public static let sharedIndex = TextlessBackdropIndex()

    private static let maximumAge: TimeInterval = 14 * 24 * 60 * 60
    private static let maximumEntries = 400

    private struct Entry: Codable, Sendable {
        var url: String?
        var stored: Date
    }

    private let fileURL: URL
    private let fileManager: FileManager
    private let writeData: @Sendable (Data, URL) throws -> Void
    private let writeQueue = DispatchQueue(label: "com.plozz.textless-backdrop-index", qos: .utility)
    private var entries: [String: Entry] = [:]
    private var loaded = false
    private var needsWrite = false
    private var writeTask: Task<Void, Never>?
    private var writeError: (any Error)?

    public convenience init(directory: URL? = nil, fileManager: FileManager = .default) {
        self.init(directory: directory, fileManager: fileManager, writeData: {
            try $0.write(to: $1, options: .atomic)
        })
    }

    init(
        directory: URL?, fileManager: FileManager = .default,
        writeData: @escaping @Sendable (Data, URL) throws -> Void
    ) {
        self.fileManager = fileManager
        self.writeData = writeData
        let base = directory ?? fileManager.urls(for: .cachesDirectory, in: .userDomainMask)
            .first!
            .appendingPathComponent("plozz-textless-backdrops", isDirectory: true)
        self.fileURL = base.appendingPathComponent("index.json", isDirectory: false)
    }

    func load() -> [String: TextlessBackdropStore.Outcome] {
        loadIfNeeded()
        let cutoff = Date().addingTimeInterval(-Self.maximumAge)
        return entries.reduce(into: [:]) { result, element in
            let (key, entry) = element
            guard entry.stored > cutoff else { return }
            if let raw = entry.url {
                guard let url = URL(string: raw) else { return }
                result[key] = .available(url)
            } else {
                result[key] = TextlessBackdropStore.Outcome.none
            }
        }
    }

    func save(_ outcome: TextlessBackdropStore.Outcome, for key: String) {
        loadIfNeeded()
        switch outcome {
        case .available(let url): entries[key] = Entry(url: url.absoluteString, stored: Date())
        case .none: entries[key] = Entry(url: nil, stored: Date())
        }
        scheduleWrite()
    }

    private func loadIfNeeded() {
        guard !loaded else { return }
        loaded = true
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([String: Entry].self, from: data)
        else { return }
        entries = decoded
    }

    private func scheduleWrite() {
        needsWrite = true
        guard writeTask == nil else { return }
        writeTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { writeTask = nil }
            while needsWrite {
                needsWrite = false
                trimEntries()
                do {
                    try await persist(entries)
                    writeError = nil
                } catch {
                    needsWrite = true
                    writeError = error
                    PlozzLog.networking.error("Textless artwork index write failed (code \((error as NSError).code))")
                    break
                }
            }
        }
    }

    private func trimEntries() {
        if entries.count > Self.maximumEntries {
            let keep = entries.sorted { $0.value.stored > $1.value.stored }
                .prefix(Self.maximumEntries)
            entries = Dictionary(uniqueKeysWithValues: keep.map { ($0.key, $0.value) })
        }
    }

    private func persist(_ snapshot: [String: Entry]) async throws {
        let fileURL = fileURL
        let fileManager = fileManager
        let writeData = writeData
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            writeQueue.async {
                do {
                    let data = try JSONEncoder().encode(snapshot)
                    try fileManager.createDirectory(
                        at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true
                    )
                    try writeData(data, fileURL)
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    func flushForTesting() async throws {
        if needsWrite { scheduleWrite() }
        await writeTask?.value
        if let writeError { throw writeError }
    }
}
