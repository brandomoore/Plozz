#if canImport(SwiftUI)
import CoreModels
import CoreNetworking
import Foundation
import Observation

/// Profiles switched off keep their rows here, out of `SonosSoundProfiles.changes`, so the playback side (which
/// applies whatever `changes` lists) leaves the speaker alone while the person's choices are kept for later.
struct SonosDisabledProfiles {
    static let storageKey = "sonosDisabledProfileChanges"

    private let defaults: UserDefaults
    private let key: String

    init(defaults: UserDefaults = .standard, namespace: String? = nil) {
        self.defaults = defaults
        self.key = SettingsKey.scoped(Self.storageKey, namespace: namespace)
    }

    func load() -> [SonosProfileKind: [SonosProfileChange]] {
        guard let data = defaults.data(forKey: key),
              let raw = try? JSONDecoder().decode([String: [SonosProfileChange]].self, from: data) else { return [:] }
        var result: [SonosProfileKind: [SonosProfileChange]] = [:]
        for (name, rows) in raw { if let kind = SonosProfileKind(rawValue: name) { result[kind] = rows } }
        return result
    }

    func save(_ value: [SonosProfileKind: [SonosProfileChange]]) {
        let raw = Dictionary(uniqueKeysWithValues: value.map { ($0.key.rawValue, $0.value) })
        guard let data = try? JSONEncoder().encode(raw) else { return }
        defaults.set(data, forKey: key)
    }
}

/// The tabs of the settings page: what the speaker is doing now, and one per kind of sound profile.
enum SonosTab: Hashable, CaseIterable {
    case now, movies, tvShows, otherVideo, night

    var kind: SonosProfileKind? {
        switch self {
        case .now: nil
        case .movies: .movies
        case .tvShows: .tvShows
        case .otherVideo: .otherVideo
        case .night: .night
        }
    }

    var title: LocalizedStringResource {
        switch self {
        case .now: "Now"
        case .movies: "Movies"
        case .tvShows: "TV shows"
        case .otherVideo: "Other video"
        case .night: "Night"
        }
    }

    /// SF Symbol for the tab and the profile's header row.
    var symbol: String? {
        switch self {
        case .now: nil
        case .movies: "film"
        case .tvShows: "tv"
        case .otherVideo: "play.rectangle"
        case .night: "moon"
        }
    }

    var headline: LocalizedStringResource {
        switch self {
        case .now: "Now"
        case .movies: "Change the sound for movies"
        case .tvShows: "Change the sound for TV shows"
        case .otherVideo: "Change the sound for other video"
        case .night: "Change the sound at night"
        }
    }

    /// The line under the headline for the current state of the profile.
    func summary(isOn: Bool, changeCount: Int) -> LocalizedStringResource? {
        if !isOn {
            switch self {
            case .now: nil
            case .movies: "Off. The speaker is left alone when a movie starts."
            case .tvShows: "Off. The speaker is left alone when an episode starts."
            case .otherVideo: "Off. The speaker is left alone when other video starts."
            case .night: "Off. Nights are treated like any other time."
            }
        } else if changeCount == 0 {
            "Nothing is changed yet. Add a setting to begin."
        } else {
            switch self {
            case .now: nil
            case .movies: "Only what’s listed changes when a movie starts. It goes back afterwards, unless you changed it yourself."
            case .tvShows: "Only what’s listed changes when an episode starts. It goes back afterwards, unless you changed it yourself."
            case .otherVideo: "Only what’s listed changes when other video starts. It goes back afterwards, unless you changed it yourself."
            case .night: "During the schedule, on top of whatever is playing. Only the settings listed change."
            }
        }
    }
}

/// Which speaker a setting belongs to, for the small picture beside its row.
enum SonosArtKind: Hashable { case soundbar, sub, spatial, box }

/// How one setting is named, ranged and shown.
struct SonosSettingInfo: Sendable {
    enum Group: Hashable { case speaker, sub, surrounds, volume }

    let setting: SonosSetting
    let group: Group
    /// Sub and surround rows carry a small picture of that speaker.
    let art: SonosArtKind?

    var range: ClosedRange<Int> { setting.range }

