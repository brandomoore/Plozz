import Foundation

public enum SonosSetting: String, Sendable, Codable, CaseIterable {
    case volume
    case nightMode
    case speechEnhancement
    case tvDialogSync
    case surroundLevel
    case musicSurroundLevel
    case subLevel
    case volumeLimit
    case bass
    case treble
    case loudness
    case trueplay
    case heightLevel
    case musicSurroundMode

    public var range: ClosedRange<Int> {
        switch self {
        case .volume, .volumeLimit: 0...100
        case .nightMode, .loudness, .trueplay, .musicSurroundMode: 0...1
        case .speechEnhancement: 0...4
        case .tvDialogSync: 0...5
        case .surroundLevel, .musicSurroundLevel, .subLevel: -15...15
        case .bass, .treble, .heightLevel: -10...10
        }
    }

    public var isToggle: Bool { self == .nightMode || self == .loudness || self == .trueplay }
    public var isTwoState: Bool { isToggle || self == .musicSurroundMode }
    public var isSigned: Bool { range.lowerBound < 0 }

    public func clamped(_ value: Int) -> Int {
        min(max(value, range.lowerBound), range.upperBound)
    }
}

public enum SonosProfileKind: String, Codable, Sendable, CaseIterable {
    case movies
    case tvShows
    case otherVideo
    case night
}

public enum SonosFormatLabelMode: String, Codable, Sendable, CaseIterable {
    case whenItChanges
    case always
    case never
}

public struct SonosProfileChange: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID
    public var setting: SonosSetting?
    public var value: Int

    public init(id: UUID = UUID(), setting: SonosSetting?, value: Int = 0) {
        self.id = id
        self.setting = setting
        self.value = setting?.clamped(value) ?? value
    }
}

public struct SonosNightSchedule: Codable, Sendable, Hashable {
    public var isEnabled: Bool
    public var startMinutes: Int
    public var endMinutes: Int

    public init(isEnabled: Bool = false, startMinutes: Int = 22 * 60, endMinutes: Int = 7 * 60) {
        self.isEnabled = isEnabled
        self.startMinutes = Self.normalized(startMinutes)
        self.endMinutes = Self.normalized(endMinutes)
    }

    private static func normalized(_ minutes: Int) -> Int {
        let day = 24 * 60
        return ((minutes % day) + day) % day
    }

    public func contains(minuteOfDay: Int) -> Bool {
        guard isEnabled, startMinutes != endMinutes else { return false }
        let minute = Self.normalized(minuteOfDay)
        if startMinutes < endMinutes {
            return minute >= startMinutes && minute < endMinutes
        }
        return minute >= startMinutes || minute < endMinutes
    }

    public func isActive(at date: Date, calendar: Calendar = .current) -> Bool {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return contains(minuteOfDay: (parts.hour ?? 0) * 60 + (parts.minute ?? 0))
    }
}

public struct SonosSettingsSnapshot: Codable, Sendable, Hashable {
    private var storage: [String: Int]

    public init(_ values: [SonosSetting: Int] = [:]) {
        storage = Dictionary(uniqueKeysWithValues: values.map { ($0.key.rawValue, $0.value) })
    }

    public var values: [SonosSetting: Int] {
        var result: [SonosSetting: Int] = [:]
        for (key, value) in storage {
            if let setting = SonosSetting(rawValue: key) { result[setting] = value }
        }
        return result
    }

    public var isEmpty: Bool { storage.isEmpty }

    public subscript(setting: SonosSetting) -> Int? {
        get { storage[setting.rawValue] }
        set { storage[setting.rawValue] = newValue }
    }
}

public struct SonosRoomSelection: Codable, Sendable, Equatable {
    public var selectedPlayerID: String?
    public var selectedRoomName: String?
    public var before: SonosSettingsSnapshot?

    public static let `default` = SonosRoomSelection()

    public init(
        selectedPlayerID: String? = nil,
        selectedRoomName: String? = nil,
        before: SonosSettingsSnapshot? = nil
    ) {
        self.selectedPlayerID = selectedPlayerID
        self.selectedRoomName = selectedRoomName
        self.before = before
    }
}

