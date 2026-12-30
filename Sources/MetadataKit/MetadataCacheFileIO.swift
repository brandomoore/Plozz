import Foundation
import CoreNetworking

final class MetadataCacheFileIO: @unchecked Sendable {
    static let queueLabel = "com.plozz.metadatakit.metadata-cache-io"

    static let queueMarker = DispatchSpecificKey<Bool>()

    struct LoadResult: Sendable {
        var entries: [String: MetadataDiskCache.Entry]
        var byteCount: Int
        var wasOversized: Bool
    }

    struct WriteResult: Sendable {
        var evicted: [String]
        var didWrite: Bool
        var wholeMapEncodeCount: Int
    }

    private let queue = DispatchQueue(label: MetadataCacheFileIO.queueLabel)
    private let fileIO: any MetadataDiskCache.FileIO
    private let coding: any MetadataDiskCache.Coding
    private let policy: MetadataCacheBudgetPolicy
    private var lastWrittenRevision = Int.min

    init(
        fileIO: any MetadataDiskCache.FileIO,
        coding: any MetadataDiskCache.Coding,
        policy: MetadataCacheBudgetPolicy = MetadataCacheBudgetPolicy()
    ) {
        self.fileIO = fileIO
        self.coding = coding
        self.policy = policy
        queue.setSpecific(key: Self.queueMarker, value: true)
    }

    func firstLoad(
        directory: URL?,
        fileURL: URL?,
        currentFileName: String,
        filePrefix: String,
        maxBytes: Int,
        now: Date = Date()
    ) async -> LoadResult {
        await withCheckedContinuation { continuation in
            queue.async {
                if let directory {
                    self.fileIO.removeSupersededCaches(
                        in: directory,
                        currentFileName: currentFileName,
                        filePrefix: filePrefix
                    )
                }
                guard let fileURL,
                      let data = self.fileIO.read(from: fileURL),
                      let decoded = self.coding.decode(data) else {
                    continuation.resume(returning: LoadResult(entries: [:], byteCount: 0, wasOversized: false))
                    return
                }
                let fresh = decoded.filter { $0.value.expires > now }
                continuation.resume(returning: LoadResult(
                    entries: fresh,
                    byteCount: data.count,
                    wasOversized: data.count > maxBytes
                ))
            }
        }
    }

    func write(
        snapshot: [String: MetadataDiskCache.Entry],
        revision: Int,
        fileURL: URL,
        maxBytes: Int
    ) async -> WriteResult {
        await withCheckedContinuation { continuation in
            queue.async {
                guard revision >= self.lastWrittenRevision else {
                    continuation.resume(returning: WriteResult(evicted: [], didWrite: false, wholeMapEncodeCount: 0))
                    return
                }
                let (data, evicted, encodeCount) = self.encodeToBudget(snapshot, maxBytes: maxBytes)
                guard let data else {
                    PlozzLog.app.error("Artwork cache snapshot could not be encoded")
                    continuation.resume(returning: WriteResult(evicted: [], didWrite: false, wholeMapEncodeCount: encodeCount))
                    return
                }
                do {
                    try self.fileIO.write(data, to: fileURL)
                } catch {
                    PlozzLog.app.error("Artwork cache write failed (code \((error as NSError).code))")
                    continuation.resume(returning: WriteResult(evicted: evicted, didWrite: false, wholeMapEncodeCount: encodeCount))
                    return
                }
                self.lastWrittenRevision = revision
                continuation.resume(returning: WriteResult(evicted: evicted, didWrite: true, wholeMapEncodeCount: encodeCount))
            }
        }
    }

    func byteSize(of snapshot: [String: MetadataDiskCache.Entry]) async -> Int {
        await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: self.coding.encode(snapshot)?.count ?? 0)
            }
        }
    }

    // MARK: - Budget pruning (queue-confined)

    private func encodeToBudget(
        _ entries: [String: MetadataDiskCache.Entry],
        maxBytes: Int
    ) -> (Data?, [String], Int) {
        var encodeCount = 0
        guard var data = encode(entries, &encodeCount) else { return (nil, [], encodeCount) }
        guard data.count > maxBytes else { return (data, [], encodeCount) }

        var survivors = entries
        var evicted = Set(policy.evictionKeys(sized(entries), maxBytes: maxBytes))
        for key in evicted { survivors[key] = nil }
        guard let selected = encode(survivors, &encodeCount) else { return (nil, Array(evicted), encodeCount) }
        data = selected

        if data.count > maxBytes && !survivors.isEmpty {
            let survivorSized = sized(survivors)
            let estimatedTotal = max(1, survivorSized.reduce(0) { $0 + $1.estimatedSize })
            let scale = Double(data.count) / Double(estimatedTotal)
            let rescaled = survivorSized.map {
                MetadataCacheBudgetPolicy.SizedEntry(
                    key: $0.key,
                    expires: $0.expires,
                    estimatedSize: Int((Double($0.estimatedSize) * scale).rounded(.up)) + 1
                )
            }
            let extra = policy.evictionKeys(rescaled, maxBytes: maxBytes)
            for key in extra {
                survivors[key] = nil
                evicted.insert(key)
            }
            if let corrected = encode(survivors, &encodeCount) { data = corrected }
        }
        return (data, Array(evicted), encodeCount)
    }

    private func sized(_ entries: [String: MetadataDiskCache.Entry]) -> [MetadataCacheBudgetPolicy.SizedEntry] {
        entries.map { key, entry in
            MetadataCacheBudgetPolicy.SizedEntry(
                key: key,
                expires: entry.expires,
                estimatedSize: Self.estimatedSize(key: key, entry: entry)
            )
        }
    }

    private func encode(_ entries: [String: MetadataDiskCache.Entry], _ count: inout Int) -> Data? {
        count += 1
        return coding.encode(entries)
    }

    static func estimatedSize(key: String, entry: MetadataDiskCache.Entry) -> Int {
        key.utf8.count + (entry.url?.utf8.count ?? 0) + 48
    }
}
