#if canImport(SwiftUI)
import CoreModels
import CoreNetworking
import Foundation
import Observation

struct SonosDisabledProfiles {
    static let storageKey = SonosSoundProfilesStore.disabledStorageKey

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
        for (name, rows) in raw {
            if let kind = SonosProfileKind(rawValue: name) {
                result[kind] = SonosSoundProfiles.normalizeRows(rows)
            }
        }
        return result
    }

    func save(_ value: [SonosProfileKind: [SonosProfileChange]]) {
        let raw = Dictionary(uniqueKeysWithValues: value.map { ($0.key.rawValue, $0.value) })
        guard let data = try? JSONEncoder().encode(raw) else { return }
        defaults.set(data, forKey: key)
    }
}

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

enum SonosArtKind: Hashable { case soundbar, sub, spatial, box }

struct SonosSettingInfo: Sendable {
    enum Group: Hashable { case speaker, sub, surrounds, volume }

    let setting: SonosSetting
    let group: Group
    let art: SonosArtKind?

    var range: ClosedRange<Int> { setting.range }

    var words: [Int: LocalizedStringResource] {
        switch setting {
        case .nightMode, .loudness, .trueplay: [0: "Off", 1: "On"]
        case .speechEnhancement: [0: "Off", 1: "Low", 2: "Medium", 3: "High", 4: "Max"]
        case .musicSurroundMode: [0: "Ambient", 1: "Full"]
        default: [:]
        }
    }

    var isFewLevels: Bool { range.count <= 10 }

    var name: LocalizedStringResource {
        switch setting {
        case .volume, .volumeLimit: "Highest volume at start"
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

    var reach: Int { range.upperBound }

    var options: [Int] { Array(range.lowerBound...reach) }

    func clamped(_ value: Int) -> Int {
        min(max(value, range.lowerBound), reach)
    }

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

    static let order: [SonosSetting] = [
        .speechEnhancement, .nightMode, .heightLevel, .tvDialogSync, .bass, .treble, .loudness, .trueplay,
        .subLevel, .surroundLevel, .musicSurroundLevel, .musicSurroundMode, .volume,
    ]
}

enum SonosFlowStep: Equatable {
    case start, looking, found, connected, nothingFound
}

@MainActor
@Observable
final class SonosSettingsModel {
    static let rediscoveryFailureThreshold = 3

    private(set) var step: SonosFlowStep = .start
    private(set) var rooms: [SonosPlayer] = []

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
    @ObservationIgnored private var consecutiveReadFailures = 0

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

    var hasRoom: Bool { profiles.selectedPlayerID != nil }
    var room: SonosPlayer? { rooms.first { $0.id == profiles.selectedPlayerID } }
    var roomName: String? { room?.roomName ?? profiles.selectedRoomName }

    private func update(_ mutate: (inout SonosSoundProfiles) -> Void) {
        profiles.before = store.load().before
        mutate(&profiles)
        store.save(profiles)
    }

    private func updateDisabled(_ mutate: (inout [SonosProfileKind: [SonosProfileChange]]) -> Void) {
        mutate(&disabled)
        disabledStore.save(disabled)
    }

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
            consecutiveReadFailures = 0
            step = rooms.isEmpty ? .nothingFound : .found
        } catch {
            guard !Task.isCancelled else { return }
            rooms = []
            step = .nothingFound
        }
    }

    func stopSearching() {
        searchTask?.cancel()
        searchTask = nil
        if step == .looking { step = .start }
    }

    func backToStart() {
        stopSearching()
        step = .start
    }

    nonisolated static func ordered(_ players: [SonosPlayer]) -> [SonosPlayer] {
        players.enumerated().sorted { a, b in
            if a.element.isHomeTheater != b.element.isHomeTheater { return a.element.isHomeTheater }
            return a.offset < b.offset
        }.map(\.element)
    }