    /// Words for the values of an on/off or few-level setting.
    var words: [Int: LocalizedStringResource] {
        switch setting {
        case .nightMode, .loudness, .trueplay: [0: "Off", 1: "On"]
        case .speechEnhancement: [0: "Off", 1: "Low", 2: "Medium", 3: "High", 4: "Max"]
        case .musicSurroundMode: [0: "Ambient", 1: "Full"]
        default: [:]
        }
    }

    /// `true` when the groove is cut into one piece per level (a handful of levels).
    var isFewLevels: Bool { range.count <= 10 }

    var name: LocalizedStringResource {
        switch setting {
        case .volume: "Lower the volume to"
        case .volumeLimit: "Highest volume at start"
        case .nightMode: "Night sound"
        case .speechEnhancement: "Speech enhancement"
        case .tvDialogSync: "TV Dialog Sync"
        case .surroundLevel: "Surround level"
        case .musicSurroundLevel: "Music surround level"
        case .musicSurroundMode: "Music in surrounds"
        case .subLevel: "Sub level"
        case .bass: "Bass"
        case .treble: "Treble"
        case .loudness: "Loudness"
        case .trueplay: "Trueplay"
        case .heightLevel: "Height level"
        }
    }

    /// Start volume is never taken past the cap Plozz applies; every other range runs the whole scale.
    var reach: Int {
        setting == .volume ? min(range.upperBound, SonosProfileApplier.startVolumeCap) : range.upperBound
    }

    var options: [Int] { Array(range.lowerBound...reach) }

    func clamped(_ value: Int) -> Int {
        min(max(value, range.lowerBound), reach)
    }

    /// Verbatim text for a number; `nil` when the value has a word of its own.
    func numberText(_ value: Int) -> String? {
        guard words[value] == nil else { return nil }
        guard setting.isSigned else { return String(value) }
        return value > 0 ? "+\(value)" : value < 0 ? "−\(-value)" : "0"
    }

    static func info(for setting: SonosSetting) -> SonosSettingInfo {
        switch setting {
        case .volume, .volumeLimit: .init(setting: setting, group: .volume, art: nil)
        case .nightMode, .speechEnhancement, .tvDialogSync, .bass, .treble, .loudness, .trueplay, .heightLevel:
            .init(setting: setting, group: .speaker, art: nil)
        case .surroundLevel, .musicSurroundLevel, .musicSurroundMode:
            .init(setting: setting, group: .surrounds, art: .spatial)
        case .subLevel: .init(setting: setting, group: .sub, art: .sub)
        }
    }

    /// The order settings are listed in, and offered in.
    static let order: [SonosSetting] = [
        .speechEnhancement, .nightMode, .heightLevel, .tvDialogSync, .bass, .treble, .loudness, .trueplay,
        .subLevel, .surroundLevel, .musicSurroundLevel, .musicSurroundMode, .volume, .volumeLimit,
    ]
}

/// Where the first-run flow is.
enum SonosFlowStep: Equatable {
    case start, looking, found, connected, nothingFound
}

/// The Sonos settings: the first-run flow that finds the room, and the sound profiles page.
@MainActor
@Observable
final class SonosSettingsModel {
    // MARK: First run
    private(set) var step: SonosFlowStep = .start
    private(set) var rooms: [SonosPlayer] = []

    // MARK: Page
    var tab: SonosTab = .movies
    private(set) var liveState: SonosLiveState?
    private(set) var profiles: SonosSoundProfiles
    private(set) var disabled: [SonosProfileKind: [SonosProfileChange]]
    private(set) var restoreFailed = false

    @ObservationIgnored private let discovery: any SonosDiscovering
    @ObservationIgnored private let control: any SonosControlling
    @ObservationIgnored private let store: any SonosSoundProfilesStoring
    @ObservationIgnored private let disabledStore: SonosDisabledProfiles
    @ObservationIgnored private let discoveryTimeout: Duration
    @ObservationIgnored private var searchTask: Task<Void, Never>?

