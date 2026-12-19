import Foundation
import os

#if os(tvOS)
/// The receiver is connected to this Apple TV, not to the viewer's profile.
public enum HDMIAudioPassthrough: String, CaseIterable, Sendable {
    case off, standard, includeLossless

    public static let storageKey = "com.plozz.hdmiAudioPassthrough"

    public var title: LocalizedStringResource {
        switch self {
        case .off: "Off"
        case .standard: "Standard"
        case .includeLossless: "Standard + lossless"
        }
    }

    public var menuTitle: LocalizedStringResource {
        switch self {
        case .off: title
        case .standard: "Standard (AC-3, E-AC-3, DTS core)"
        case .includeLossless: "Standard + lossless (TrueHD, DTS-HD)"
        }
    }

    public static func load(defaults: UserDefaults = .standard) -> Self {
        guard let value = defaults.object(forKey: storageKey) else { return .off }
        guard let raw = value as? String, let mode = Self(rawValue: raw) else {
            Logger(subsystem: "com.plozz.app", category: "settings")
                .error("Invalid HDMI passthrough preference; leaving passthrough off")
            return .off
        }
        return mode
    }
}
#endif

/// Output compatibility belongs to this device, not a profile or synced server.
public struct LosslessAudioSettingsStore {
    public static let storageKey = "com.plozz.losslessSurround"
    public static let defaultEnabled = true
    private static let logger = Logger(subsystem: "com.plozz.app", category: "settings")
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func load() -> Bool {
        guard let stored = defaults.object(forKey: Self.storageKey) else { return Self.defaultEnabled }
        guard let enabled = stored as? Bool else {
            Self.logger.error("Invalid lossless surround preference; using the default")
            return Self.defaultEnabled
        }
        return enabled
    }

    public func save(_ enabled: Bool) {
        defaults.set(enabled, forKey: Self.storageKey)
    }
}
