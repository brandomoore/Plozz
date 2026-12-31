import Foundation
import Observation
import Synchronization

public enum AppReleaseChannel: Sendable {
    case debug
    case testflight
    case production

    static let bundleKey = "PlozzReleaseChannel"

    static func baked(
        _ raw: String? = Bundle.main.object(forInfoDictionaryKey: bundleKey) as? String
    ) -> AppReleaseChannel? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              !(trimmed.hasPrefix("$(") && trimmed.hasSuffix(")")) else { return nil }
        switch trimmed.lowercased() {
        case "testflight": return .testflight
        case "production": return .production
        case "debug": return .debug
        default: return nil
        }
    }

    package static let installation: InstallChannel = {
        #if DEBUG
        InstallChannel(initial: .debug)
        #else
        let receipt = Bundle.main.appStoreReceiptURL.flatMap {
            FileManager.default.fileExists(atPath: $0.path) ? $0.lastPathComponent : nil
        }
        return InstallChannel(archive: baked(), receipt: receipt)
        #endif
    }()

    public static var current: AppReleaseChannel { installation.resolved ?? .production }

    public var isBeta: Bool { self != .production }

    public var crashReportEnvironment: String {
        switch self {
        case .debug: "debug"
        case .testflight: "testflight"
        case .production: "production"
        }
    }
}

package final class InstallChannel: Sendable {
    private let value: Mutex<AppReleaseChannel?>
    package var resolved: AppReleaseChannel? { value.withLock { $0 } }

    init(initial: AppReleaseChannel?) { value = Mutex(initial) }

    convenience init(archive: AppReleaseChannel?, receipt: String?) {
        switch receipt {
        case "receipt": self.init(initial: .production)
        case "sandboxReceipt": self.init(initial: .testflight)
        default:
            self.init(initial: archive == .testflight || archive == .production ? nil : .production)
        }
    }

    package func finish(verifiedChannel: AppReleaseChannel?) {
        value.withLock { if $0 == nil { $0 = verifiedChannel ?? .production } }
    }
}

/// Only current, app-wide consent authorizes crash reporting. A legacy preference or profile
/// selection cannot grant consent.
public struct CrashReportingSettings: Codable, Equatable, Sendable {
    public static let currentConsentVersion = 2

    public var isEnabled: Bool
    public let consentVersion: Int?

    public var authorizesSharing: Bool { isEnabled && consentVersion == Self.currentConsentVersion }

    public init(isEnabled: Bool = false, consentVersion: Int? = nil) {
        self.isEnabled = isEnabled
        self.consentVersion = consentVersion
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? false
        consentVersion = try container.decodeIfPresent(Int.self, forKey: .consentVersion)
    }

    public static let `default` = CrashReportingSettings()
}

public protocol CrashReportingSettingsStoring: Sendable {
    func load() -> CrashReportingSettings
    func loadStored() -> CrashReportingSettings?
    func save(_ settings: CrashReportingSettings)
}

public final class CrashReportingSettingsStore: CrashReportingSettingsStoring, @unchecked Sendable {
    private let defaults: UserDefaults
    private let key = "com.plozz.crashReportingSettings"

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func load() -> CrashReportingSettings {
        loadStored() ?? .default
    }

    @MainActor
    fileprivate func clearInsights() {
        CommunityInsights.revoke(in: defaults)
    }

    public func loadStored() -> CrashReportingSettings? {
        guard let data = defaults.data(forKey: key),
              let settings = try? JSONDecoder().decode(CrashReportingSettings.self, from: data) else {
            return nil
        }
        return settings
    }

    public func save(_ settings: CrashReportingSettings) {
        if let data = try? JSONEncoder().encode(settings) {
            defaults.set(data, forKey: key)
        }
    }
}

@MainActor
@Observable
public final class CrashReportingSettingsModel {
    public private(set) var settings: CrashReportingSettings

    public var diagnosticsHaveChanged: Bool {
        settings.consentVersion == 1 && settings.isEnabled
    }

    public var needsConsent: Bool {
        if settings.consentVersion == 1 { return diagnosticsHaveChanged }
        return settings.consentVersion != CrashReportingSettings.currentConsentVersion
    }

    public var isEnabled: Bool {
        get { settings.authorizesSharing }
        set {
            settings = CrashReportingSettings(
                isEnabled: newValue,
                consentVersion: CrashReportingSettings.currentConsentVersion
            )
            store.save(settings)
            if !newValue, let store = store as? CrashReportingSettingsStore {
                store.clearInsights()
            }
        }
    }

    private let store: CrashReportingSettingsStoring

    public init(
        store: CrashReportingSettingsStoring = CrashReportingSettingsStore()
    ) {
        self.store = store
        self.settings = store.loadStored() ?? .default
    }
}
