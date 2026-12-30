import Foundation

/// A speaker setting Plozz can read and write on a Sonos home-theater room.
/// Boolean settings use 0 / 1. Lives in `CoreModels` so the persisted profiles
/// can reference it; `CoreNetworking` re-uses it for the wire layer.
public enum SonosSetting: String, Sendable, Codable, CaseIterable {
    case volume
    case nightMode
    case speechEnhancement
    case tvDialogSync
    case surroundLevel
    case musicSurroundLevel
    case subLevel
    /// The highest volume the profile starts at. A louder speaker is lowered to it once; nothing holds it there.
    case volumeLimit
    case bass
    case treble
    case loudness
    case trueplay
    case heightLevel
    /// "Music in surrounds": 0 = Ambient, 1 = Full.
    case musicSurroundMode

    /// Values the speaker accepts for this setting.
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

    /// `true` for on/off settings (written as 0 / 1).
    public var isToggle: Bool { self == .nightMode || self == .loudness || self == .trueplay }

    /// `true` for on/off and either/or settings: they say their value instead of drawing a groove.
    public var isTwoState: Bool { isToggle || self == .musicSurroundMode }

    /// `true` when the value can be negative (shown with a sign).
    public var isSigned: Bool { range.lowerBound < 0 }

    /// Clamps `value` into ``range``.
    public func clamped(_ value: Int) -> Int {
        min(max(value, range.lowerBound), range.upperBound)
    }
}

/// What kind of video a profile applies to. `night` is layered on top of the
/// others while the night schedule is active.
public enum SonosProfileKind: String, Codable, Sendable, CaseIterable {
    case movies
    case tvShows
    case otherVideo
    case night
}

/// When the on-screen format label is shown.
public enum SonosFormatLabelMode: String, Codable, Sendable, CaseIterable {
    case whenItChanges
    case always
    case never
}

/// One row of a sound profile: a setting and the value to set it to.
/// `setting == nil` is the "Don't change" placeholder row.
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

/// Night schedule: minutes since local midnight. The window may wrap past
/// midnight (22:00 → 07:00).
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

    /// Whether `minuteOfDay` falls inside the window. Disabled, or start == end → never.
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

/// The speaker's values captured before Plozz changed them, so
/// "Restore speaker now" can put them back.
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

/// Everything persisted for one Plozz profile's Sonos integration.
public struct SonosSoundProfiles: Codable, Sendable, Equatable {
    /// RINCON uuid of the chosen room; `nil` until set up.
    public var selectedPlayerID: String?
    /// Display copy of the room, so settings can show it before the speaker is found.
    public var selectedRoomName: String?
    public var showVolumeOnScreen: Bool
    /// When the format label (e.g. "Dolby Atmos") is shown on screen.
    public var formatLabelMode: SonosFormatLabelMode
    /// `true` unless the label is never shown. Kept for readers that only need on/off.
    public var showFormatLabel: Bool {
        get { formatLabelMode != .never }
        set { formatLabelMode = newValue ? (formatLabelMode == .never ? .whenItChanges : formatLabelMode) : .never }
    }
    public var changes: [SonosProfileKind: [SonosProfileChange]]
    public var nightSchedule: SonosNightSchedule
    /// Speaker values before Plozz's first unrestored change.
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

    // `[SonosProfileKind: …]` would encode as a flat array; use string keys.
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
        let hasVolumeLimit = try c.decodeIfPresent(Bool.self, forKey: .hasVolumeLimit) ?? false
        var decoded: [SonosProfileKind: [SonosProfileChange]] = [:]
        for (key, value) in raw {
            guard let kind = SonosProfileKind(rawValue: key) else { continue }
            // Night's volume row was the limit before Start volume and Volume limit became separate settings. Data
            // saved since then says so, and keeps a Start volume at night as it is.
            decoded[kind] = kind == .night && !hasVolumeLimit
                ? value.map { $0.setting == .volume ? SonosProfileChange(id: $0.id, setting: .volumeLimit, value: $0.value) : $0 }
                : value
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

/// UserDefaults-backed store, scoped per Plozz profile (`namespace` = `Profile.id`;
/// `nil` for the primary profile). Mirrors the other settings stores.
public final class SonosSoundProfilesStore: SonosSoundProfilesStoring, @unchecked Sendable {
    public static let storageKey = "sonosSoundProfiles"

    private let defaults: UserDefaults
    private let key: String

    public init(defaults: UserDefaults = .standard, namespace: String? = nil) {
        self.defaults = defaults
        self.key = SettingsKey.scoped(Self.storageKey, namespace: namespace)
    }

    public func load() -> SonosSoundProfiles {
        guard let data = defaults.data(forKey: key),
              let profiles = try? JSONDecoder().decode(SonosSoundProfiles.self, from: data) else {
            return .default
        }
        return profiles
    }

    public func save(_ profiles: SonosSoundProfiles) {
        guard let data = try? JSONEncoder().encode(profiles) else { return }
        defaults.set(data, forKey: key)
    }

    /// Read-modify-write helper.
    public func update(_ mutate: (inout SonosSoundProfiles) -> Void) {
        var profiles = load()
        mutate(&profiles)
        save(profiles)
    }

    /// Forgets the room and every setting (used by a reset).
    public func clear() {
        defaults.removeObject(forKey: key)
    }
}
