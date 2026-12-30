import Foundation
import Observation

public struct CacheBudgetSettings: Codable, Equatable, Sendable {
    public var artworkCacheBytes: Int

    public var metadataCacheBytes: Int

    public static let artworkBounds = 16 * 1024 * 1024 ... 256 * 1024 * 1024
    public static let metadataBounds = 4 * 1024 * 1024 ... 64 * 1024 * 1024

    public static let defaultArtworkCacheBytes = 64 * 1024 * 1024
    public static let defaultMetadataCacheBytes = 16 * 1024 * 1024

    public init(
        artworkCacheBytes: Int = CacheBudgetSettings.defaultArtworkCacheBytes,
        metadataCacheBytes: Int = CacheBudgetSettings.defaultMetadataCacheBytes
    ) {
        self.artworkCacheBytes = Self.artworkBounds.clamping(artworkCacheBytes)
        self.metadataCacheBytes = Self.metadataBounds.clamping(metadataCacheBytes)
    }

    public static let `default` = CacheBudgetSettings()

    private enum CodingKeys: String, CodingKey {
        case artworkCacheBytes, metadataCacheBytes
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let artwork = try container.decodeIfPresent(Int.self, forKey: .artworkCacheBytes)
            ?? Self.defaultArtworkCacheBytes
        let metadata = try container.decodeIfPresent(Int.self, forKey: .metadataCacheBytes)
            ?? Self.defaultMetadataCacheBytes
        self.artworkCacheBytes = Self.artworkBounds.clamping(artwork)
        self.metadataCacheBytes = Self.metadataBounds.clamping(metadata)
    }
}

private extension ClosedRange where Bound == Int {
    func clamping(_ value: Int) -> Int { Swift.min(Swift.max(value, lowerBound), upperBound) }
}

public protocol CacheBudgetSettingsStoring: Sendable {
    func load() -> CacheBudgetSettings
    func save(_ settings: CacheBudgetSettings)
}

public final class CacheBudgetSettingsStore: CacheBudgetSettingsStoring, @unchecked Sendable {
    private let defaults: UserDefaults
    private let key = "com.plozz.cacheBudgetSettings"

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func load() -> CacheBudgetSettings {
        guard let data = defaults.data(forKey: key),
              let settings = try? JSONDecoder().decode(CacheBudgetSettings.self, from: data) else {
            return .default
        }
        return settings
    }

    public func save(_ settings: CacheBudgetSettings) {
        if let data = try? JSONEncoder().encode(settings) {
            defaults.set(data, forKey: key)
        }
    }
}

@MainActor
@Observable
public final class CacheBudgetSettingsModel {
    public var settings: CacheBudgetSettings {
        didSet { store.save(settings) }
    }

    private let store: CacheBudgetSettingsStoring

    public init(store: CacheBudgetSettingsStoring = CacheBudgetSettingsStore()) {
        self.store = store
        self.settings = store.load()
    }

    public func resetToDefaults() {
        settings = .default
    }
}
