import CryptoKit
import Foundation

public enum LiveTVChannelHealthStatus: String, Codable, Equatable, Sendable {
    case reachable
    case unavailable
    case uncertain
}

public enum LiveTVChannelHealthReason: String, Codable, Equatable, Sendable {
    case mediaObserved
    case repeatedlyMissing
    case offlinePlaceholder
    case authorizationRequired
    case restricted
    case timedOut
    case networkUnavailable
    case rateLimited
    case serverFailure
    case staleManifest
    case expiredSegment
    case encryptedMedia
    case unsupportedMedia
    case invalidManifest
    case unsafeOrigin
    case responseLimit
    case requestLimit

    public var allowsScanHiding: Bool {
        self == .repeatedlyMissing || self == .offlinePlaceholder
    }
}

/// Even a legacy channel ID can derive from a credential-bearing address, so hash every identity
/// component.
public struct LiveTVChannelHealthIdentity: Codable, Hashable, Sendable {
    public let profile: String
    public let source: String
    public let channel: String
    public let stream: String

    public init(profileID: String, sourceID: String, channelID: String, streamIdentity: String) {
        profile = Self.digest([profileID])
        source = Self.digest([sourceID])
        channel = Self.digest([channelID])
        stream = Self.digest([streamIdentity])
    }

    public static func digest(_ components: [String]) -> String {
        var hash = SHA256()
        for component in components {
            hash.update(data: Data("\(component.utf8.count):".utf8))
            hash.update(data: Data(component.utf8))
        }
        let alphabet = Array("0123456789abcdef".utf8)
        let bytes = hash.finalize().flatMap { [alphabet[Int($0 >> 4)], alphabet[Int($0 & 15)]] }
        return String(decoding: bytes, as: UTF8.self)
    }

    var isValid: Bool {
        [profile, source, channel, stream].allSatisfy {
            $0.utf8.count == 64 && $0.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
        }
    }
}

public struct LiveTVChannelHealthRecord: Codable, Equatable, Sendable {
    public let identity: LiveTVChannelHealthIdentity
    public let status: LiveTVChannelHealthStatus
    public let reason: LiveTVChannelHealthReason
    public let checkedAt: Date
    public let isScanHidden: Bool
    public let measuredWidth: Int?
    public let measuredHeight: Int?
    public let measuredBitrateKbps: Int?

    public init(
        identity: LiveTVChannelHealthIdentity,
        status: LiveTVChannelHealthStatus,
        reason: LiveTVChannelHealthReason,
        checkedAt: Date,
        isScanHidden: Bool,
        measuredWidth: Int? = nil,
        measuredHeight: Int? = nil,
        measuredBitrateKbps: Int? = nil
    ) {
        self.identity = identity
        self.status = status
        self.reason = reason
        self.checkedAt = checkedAt
        self.isScanHidden = isScanHidden && status == .unavailable && reason.allowsScanHiding
        self.measuredWidth = measuredWidth
        self.measuredHeight = measuredHeight
        self.measuredBitrateKbps = measuredBitrateKbps
    }

    public func restored() -> Self {
        Self(
            identity: identity, status: status, reason: reason, checkedAt: checkedAt, isScanHidden: false,
            measuredWidth: measuredWidth, measuredHeight: measuredHeight,
            measuredBitrateKbps: measuredBitrateKbps
        )
    }
}

public protocol LiveTVChannelHealthStoring: Sendable {
    func load() throws -> [LiveTVChannelHealthRecord]
    func save(_ records: [LiveTVChannelHealthRecord]) throws
}

public enum LiveTVChannelHealthStoreError: Error, Equatable, Sendable {
    case invalidStoredValue
    case encodingFailed
}

public final class LiveTVChannelHealthStore: LiveTVChannelHealthStoring, @unchecked Sendable {
    static let baseKey = "com.plozz.liveTV.channelHealth"
    private let defaults: UserDefaults
    private let key: String
    private let fileURL: URL?
    private static let maximumRetainedHidden = 2_000
    private var hiddenKey: String { key + ".hidden" }
    private let lock = NSLock()
    private var isKnownReadable = false

    public init(defaults: UserDefaults = .standard, namespace: String? = nil) {
        self.defaults = defaults
        let scoped = SettingsKey.scoped(Self.baseKey, namespace: namespace)
        key = scoped
        fileURL = defaults === UserDefaults.standard ? Self.defaultFileURL(for: scoped) : nil
    }