public struct SonosSoundProfiles: Codable, Sendable, Equatable {
    public var selectedPlayerID: String?
    public var selectedRoomName: String?
    public var showVolumeOnScreen: Bool
    public var formatLabelMode: SonosFormatLabelMode
    public var showFormatLabel: Bool {
        get { formatLabelMode != .never }
        set { formatLabelMode = newValue ? (formatLabelMode == .never ? .whenItChanges : formatLabelMode) : .never }
    }
    public var changes: [SonosProfileKind: [SonosProfileChange]]
    public var nightSchedule: SonosNightSchedule
    public var before: SonosSettingsSnapshot?

    public static let `default` = SonosSoundProfiles()

    public init(
        selectedPlayerID: String? = nil,
        selectedRoomName: String? = nil,
        showVolumeOnScreen: Bool = true,
        showFormatLabel: Bool = true,
        formatLabelMode: SonosFormatLabelMode? = nil,
        changes: [SonosProfileKind: [SonosProfileChange]] = [:],
        nightSchedule: SonosNightSchedule = SonosNightSchedule(),
        before: SonosSettingsSnapshot? = nil
    ) {
        self.selectedPlayerID = selectedPlayerID
        self.selectedRoomName = selectedRoomName
        self.showVolumeOnScreen = showVolumeOnScreen
        self.formatLabelMode = formatLabelMode ?? (showFormatLabel ? .whenItChanges : .never)
        self.changes = changes
        self.nightSchedule = nightSchedule
        self.before = before
    }

    public func changes(for kind: SonosProfileKind) -> [SonosProfileChange] {
        changes[kind] ?? []
    }

    public var isSetUp: Bool { selectedPlayerID != nil }

    public static func normalizeRows(_ rows: [SonosProfileChange]) -> [SonosProfileChange] {
        var result: [SonosProfileChange] = []
        var volumeIndex: Int?
        for row in rows {
            if row.setting == .volume || row.setting == .volumeLimit {
                let value = SonosSetting.volume.clamped(row.value)
                if let idx = volumeIndex {
                    result[idx].value = min(result[idx].value, value)
                } else {
                    volumeIndex = result.count
                    result.append(SonosProfileChange(id: row.id, setting: .volume, value: value))
                }
            } else {
                result.append(row)
            }
        }
        return result
    }

    private enum CodingKeys: String, CodingKey {
        case selectedPlayerID, selectedRoomName, showVolumeOnScreen, showFormatLabel, formatLabelMode
        case changes, nightSchedule, before, hasVolumeLimit
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        selectedPlayerID = try c.decodeIfPresent(String.self, forKey: .selectedPlayerID)
        selectedRoomName = try c.decodeIfPresent(String.self, forKey: .selectedRoomName)
        showVolumeOnScreen = try c.decodeIfPresent(Bool.self, forKey: .showVolumeOnScreen) ?? true
        let legacyShowsFormat = try c.decodeIfPresent(Bool.self, forKey: .showFormatLabel) ?? true
        formatLabelMode = try c.decodeIfPresent(SonosFormatLabelMode.self, forKey: .formatLabelMode)
            ?? (legacyShowsFormat ? .whenItChanges : .never)
        let raw = try c.decodeIfPresent([String: [SonosProfileChange]].self, forKey: .changes) ?? [:]
        var decoded: [SonosProfileKind: [SonosProfileChange]] = [:]
        for (key, value) in raw {
            guard let kind = SonosProfileKind(rawValue: key) else { continue }
            decoded[kind] = Self.normalizeRows(value)
        }
        changes = decoded
        nightSchedule = try c.decodeIfPresent(SonosNightSchedule.self, forKey: .nightSchedule) ?? SonosNightSchedule()
        before = try c.decodeIfPresent(SonosSettingsSnapshot.self, forKey: .before)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(selectedPlayerID, forKey: .selectedPlayerID)
        try c.encodeIfPresent(selectedRoomName, forKey: .selectedRoomName)
        try c.encode(showVolumeOnScreen, forKey: .showVolumeOnScreen)
        try c.encode(showFormatLabel, forKey: .showFormatLabel)
        try c.encode(formatLabelMode, forKey: .formatLabelMode)
        let raw = Dictionary(uniqueKeysWithValues: changes.map { ($0.key.rawValue, $0.value) })
        try c.encode(raw, forKey: .changes)
        try c.encode(nightSchedule, forKey: .nightSchedule)
        try c.encodeIfPresent(before, forKey: .before)
        try c.encode(true, forKey: .hasVolumeLimit)
    }
}