    @discardableResult
    func choose(_ player: SonosPlayer) -> Task<Void, Never>? {
        let release = profiles.selectedPlayerID == player.id ? nil : releaseRoom()
        update {
            if $0.selectedPlayerID != player.id { $0.before = nil }
            $0.selectedPlayerID = player.id
            $0.selectedRoomName = player.roomName
        }
        liveState = nil
        consecutiveReadFailures = 0
        restoreFailed = false
        step = .connected
        return release
    }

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
        consecutiveReadFailures = 0
        restoreFailed = false
        step = .start
        return release
    }

    private func releaseRoom() -> Task<Void, Never>? {
        guard let room, let before = store.load().before else { return nil }
        let owed = SonosSettingsSnapshot(before.values.filter { $0.key != .volume })
        guard !owed.isEmpty else { return nil }
        let applier = SonosProfileApplier(controller: control)
        return Task { _ = try? await applier.restore(owed, on: room) }
    }

    var hasSoundProfiles: Bool {
        profiles.changes.values.contains { !$0.isEmpty } || disabled.values.contains { !$0.isEmpty }
    }

    func chooseAnother() {
        step = rooms.isEmpty ? .start : .found
    }

    func refreshLive() async {
        guard let room else { return }
        do {
            let state = try await control.state(of: room)
            guard !Task.isCancelled else { return }
            consecutiveReadFailures = 0
            liveState = state
        } catch {
            guard !Task.isCancelled else { return }
            recordReadFailure()
        }
    }

    func refreshNowLive() async {
        guard let room else { return }
        do {
            async let reading = control.volume(of: room)
            async let format = control.format(of: room)
            let volumeReading = try await reading
            let receivedFormat = await format
            guard !Task.isCancelled else { return }
            consecutiveReadFailures = 0
            var next = liveState ?? SonosLiveState(volume: volumeReading.volume, isMuted: volumeReading.isMuted)
            next.volume = volumeReading.volume
            next.isMuted = volumeReading.isMuted
            next.format = receivedFormat
            liveState = next
        } catch {
            guard !Task.isCancelled else { return }
            recordReadFailure()
        }
    }

    private func recordReadFailure() {
        consecutiveReadFailures += 1
        liveState = nil
        if consecutiveReadFailures >= Self.rediscoveryFailureThreshold {
            rooms = []
        }
    }

    func pollLive(
        interval: Duration = .seconds(1),
        retry: Duration = .seconds(10),
        longestRetry: Duration = .seconds(300),
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await SonosTimer.sleep(for: $0) }
    ) async {
        var retryWait = retry
        while !Task.isCancelled {
            if room == nil, hasRoom {
                await runSearch()
                guard !Task.isCancelled else { return }
                if room == nil {
                    try? await sleep(retryWait)
                    retryWait = min(retryWait * 2, longestRetry)
                    continue
                }
                retryWait = retry
            }
            if tab == .now {
                await refreshNowLive()
            } else if liveState == nil {
                await refreshLive()
            }
            try? await sleep(tab == .now ? interval : max(interval, .seconds(5)))
        }
    }

    func liveValue(for setting: SonosSetting) -> Int? {
        setting == .volumeLimit ? liveState?.volume : liveState?.value(for: setting)
    }

    var showsVolumeOnScreen: Bool {
        get { profiles.showVolumeOnScreen }
        set { update { $0.showVolumeOnScreen = newValue } }
    }

    var formatLabelMode: SonosFormatLabelMode {
        get { profiles.formatLabelMode }
        set { update { $0.formatLabelMode = newValue } }
    }

    func cycleFormatLabelMode() {
        let all = SonosFormatLabelMode.allCases
        let next = all[((all.firstIndex(of: formatLabelMode) ?? 0) + 1) % all.count]
        formatLabelMode = next
    }

    var nightStartHour: Int { profiles.nightSchedule.startMinutes / 60 }
    var nightEndHour: Int { profiles.nightSchedule.endMinutes / 60 }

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

    private func rows(for kind: SonosProfileKind) -> [SonosProfileChange] {
        let stored = kind == .night ? profiles.changes(for: .night) : (disabled[kind] ?? profiles.changes(for: kind))
        return SonosSoundProfiles.normalizeRows(stored)
    }

    private func setRows(_ rows: [SonosProfileChange], for kind: SonosProfileKind) {
        let normalized = SonosSoundProfiles.normalizeRows(rows)
        if kind != .night, disabled[kind] != nil {
            updateDisabled { $0[kind] = normalized }
        } else {
            update { $0.changes[kind] = normalized }
        }
    }

    func changes(in tab: SonosTab) -> [SonosProfileChange] {
        guard let kind = tab.kind else { return [] }
        let stored = rows(for: kind)
        return SonosSettingInfo.order.compactMap { setting in stored.first { $0.setting == setting } }
    }

    func value(of setting: SonosSetting, in tab: SonosTab) -> Int? {
        let canonical: SonosSetting = setting == .volumeLimit ? .volume : setting
        return changes(in: tab).first { $0.setting == canonical }?.value
    }

    func addable(in tab: SonosTab) -> [SonosSetting] {
        guard tab.kind != nil else { return [] }
        let used = Set(changes(in: tab).compactMap(\.setting))
        return SonosSettingInfo.order.filter { !used.contains($0) && isOffered($0) }
    }

    func canAdd(_ setting: SonosSetting, in tab: SonosTab) -> Bool {
        addable(in: tab).contains(setting) && !(setting == .trueplay && isTrueplayUntuned)
    }

    func canAddAny(in tab: SonosTab) -> Bool {
        addable(in: tab).contains { canAdd($0, in: tab) }
    }

    func isOffered(_ setting: SonosSetting) -> Bool {
        guard let members = room?.groupMembers, !members.isEmpty else { return true }
        let isSub: (String) -> Bool = { $0.localizedCaseInsensitiveContains("Sub") }
        switch setting {
        case .subLevel: return members.contains(where: isSub)
        case .surroundLevel, .musicSurroundLevel, .musicSurroundMode: return members.filter { !isSub($0) }.count > 1
        default: return true
        }
    }

    func add(_ setting: SonosSetting, to tab: SonosTab) {
        let canonical: SonosSetting = setting == .volumeLimit ? .volume : setting
        guard let kind = tab.kind, canAdd(canonical, in: tab) else { return }
        let start = SonosSettingInfo.info(for: canonical).clamped(liveValue(for: canonical) ?? Self.fallbackStart(canonical))
        setRows(rows(for: kind) + [SonosProfileChange(setting: canonical, value: start)], for: kind)
    }

    nonisolated static func fallbackStart(_ setting: SonosSetting) -> Int {
        (setting == .volume || setting == .volumeLimit) ? 35 : 0
    }

    var isTrueplayUntuned: Bool { liveState?.isTrueplayTuned == false }

    func set(_ setting: SonosSetting, to value: Int, in tab: SonosTab) {
        let canonical: SonosSetting = setting == .volumeLimit ? .volume : setting
        guard let kind = tab.kind else { return }
        let clamped = SonosSettingInfo.info(for: canonical).clamped(value)
        setRows(rows(for: kind).map {
            $0.setting == canonical ? SonosProfileChange(id: $0.id, setting: canonical, value: clamped) : $0
        }, for: kind)
    }

    func remove(_ setting: SonosSetting, from tab: SonosTab) {
        let canonical: SonosSetting = setting == .volumeLimit ? .volume : setting
        guard let kind = tab.kind else { return }
        setRows(rows(for: kind).filter { $0.setting != canonical }, for: kind)
    }

    func clear(_ tab: SonosTab) {
        guard let kind = tab.kind else { return }
        setRows([], for: kind)
    }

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