    static func defaultFileURL(for key: String, fileManager: FileManager = .default) -> URL {
        let base = PlozzLocalStorage.baseDirectory(fileManager: fileManager)
        let name = LiveTVChannelHealthIdentity.digest([key])
        return base
            .appendingPathComponent("Plozz", isDirectory: true)
            .appendingPathComponent("LiveTVHealth", isDirectory: true)
            .appendingPathComponent("\(name).json")
    }

    public func load() throws -> [LiveTVChannelHealthRecord] {
        lock.lock()
        defer { lock.unlock() }
        let records = try loadLocked()
        isKnownReadable = true
        return records
    }

    public func save(_ records: [LiveTVChannelHealthRecord]) throws {
        guard Self.valid(records) else { throw LiveTVChannelHealthStoreError.invalidStoredValue }
        let data: Data
        do { data = try JSONEncoder().encode(records) }
        catch { throw LiveTVChannelHealthStoreError.encodingFailed }
        lock.lock()
        defer { lock.unlock() }
        if !isKnownReadable { _ = try loadLocked() }
        if let fileURL {
            do {
                try FileManager.default.createDirectory(
                    at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true
                )
                try data.write(to: fileURL, options: .atomic)
                if defaults.object(forKey: key) != nil {
                    defaults.removeObject(forKey: key)
                }
                try retainHidden(records)
            } catch {
                throw LiveTVChannelHealthStoreError.encodingFailed
            }
        } else {
            defaults.set(data, forKey: key)
        }
        isKnownReadable = true
    }

    private func loadLocked() throws -> [LiveTVChannelHealthRecord] {
        if let fileURL {
            if FileManager.default.fileExists(atPath: fileURL.path) {
                guard let data = try? Data(contentsOf: fileURL),
                      let records = try? JSONDecoder().decode([LiveTVChannelHealthRecord].self, from: data),
                      Self.valid(records) else {
                    throw LiveTVChannelHealthStoreError.invalidStoredValue
                }
                return records
            }
            guard let stored = defaults.object(forKey: key) else { return try retainedHidden() }
            guard let data = stored as? Data,
                  let records = try? JSONDecoder().decode([LiveTVChannelHealthRecord].self, from: data),
                  Self.valid(records) else {
                throw LiveTVChannelHealthStoreError.invalidStoredValue
            }
            try? FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            if (try? data.write(to: fileURL, options: .atomic)) != nil, (try? retainHidden(records)) != nil {
                defaults.removeObject(forKey: key)
            }
            return records
        }
        guard let stored = defaults.object(forKey: key) else { return [] }
        guard let data = stored as? Data,
              let records = try? JSONDecoder().decode([LiveTVChannelHealthRecord].self, from: data),
              Self.valid(records) else { throw LiveTVChannelHealthStoreError.invalidStoredValue }
        return records
    }

    private func retainHidden(_ records: [LiveTVChannelHealthRecord]) throws {
        let hidden = records.filter(\.isScanHidden).sorted {
            $0.checkedAt != $1.checkedAt ? $0.checkedAt > $1.checkedAt
                : ($0.identity.channel, $0.identity.stream) < ($1.identity.channel, $1.identity.stream)
        }.prefix(Self.maximumRetainedHidden)
        guard !hidden.isEmpty else {
            if defaults.object(forKey: hiddenKey) != nil { defaults.removeObject(forKey: hiddenKey) }
            return
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let data = try (encoder.encode(Array(hidden)) as NSData).compressed(using: .zlib) as Data
        if defaults.data(forKey: hiddenKey) != data { defaults.set(data, forKey: hiddenKey) }
    }

    private func retainedHidden() throws -> [LiveTVChannelHealthRecord] {
        guard let stored = defaults.object(forKey: hiddenKey) else { return [] }
        guard let data = stored as? Data, let json = try? (data as NSData).decompressed(using: .zlib) as Data,
              let records = try? JSONDecoder().decode([LiveTVChannelHealthRecord].self, from: json),
              Self.valid(records) else { throw LiveTVChannelHealthStoreError.invalidStoredValue }
        return records
    }

    private static func valid(_ records: [LiveTVChannelHealthRecord]) -> Bool {
        records.count <= 250_000 &&
            Set(records.map(\.identity)).count == records.count &&
            records.allSatisfy {
                $0.identity.isValid && $0.checkedAt.timeIntervalSince1970.isFinite &&
                    (!$0.isScanHidden || ($0.status == .unavailable && $0.reason.allowsScanHiding))
            }
    }
}