public protocol SonosSoundProfilesStoring: Sendable {
    func load() -> SonosSoundProfiles
    func save(_ profiles: SonosSoundProfiles)
}

public final class SonosSoundProfilesStore: SonosSoundProfilesStoring, @unchecked Sendable {
    public static let storageKey = "sonosSoundProfiles"
    public static let deviceStorageKey = "sonosRoomSelection"
    public static let disabledStorageKey = "sonosDisabledProfileChanges"
    public static let didChangeNotification = Notification.Name("Plozz.SonosSoundProfilesStore.didChange")

    private struct ProfilePreferences: Codable {
        var showVolumeOnScreen: Bool
        var formatLabelMode: SonosFormatLabelMode
        var changes: [String: [SonosProfileChange]]
        var nightSchedule: SonosNightSchedule
    }

    private let defaults: UserDefaults
    private let key: String

    public init(defaults: UserDefaults = .standard, namespace: String? = nil) {
        self.defaults = defaults
        self.key = SettingsKey.scoped(Self.storageKey, namespace: namespace)
    }

    public func load() -> SonosSoundProfiles {
        let device = loadDeviceSelection()
        var result: SonosSoundProfiles
        if let data = defaults.data(forKey: key),
           let decoded = try? JSONDecoder().decode(SonosSoundProfiles.self, from: data) {
            result = decoded
        } else {
            result = .default
        }
        result.selectedPlayerID = device.selectedPlayerID
        result.selectedRoomName = device.selectedRoomName
        result.before = device.before
        return result
    }

    public func save(_ profiles: SonosSoundProfiles) {
        let device = SonosRoomSelection(
            selectedPlayerID: profiles.selectedPlayerID,
            selectedRoomName: profiles.selectedRoomName,
            before: profiles.before
        )
        if let deviceData = try? JSONEncoder().encode(device) {
            defaults.set(deviceData, forKey: Self.deviceStorageKey)
        }
        var profileOnly = profiles
        profileOnly.selectedPlayerID = nil
        profileOnly.selectedRoomName = nil
        profileOnly.before = nil
        if let data = try? JSONEncoder().encode(profileOnly) {
            defaults.set(data, forKey: key)
        }
        NotificationCenter.default.post(name: Self.didChangeNotification, object: nil)
    }

    public func update(_ mutate: (inout SonosSoundProfiles) -> Void) {
        var profiles = load()
        mutate(&profiles)
        save(profiles)
    }

    public func clear() {
        defaults.removeObject(forKey: key)
        defaults.removeObject(forKey: Self.deviceStorageKey)
        NotificationCenter.default.post(name: Self.didChangeNotification, object: nil)
    }

    public static func clearAll(defaults: UserDefaults = .standard, profileIDs: [String] = []) {
        defaults.removeObject(forKey: deviceStorageKey)
        defaults.removeObject(forKey: storageKey)
        defaults.removeObject(forKey: disabledStorageKey)
        for id in profileIDs {
            defaults.removeObject(forKey: SettingsKey.scoped(storageKey, namespace: id))
            defaults.removeObject(forKey: SettingsKey.scoped(disabledStorageKey, namespace: id))
        }
        NotificationCenter.default.post(name: didChangeNotification, object: nil)
    }

    private func loadDeviceSelection() -> SonosRoomSelection {
        if let data = defaults.data(forKey: Self.deviceStorageKey),
           let decoded = try? JSONDecoder().decode(SonosRoomSelection.self, from: data) {
            return decoded
        }
        if let legacyData = defaults.data(forKey: Self.storageKey),
           let legacy = try? JSONDecoder().decode(SonosSoundProfiles.self, from: legacyData) {
            return SonosRoomSelection(
                selectedPlayerID: legacy.selectedPlayerID,
                selectedRoomName: legacy.selectedRoomName,
                before: legacy.before
            )
        }
        return .default
    }
}
