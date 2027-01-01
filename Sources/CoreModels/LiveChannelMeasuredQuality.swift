import Foundation
import os

public enum LiveChannelResolutionLabel: String, Codable, Equatable, Sendable {
    case ultraHD, fullHD, hd, sd

    public init(height: Int) {
        switch height {
        case 2_000...: self = .ultraHD
        case 1_000...: self = .fullHD
        case 700...: self = .hd
        default: self = .sd
        }
    }

    public init?(width: Int?, height: Int?) {
        guard let lines = PlaybackDiagnostics.effectiveResolutionLines(width: width, height: height) else { return nil }
        self.init(height: lines)
    }

    public var text: String {
        switch self {
        case .ultraHD: "4K"
        case .fullHD: "1080p"
        case .hd: "720p"
        case .sd: "SD"
        }
    }

    public var isUltraHD: Bool { self == .ultraHD }
}

public struct LiveChannelResolutionRecorder: Sendable {
    public static let settleSeconds: TimeInterval = 10

    private var start: Date?
    private var lastSample: (time: Date, height: Int)?
    private var held: [Int: TimeInterval] = [:]

    public init() {}

    public mutating func record(height: Int, at time: Date) {
        if start == nil { start = time }
        if let last = lastSample, last.height > 0 {
            let from = max(last.time, (start ?? time).addingTimeInterval(Self.settleSeconds))
            if time > from { held[last.height, default: 0] += time.timeIntervalSince(from) }
        }
        lastSample = (time, height)
    }

    public func steadyHeight(endingAt end: Date) -> Int? {
        var copy = self
        if let last = lastSample { copy.record(height: last.height, at: max(end, last.time)) }
        return copy.held.filter { $0.value > 0 }
            .max { ($0.value, $0.key) < ($1.value, $1.key) }?.key
    }
}

public final class LiveChannelMeasuredQualityStore: @unchecked Sendable {
    public static let playsKept = 5
    public static let maximumEntries = 10_000
    private static let version = 1
    private static let logger = Logger(subsystem: "com.plozz.app", category: "live-tv-quality")

    public static let shared = LiveChannelMeasuredQualityStore(fileURL: defaultFileURL(), asyncPersistence: true)

    private struct Document: Codable {
        var version = LiveChannelMeasuredQualityStore.version
        var plays: [String: [Int]] = [:]
        var certified4KAt: [String: Date]?
        var lastRecordedAt: [String: Date]?
    }

    private let fileURL: URL
    private let asyncPersistence: Bool
    private let persistQueue = DispatchQueue(label: "com.plozz.liveTV.measuredQuality.persist", qos: .utility)
    private let lock = NSLock()
    private var document = Document()
    private var writeScheduled = false
    private var lastWrite: ContinuousClock.Instant?
    private let minimumWriteInterval: Duration
    private let maximumEntries: Int

    public init(
        fileURL: URL,
        asyncPersistence: Bool = false,
        minimumWriteInterval: Duration = .seconds(30),
        maximumEntries: Int = LiveChannelMeasuredQualityStore.maximumEntries
    ) {
        self.fileURL = fileURL
        self.asyncPersistence = asyncPersistence
        self.minimumWriteInterval = minimumWriteInterval
        self.maximumEntries = max(1, maximumEntries)
        if let data = try? Data(contentsOf: fileURL), let stored = try? JSONDecoder().decode(Document.self, from: data),
           stored.version == Self.version {
            document = stored
            _ = Self.pruneIfNeeded(&document, limit: self.maximumEntries)
        }
    }

    public static func defaultFileURL(fileManager: FileManager = .default) -> URL {
        let base = PlozzLocalStorage.baseDirectory(fileManager: fileManager)
        return base.appendingPathComponent("Plozz", isDirectory: true).appendingPathComponent("LiveTVQuality", isDirectory: true)
            .appendingPathComponent("measured.json")
    }

    private static func key(_ sourceID: String, _ channelID: String) -> String { "\(sourceID)|\(channelID)" }

    public var entryCount: Int { lock.withLock { document.plays.count } }

    public func record(width: Int?, height: Int?, sourceID: String, channelID: String, at date: Date = Date()) {
        guard let lines = PlaybackDiagnostics.effectiveResolutionLines(width: width, height: height) else { return }
        record(height: lines, sourceID: sourceID, channelID: channelID, at: date)
    }

    public func record(height: Int, sourceID: String, channelID: String, at date: Date = Date()) {
        guard height > 0 else { return }
        let delay: Duration? = lock.withLock {
            let k = Self.key(sourceID, channelID)
            let before = document.plays[k, default: []]
            let plays = Array((before + [height]).suffix(Self.playsKept))
            document.plays[k] = plays
            var timestamps = document.lastRecordedAt ?? [:]
            timestamps[k] = date
            document.lastRecordedAt = timestamps
            var changed = plays != before
            if LiveChannelResolutionLabel(height: height).isUltraHD {
                var certified = document.certified4KAt ?? [:]
                if certified[k] == nil {
                    certified[k] = date
                    document.certified4KAt = certified
                    changed = true
                }
            }
            if Self.pruneIfNeeded(&document, limit: maximumEntries) { changed = true }
            guard changed, !writeScheduled else { return nil }
            writeScheduled = true
            let sinceLast = lastWrite.map { $0.duration(to: .now) } ?? minimumWriteInterval
            return max(.seconds(1), minimumWriteInterval - sinceLast)
        }
        guard let delay else { return }
        if asyncPersistence {
            LiveTVTimer.after(seconds: delay / .seconds(1), on: persistQueue) { [self] in persist() }
        } else {
            persist()
        }
    }

