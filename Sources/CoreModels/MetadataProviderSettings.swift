import Foundation
import Observation

public enum MetadataProviderOrderMode: String, Codable, Sendable, CaseIterable {
    case recommended
    case custom
}

public struct MetadataProviderSettings: Codable, Equatable, Sendable {
    public var orderMode: MetadataProviderOrderMode

    public var preferOnlineArtwork: Bool

    public var enabledOrder: [String]

    public var disabledOrder: [String]

    public init(
        orderMode: MetadataProviderOrderMode = .recommended,
        preferOnlineArtwork: Bool = true,
        enabledOrder: [String] = [],
        disabledOrder: [String] = []
    ) {
        self.orderMode = orderMode
        self.preferOnlineArtwork = preferOnlineArtwork
        self.enabledOrder = enabledOrder
        self.disabledOrder = disabledOrder
    }

    public var isEmpty: Bool {
        orderMode == .recommended
            && preferOnlineArtwork
            && enabledOrder.isEmpty
            && disabledOrder.isEmpty
    }

    public func isDisabled(_ source: MetadataSource) -> Bool {
        disabledOrder.contains(source.rawValue)
    }

    public func isExplicitlyEnabled(_ source: MetadataSource) -> Bool {
        enabledOrder.contains(source.rawValue)
    }

    public mutating func setEnabledOrder(_ sources: [MetadataSource]) {
        enabledOrder = sources.map(\.rawValue)
    }

    public mutating func setDisabledOrder(_ sources: [MetadataSource]) {
        disabledOrder = sources.map(\.rawValue)
    }

    public mutating func setLists(enabled: [MetadataSource], disabled: [MetadataSource]) {
        enabledOrder = enabled.map(\.rawValue)
        disabledOrder = disabled.map(\.rawValue)
    }

    public static let `default` = MetadataProviderSettings()

    public var artworkPolicyIdentity: String {
        [
            orderMode.rawValue,
            preferOnlineArtwork ? "online" : "library",
            enabledOrder.joined(separator: ","),
            disabledOrder.joined(separator: ","),
        ].joined(separator: "|")
    }

    private enum CodingKeys: String, CodingKey {
        case orderMode, preferOnlineArtwork, enabledOrder, disabledOrder
        case roleOverrides, order
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(orderMode, forKey: .orderMode)
        try container.encode(preferOnlineArtwork, forKey: .preferOnlineArtwork)
        try container.encode(enabledOrder, forKey: .enabledOrder)
        try container.encode(disabledOrder, forKey: .disabledOrder)
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        enabledOrder = try container.decodeIfPresent([String].self, forKey: .enabledOrder) ?? []
        disabledOrder = try container.decodeIfPresent([String].self, forKey: .disabledOrder) ?? []
        preferOnlineArtwork = try container.decodeIfPresent(Bool.self, forKey: .preferOnlineArtwork) ?? true
        let persistedMode = try container.decodeIfPresent(String.self, forKey: .orderMode)
            .flatMap(MetadataProviderOrderMode.init(rawValue:))

        if enabledOrder.isEmpty, disabledOrder.isEmpty {
            let legacyRoles = try container.decodeIfPresent([String: String].self, forKey: .roleOverrides) ?? [:]
            let legacyOrder = try container.decodeIfPresent([String].self, forKey: .order) ?? []
            if !legacyRoles.isEmpty || !legacyOrder.isEmpty {
                (enabledOrder, disabledOrder) = Self.migrate(roleOverrides: legacyRoles, order: legacyOrder)
            }
        }

        orderMode = persistedMode
            ?? (enabledOrder.isEmpty && disabledOrder.isEmpty ? .recommended : .custom)
    }

    static func migrate(
        roleOverrides: [String: String],
        order: [String]
    ) -> (enabled: [String], disabled: [String]) {
        func isDisabledRole(_ raw: String) -> Bool {
            // Treat unknown roles as disabled so migration cannot silently enable a
            // restricted source.
            raw != "primary" && raw != "secondary"
        }

        var enabled: [String] = []
        var disabled: [String] = []
        var seen: Set<String> = []

        for token in order where seen.insert(token).inserted {
            if let role = roleOverrides[token], isDisabledRole(role) {
                disabled.append(token)
            } else {
                enabled.append(token)
            }
        }
        for token in roleOverrides.keys.sorted() where seen.insert(token).inserted {
            if let role = roleOverrides[token], isDisabledRole(role) {
                disabled.append(token)
            }
        }
        return (enabled, disabled)
    }
}

public protocol MetadataProviderSettingsStoring: Sendable {
    func load() -> MetadataProviderSettings
    func save(_ settings: MetadataProviderSettings)
}

public final class MetadataProviderSettingsStore: MetadataProviderSettingsStoring, @unchecked Sendable {
    private let defaults: UserDefaults
    private let key: String
    private let artworkPreferenceMigrationKey: String

    public init(defaults: UserDefaults = .standard, namespace: String? = nil) {
        self.defaults = defaults
        self.key = SettingsKey.scoped("com.plozz.metadataProviderSettings", namespace: namespace)
        self.artworkPreferenceMigrationKey = SettingsKey.scoped(
            "com.plozz.metadataProviderSettings.curatedArtworkDefault.v1",
            namespace: namespace
        )
    }

    public func load() -> MetadataProviderSettings {
        var settings = defaults.data(forKey: key)
            .flatMap { try? JSONDecoder().decode(MetadataProviderSettings.self, from: $0) }
            ?? .default

        if !defaults.bool(forKey: artworkPreferenceMigrationKey) {
            settings.preferOnlineArtwork = true
            persist(settings)
            defaults.set(true, forKey: artworkPreferenceMigrationKey)
        }
        return settings
    }

    public func save(_ settings: MetadataProviderSettings) {
        persist(settings)
        defaults.set(true, forKey: artworkPreferenceMigrationKey)
        NotificationCenter.default.post(name: .metadataProviderSettingsDidChange, object: nil)
    }

    private func persist(_ settings: MetadataProviderSettings) {
        if let data = try? JSONEncoder().encode(settings) {
            defaults.set(data, forKey: key)
        }
    }
}

public extension Notification.Name {
    static let metadataProviderSettingsDidChange = Notification.Name(
        "com.plozz.metadataProviderSettingsDidChange"
    )
}

@MainActor
@Observable
public final class MetadataProviderSettingsModel {
    public var settings: MetadataProviderSettings {
        didSet { store.save(settings) }
    }

    private let store: MetadataProviderSettingsStoring

    public init(store: MetadataProviderSettingsStoring = MetadataProviderSettingsStore()) {
        self.store = store
        self.settings = store.load()
    }

    public func resetToBuildDefaults() {
        settings = .default
    }
}
