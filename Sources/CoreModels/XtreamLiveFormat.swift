import Foundation

public enum XtreamLiveFormat: String, CaseIterable, Sendable {
    case transportStream
    case hls

    public var label: String { self == .hls ? "HLS" : "MPEG-TS" } // l10n:content — format names

    public func fileExtension(allowed: Set<String>) -> String {
        if self == .transportStream, allowed.contains("ts") { return "ts" }
        return allowed.contains("m3u8") ? "m3u8" : "ts"
    }
}

/// Read by the editor and again when resolving a live channel. A changed
/// preference neither rotates the credential nor interrupts current playback.
public struct XtreamLiveFormatPreference: Sendable {
    private let key: String
    private let migrationKey: String

    public init(accountID: String, profileID: String) {
        let account = Data(accountID.utf8).base64EncodedString()
        let baseKey = "com.plozz.iptv.liveFormat.\(account)"
        key = SettingsKey.scoped(baseKey, namespace: profileID)
        migrationKey = SettingsKey.scoped("\(baseKey).defaultTSMigrated", namespace: profileID)
    }

    public func load(from defaults: UserDefaults = .standard) throws -> XtreamLiveFormat {
        guard let stored = defaults.object(forKey: key) else { return .transportStream }
        guard let raw = stored as? String, let format = XtreamLiveFormat(rawValue: raw) else {
            throw LiveTVPreferencesStoreError.invalidStoredValue
        }
        // Reset legacy `.hls` defaults once so upgrading profiles start on `.transportStream`,
        // while keeping any explicit `.hls` selection saved after migration.
        if !defaults.bool(forKey: migrationKey) {
            defaults.set(true, forKey: migrationKey)
            if format != .transportStream {
                defaults.removeObject(forKey: key)
                return .transportStream
            }
        }
        return format
    }

    public func save(_ format: XtreamLiveFormat, to defaults: UserDefaults = .standard) throws {
        defaults.set(format.rawValue, forKey: key)
        guard defaults.string(forKey: key) == format.rawValue else { throw LiveTVPreferencesStoreError.encodingFailed }
        defaults.set(true, forKey: migrationKey)
    }
}