    init(
        discovery: any SonosDiscovering,
        control: any SonosControlling,
        store: any SonosSoundProfilesStoring,
        disabledStore: SonosDisabledProfiles = SonosDisabledProfiles(),
        discoveryTimeout: Duration = .seconds(5)
    ) {
        self.discovery = discovery
        self.control = control
        self.store = store
        self.disabledStore = disabledStore
        self.discoveryTimeout = discoveryTimeout
        self.profiles = store.load()
        self.disabled = disabledStore.load()
    }

    /// Settings opens on the page once a room is chosen, and on the Start screen before that.
    var hasRoom: Bool { profiles.selectedPlayerID != nil }

    /// The chosen room, when it has been found this session.
    var room: SonosPlayer? { rooms.first { $0.id == profiles.selectedPlayerID } }

    /// The chosen room's name, from the speaker when found and from what was saved before that.
    var roomName: String? { room?.roomName ?? profiles.selectedRoomName }

    private func update(_ mutate: (inout SonosSoundProfiles) -> Void) {
        // Playback writes `before`, and a player that just closed may have done so since this page loaded.
        profiles.before = store.load().before
        mutate(&profiles)
        store.save(profiles)
    }

    private func updateDisabled(_ mutate: (inout [SonosProfileKind: [SonosProfileChange]]) -> Void) {
        mutate(&disabled)
        disabledStore.save(disabled)
    }

    // MARK: - Finding a room

    /// Looks on the network. Nothing starts until the person presses "Find my Sonos".
    func find() {
        searchTask?.cancel()
        step = .looking
        searchTask = Task { [weak self] in await self?.runSearch() }
    }

    func runSearch() async {
        do {
            let found = try await discovery.discover(timeout: discoveryTimeout)
            guard !Task.isCancelled else { return }
            rooms = Self.ordered(found)
            step = rooms.isEmpty ? .nothingFound : .found
        } catch {
            guard !Task.isCancelled else { return }
            rooms = []
            step = .nothingFound
        }
    }

    /// Stops the search (Stop button, or Back) and returns to Start.
    func stopSearching() {
        searchTask?.cancel()
        searchTask = nil
        if step == .looking { step = .start }
    }

    func backToStart() {
        stopSearching()
        step = .start
    }

    /// Home theater rooms come first, so one of them holds the focus.
    nonisolated static func ordered(_ players: [SonosPlayer]) -> [SonosPlayer] {
        players.enumerated().sorted { a, b in
            if a.element.isHomeTheater != b.element.isHomeTheater { return a.element.isHomeTheater }
            return a.offset < b.offset
        }.map(\.element)
    }

    /// Returns the work of putting back what Plozz had left changed on the room chosen before, if there is any.
    @discardableResult
    func choose(_ player: SonosPlayer) -> Task<Void, Never>? {
        let release = profiles.selectedPlayerID == player.id ? nil : releaseRoom()
        update {
            // What was saved belongs to the room it was read from.
            if $0.selectedPlayerID != player.id { $0.before = nil }
            $0.selectedPlayerID = player.id
            $0.selectedRoomName = player.roomName
        }
        liveState = nil
        restoreFailed = false
        step = .connected
        return release
    }

    /// Forgets the room, so Plozz neither shows its volume nor changes its sound. The sound profiles are kept for the next one.
    @discardableResult
    func removeRoom() -> Task<Void, Never>? {
        let release = releaseRoom()
        stopSearching()
        update {
            $0.before = nil
            $0.selectedPlayerID = nil
            $0.selectedRoomName = nil
        }
        liveState = nil
        restoreFailed = false
        step = .start
        return release
    }

    /// Puts back what Plozz had left changed on a room that is being given up. The volume stays where it is: nobody knows
    /// who set it since. A speaker that is not there (replaced, say) has nothing to put back.
    private func releaseRoom() -> Task<Void, Never>? {
        guard let room, let before = store.load().before else { return nil }
        let owed = SonosSettingsSnapshot(before.values.filter { $0.key != .volume })
        guard !owed.isEmpty else { return nil }
        let applier = SonosProfileApplier(controller: control)
        return Task { _ = try? await applier.restore(owed, on: room) }
    }

    /// Whether a sound profile already lists something, on or switched off.
    var hasSoundProfiles: Bool {
        profiles.changes.values.contains { !$0.isEmpty } || disabled.values.contains { !$0.isEmpty }
    }