    public func prune(keepingSourceIDs activeSources: Set<String>) {
        let shouldWrite: Bool = lock.withLock {
            let beforePlays = document.plays.count
            let beforeCertified = document.certified4KAt?.count ?? 0
            let matchesActive: (String) -> Bool = { key in
                guard let separator = key.firstIndex(of: "|") else { return false }
                return activeSources.contains(String(key[..<separator]))
            }
            document.plays = document.plays.filter { matchesActive($0.key) }
            if let certified = document.certified4KAt {
                let kept = certified.filter { matchesActive($0.key) }
                document.certified4KAt = kept.isEmpty ? nil : kept
            }
            if let timestamps = document.lastRecordedAt {
                let kept = timestamps.filter { document.plays[$0.key] != nil }
                document.lastRecordedAt = kept.isEmpty ? nil : kept
            }
            let changed = document.plays.count != beforePlays
                || (document.certified4KAt?.count ?? 0) != beforeCertified
            guard changed, !writeScheduled else { return false }
            writeScheduled = true
            return true
        }
        guard shouldWrite else { return }
        if asyncPersistence {
            persistQueue.async { [self] in persist() }
        } else {
            persist()
        }
    }

    private static func pruneIfNeeded(_ document: inout Document, limit: Int) -> Bool {
        var pruned = false
        if document.plays.count > limit {
            let overflow = document.plays.count - limit
            let timestamps = document.lastRecordedAt ?? [:]
            let victims = document.plays.keys.sorted { lhs, rhs in
                let leftDate = timestamps[lhs] ?? .distantPast
                let rightDate = timestamps[rhs] ?? .distantPast
                return leftDate != rightDate ? leftDate < rightDate : lhs < rhs
            }.prefix(overflow)
            for key in victims {
                document.plays.removeValue(forKey: key)
                document.lastRecordedAt?.removeValue(forKey: key)
                document.certified4KAt?.removeValue(forKey: key)
            }
            pruned = true
        }
        if var certified = document.certified4KAt, certified.count > limit {
            let overflow = certified.count - limit
            let victims = certified.keys.sorted { lhs, rhs in
                let leftDate = certified[lhs] ?? .distantPast
                let rightDate = certified[rhs] ?? .distantPast
                return leftDate != rightDate ? leftDate < rightDate : lhs < rhs
            }.prefix(overflow)
            for key in victims { certified.removeValue(forKey: key) }
            document.certified4KAt = certified.isEmpty ? nil : certified
            pruned = true
        }
        if var timestamps = document.lastRecordedAt, timestamps.count > document.plays.count {
            timestamps = timestamps.filter { document.plays[$0.key] != nil }
            document.lastRecordedAt = timestamps.isEmpty ? nil : timestamps
            pruned = true
        }
        return pruned
    }

    public func flush() {
        persistQueue.async { [self] in persist() }
    }

    private func persist() {
        let latest: Document? = lock.withLock {
            guard writeScheduled else { return nil }
            writeScheduled = false
            lastWrite = .now
            return document
        }
        if let latest { Self.write(latest, to: fileURL) }
    }

    private static func write(_ document: Document, to url: URL) {
        do {
            let data = try JSONEncoder().encode(document)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try data.write(to: url, options: .atomic)
        } catch {
            Self.logger.error("Unable to save measured live channel quality: \(String(describing: error))")
        }
    }

    public func isCertified4K(sourceID: String, channelID: String) -> Bool {
        certified4KDate(sourceID: sourceID, channelID: channelID) != nil
    }

    public func certified4KDate(sourceID: String, channelID: String) -> Date? {
        let k = Self.key(sourceID, channelID)
        return lock.withLock { document.certified4KAt?[k] }
    }

    public func measuredHeight(sourceID: String, channelID: String) -> Int? {
        let plays = lock.withLock { document.plays[Self.key(sourceID, channelID)] ?? [] }
        var counts: [Int: Int] = [:]
        for height in plays { counts[height, default: 0] += 1 }
        guard let best = counts.values.max() else { return nil }
        return plays.last { counts[$0] == best }
    }

    public func label(sourceID: String, channelID: String) -> LiveChannelResolutionLabel? {
        measuredHeight(sourceID: sourceID, channelID: channelID).map(LiveChannelResolutionLabel.init(height:))
    }
}

extension IPTVChannelTag {
    public var isResolutionClaim: Bool { self == .hd || self == .fhd || self == .uhd || self == .k4 || self == .k8 }

    public static func displayTexts(for tags: [IPTVChannelTag], measured: LiveChannelResolutionLabel?) -> [String] {
        let tags = tags.filter { $0.package == nil }
        guard let measured else { return tags.map(\.badgeText) }
        var texts: [String] = []
        var placed = false
        for tag in tags {
            if tag.isResolutionClaim {
                if !placed { texts.append(measured.text); placed = true }
            } else {
                texts.append(tag.badgeText)
            }
        }
        if !placed { texts.append(measured.text) }
        return texts
    }

    public static func guideBadge(
        in tags: [IPTVChannelTag],
        measured: LiveChannelResolutionLabel?,
        isCertified4K: Bool = false
    ) -> IPTVChannelTag? {
        if isCertified4K { return ultraHighDefinitionBadge(in: tags) }
        if let measured, !measured.isUltraHD { return nil }
        return ultraHighDefinitionBadge(in: tags)
    }
}