    /// Back from "connected" returns to the list of rooms.
    func chooseAnother() {
        step = rooms.isEmpty ? .start : .found
    }

    // MARK: - Live readout

    func refreshLive() async {
        guard let room else { return }
        do {
            let state = try await control.state(of: room)
            guard !Task.isCancelled else { return }
            liveState = state
        } catch {
            guard !Task.isCancelled else { return }
            liveState = nil
        }
    }

    /// Reads the speaker once a second until the page goes away (`.task` cancels it). When the room has
    /// not been found this session, it is looked for first, again after `retry` for as long as it is missing.
    func pollLive(interval: Duration = .seconds(1), retry: Duration = .seconds(10)) async {
        while !Task.isCancelled {
            if room == nil, hasRoom {
                await runSearch()
                guard !Task.isCancelled else { return }
                if room == nil {
                    try? await Task.sleep(for: retry)
                    continue
                }
            }
            await refreshLive()
            try? await Task.sleep(for: interval)
        }
    }

    /// The current value of a setting on the speaker, where it reports one.
    /// The volume limit is Plozz's own, so it starts (and is compared) at where the volume is now.
    func liveValue(for setting: SonosSetting) -> Int? {
        setting == .volumeLimit ? liveState?.volume : liveState?.value(for: setting)
    }

    // MARK: - Page settings

    var showsVolumeOnScreen: Bool {
        get { profiles.showVolumeOnScreen }
        set { update { $0.showVolumeOnScreen = newValue } }
    }

    var formatLabelMode: SonosFormatLabelMode {
        get { profiles.formatLabelMode }
        set { update { $0.formatLabelMode = newValue } }
    }

    /// Select on "Show the format label" steps through When it changes → Always → Never.
    func cycleFormatLabelMode() {
        let all = SonosFormatLabelMode.allCases
        let next = all[((all.firstIndex(of: formatLabelMode) ?? 0) + 1) % all.count]
        formatLabelMode = next
    }

    /// Night's schedule runs on whole hours.
    var nightStartHour: Int { profiles.nightSchedule.startMinutes / 60 }
    var nightEndHour: Int { profiles.nightSchedule.endMinutes / 60 }

    /// The night can't start when it ends: landing on the other hour steps on past it.
    func setNightStartHour(_ hour: Int) {
        let next = Self.skipping(Self.hour(hour), other: nightEndHour, from: nightStartHour)
        update { $0.nightSchedule.startMinutes = next * 60 }
    }

    func setNightEndHour(_ hour: Int) {
        let next = Self.skipping(Self.hour(hour), other: nightStartHour, from: nightEndHour)
        update { $0.nightSchedule.endMinutes = next * 60 }
    }

    nonisolated static func hour(_ value: Int) -> Int { ((value % 24) + 24) % 24 }

    nonisolated static func skipping(_ hour: Int, other: Int, from old: Int) -> Int {
        guard hour == other else { return hour }
        let direction = old == hour ? 1 : (self.hour(hour - old) <= 12 ? 1 : -1)
        return Self.hour(hour + direction)
    }

    // MARK: - Profiles

    /// Night is on when its schedule is; the other kinds are on unless switched off.
    func isOn(_ tab: SonosTab) -> Bool {
        guard let kind = tab.kind else { return true }
        return kind == .night ? profiles.nightSchedule.isEnabled : disabled[kind] == nil
    }

    func setOn(_ on: Bool, for tab: SonosTab) {
        guard let kind = tab.kind, on != isOn(tab) else { return }
        if kind == .night {
            update { $0.nightSchedule.isEnabled = on }
        } else if on {
            let kept = disabled[kind] ?? []
            updateDisabled { $0[kind] = nil }
            update { $0.changes[kind] = kept }
        } else {
            let current = profiles.changes(for: kind)
            update { $0.changes[kind] = [] }
            updateDisabled { $0[kind] = current }
        }
    }

    /// The rows of a profile: from the profile while it is on, from what was kept while it is off.
    private func rows(for kind: SonosProfileKind) -> [SonosProfileChange] {
        kind == .night ? profiles.changes(for: .night) : (disabled[kind] ?? profiles.changes(for: kind))
    }

    private func setRows(_ rows: [SonosProfileChange], for kind: SonosProfileKind) {
        if kind != .night, disabled[kind] != nil {
            updateDisabled { $0[kind] = rows }
        } else {
            update { $0.changes[kind] = rows }
        }
    }

    /// The settings a profile changes, in the order they are listed.
    func changes(in tab: SonosTab) -> [SonosProfileChange] {
        guard let kind = tab.kind else { return [] }
        let stored = rows(for: kind)
        return SonosSettingInfo.order.compactMap { setting in stored.first { $0.setting == setting } }
    }

    func value(of setting: SonosSetting, in tab: SonosTab) -> Int? {
        changes(in: tab).first { $0.setting == setting }?.value
    }

    /// Settings the speaker's room can take that the profile does not change yet.
    func addable(in tab: SonosTab) -> [SonosSetting] {
        guard tab.kind != nil else { return [] }
        let used = Set(changes(in: tab).compactMap(\.setting))
        return SonosSettingInfo.order.filter { !used.contains($0) && isOffered($0) }
    }

    /// What the "Add" list shows: the settings that can be added now, and Trueplay greyed out when untuned.
    func canAdd(_ setting: SonosSetting, in tab: SonosTab) -> Bool {
        addable(in: tab).contains(setting) && !(setting == .trueplay && isTrueplayUntuned)
    }

    /// Subs and surrounds are offered only to rooms that have them.
    func isOffered(_ setting: SonosSetting) -> Bool {
        guard let members = room?.groupMembers, !members.isEmpty else { return true }
        let isSub: (String) -> Bool = { $0.localizedCaseInsensitiveContains("Sub") }
        switch setting {
        case .subLevel: return members.contains(where: isSub)
        case .surroundLevel, .musicSurroundLevel, .musicSurroundMode: return members.filter { !isSub($0) }.count > 1
        default: return true
        }
    }

    /// A new setting starts where the speaker is now.
    func add(_ setting: SonosSetting, to tab: SonosTab) {
        guard let kind = tab.kind, value(of: setting, in: tab) == nil else { return }
        let start = SonosSettingInfo.info(for: setting).clamped(liveValue(for: setting) ?? Self.fallbackStart(setting))
        setRows(rows(for: kind) + [SonosProfileChange(setting: setting, value: start)], for: kind)
    }

    /// Where a new setting starts when the speaker has not said (the volume limit has no speaker value).
    nonisolated static func fallbackStart(_ setting: SonosSetting) -> Int {
        setting == .volumeLimit ? 35 : 0
    }

    /// Trueplay is offered only to a room that has been tuned.
    var isTrueplayUntuned: Bool { liveState?.isTrueplayTuned == false }

    func set(_ setting: SonosSetting, to value: Int, in tab: SonosTab) {
        guard let kind = tab.kind else { return }
        let clamped = SonosSettingInfo.info(for: setting).clamped(value)
        setRows(rows(for: kind).map {
            $0.setting == setting ? SonosProfileChange(id: $0.id, setting: setting, value: clamped) : $0
        }, for: kind)
    }

    func remove(_ setting: SonosSetting, from tab: SonosTab) {
        guard let kind = tab.kind else { return }
        setRows(rows(for: kind).filter { $0.setting != setting }, for: kind)
    }

    func clear(_ tab: SonosTab) {
        guard let kind = tab.kind else { return }
        setRows([], for: kind)
    }

    /// Puts back what the speaker was set to before Plozz changed it. The volume stays where it is: nobody knows who
    /// set it since.
    func restoreNow() async {
        restoreFailed = false
        guard let before = store.load().before else { return }
        let owed = SonosSettingsSnapshot(before.values.filter { $0.key != .volume })
        guard !owed.isEmpty else {
            update { $0.before = nil }
            return
        }
        guard let room else {
            restoreFailed = true
            return
        }
        do {
            let failed = try await SonosProfileApplier(controller: control).restore(owed, on: room)
            if failed.isEmpty { update { $0.before = nil } } else { restoreFailed = true }
            await refreshLive()
        } catch {
            restoreFailed = true
        }
    }
}
#endif
