import CoreModels
import CoreNetworking
import Foundation
import Observation

@MainActor
@Observable
public final class SonosPlaybackSession {
    public private(set) var live: SonosLiveState?
    public private(set) var isNightOn = false
    public private(set) var toast: SonosToast?
    static let unreachableFailureThreshold = 2
    public private(set) var isReachable = true
    @ObservationIgnored private(set) var consecutiveReadFailures = 0
    var speakerScale: Int?
    var speakerClient: SonosClient? { controller as? SonosClient }

    @ObservationIgnored public let player: SonosPlayer
    @ObservationIgnored public var showsVolume: Bool
    @ObservationIgnored public var formatLabelMode: SonosFormatLabelMode
    @ObservationIgnored public var showsFormat: Bool {
        get { formatLabelMode != .never }
        set { formatLabelMode = newValue ? (formatLabelMode == .never ? .always : formatLabelMode) : .never }
    }
    @ObservationIgnored var contentBadges: [MediaBadge] = []
    @ObservationIgnored private var lastShownBadges: [MediaBadge]?
    @ObservationIgnored public var nightEnds: String
    @ObservationIgnored public var nightChanges: [SonosPlaybackChange]

    @ObservationIgnored private let controller: any SonosControlling
    @ObservationIgnored private let interval: Duration
    @ObservationIgnored private let toastDuration: Duration
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void
    @ObservationIgnored private var base = SonosProfileLayer()
    @ObservationIgnored private var night = SonosProfileLayer()
    @ObservationIgnored nonisolated(unsafe) private var pollTask: Task<Void, Never>?
    @ObservationIgnored nonisolated(unsafe) private var toastTask: Task<Void, Never>?
    @ObservationIgnored private var toastGeneration = 0
    @ObservationIgnored private var readsSinceFullState = 0
    @ObservationIgnored var hasEvents = false
    @ObservationIgnored private var eventCount = 0
    @ObservationIgnored var isAppWide = false
    @ObservationIgnored private var quietUntil = ContinuousClock.now
    @ObservationIgnored nonisolated(unsafe) private var eventsTask: Task<Void, Never>?
    @ObservationIgnored var keepOriginals: @MainActor (SonosSettingsSnapshot?) -> Void = { _ in }
    @ObservationIgnored private var unrestored: [SonosSetting: Int] = [:]
    @ObservationIgnored nonisolated(unsafe) private var lastChange: Task<Void, Never>?
    @ObservationIgnored private var isFinished = false

    public init(
        player: SonosPlayer,
        controller: any SonosControlling,
        nightChanges: [SonosPlaybackChange] = [],
        nightEnds: String = "07:00",
        showsVolume: Bool = true,
        showsFormat: Bool = true,
        formatLabelMode: SonosFormatLabelMode? = nil,
        interval: Duration = .seconds(1),
        toastDuration: Duration = .milliseconds(1600),
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await SonosTimer.sleep(for: $0) }
    ) {
        self.player = player
        self.controller = controller
        self.nightChanges = nightChanges
        self.nightEnds = nightEnds
        self.showsVolume = showsVolume
        self.formatLabelMode = formatLabelMode ?? (showsFormat ? .always : .never)
        self.interval = interval
        self.toastDuration = toastDuration
        self.sleep = sleep
    }

    deinit {
        pollTask?.cancel()
        toastTask?.cancel()
        eventsTask?.cancel()
        lastChange?.cancel()
    }

    public func beginPolling() {
        guard pollTask == nil else { return }
        attachEvents()
        pollTask = Task { [weak self, interval, sleep] in
            while !Task.isCancelled {
                await self?.poll(announce: true)
                guard self != nil else { return }
                let wait = self?.hasEvents == true ? Duration.seconds(15) : interval
                try? await sleep(wait)
            }
        }
    }

    public func endPolling() {
        pollTask?.cancel()
        pollTask = nil
        detachEvents()
    }

    func attachEvents() {
        guard eventsTask == nil else { return }
        eventsTask = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            _ = await SonosVolumeEventHub.shared.attach(self)
        }
    }

    func detachEvents() {
        eventsTask?.cancel()
        eventsTask = nil
        hasEvents = false
        SonosVolumeEventHub.shared.detach(self)
    }

    func handleEventsDropped() {
        hasEvents = false
    }

    func receive(_ event: SonosVolumeEvent) {
        if eventsTask != nil { hasEvents = true }
        recordReadSuccess()
        guard var updated = live else { return }
        eventCount += 1
        let volume = event.volume ?? updated.volume
        let muted = event.isMuted ?? updated.isMuted
        guard volume != updated.volume || muted != updated.isMuted else { return }
        updated.volume = volume
        updated.isMuted = muted
        live = updated
        let announce = isAppWide ? SonosPlaybackActivity.runningSessions == 0 : true
        if ContinuousClock.now >= quietUntil {
            base.discardVolumeRestore()
            night.discardVolumeRestore()
            if announce, showsVolume { showVolumeToast() }
        }
    }

    public func refresh(announce: Bool) async {
        do {
            let eventsBefore = eventCount
            var fresh = try await controller.state(of: player)
            let previous = live
            if eventCount != eventsBefore, let previous {
                fresh.volume = previous.volume
                fresh.isMuted = previous.isMuted
            }
            live = fresh
            recordReadSuccess()
            if let previous, previous.volume != fresh.volume || previous.isMuted != fresh.isMuted {
                if ContinuousClock.now >= quietUntil {
                    base.discardVolumeRestore()
                    night.discardVolumeRestore()
                }
                if announce, showsVolume { showVolumeToast() }
            }
        } catch {
            recordReadFailure("state")
        }
    }

    public func poll(announce: Bool) async {
        let needsFullState = live == nil
            || (!isAppWide && !hasEvents && readsSinceFullState >= 20)
            || (!isAppWide && hasEvents && readsSinceFullState >= 4)
        guard !needsFullState else {
            readsSinceFullState = 0
            await refresh(announce: announce && ContinuousClock.now >= quietUntil)
            return
        }
        readsSinceFullState += 1
        do {
            let eventsBefore = eventCount
            let reading = try await controller.volume(of: player)
            recordReadSuccess()
            guard eventCount == eventsBefore, var updated = live,
                  updated.volume != reading.volume || updated.isMuted != reading.isMuted else { return }
            updated.volume = reading.volume
            updated.isMuted = reading.isMuted
            live = updated
            if ContinuousClock.now >= quietUntil {
                base.discardVolumeRestore()
                night.discardVolumeRestore()
                if announce, showsVolume { showVolumeToast() }
            }
        } catch {
            recordReadFailure("volume")
        }
    }

    private func recordReadSuccess() {
        consecutiveReadFailures = 0
        isReachable = true
    }

    private func recordReadFailure(_ kind: String) {
        consecutiveReadFailures += 1
        if live == nil || consecutiveReadFailures >= Self.unreachableFailureThreshold {
            if isReachable { PlozzLog.playback.debug("Sonos speaker did not answer a \(kind) read.") }
            isReachable = false
        } else {
            PlozzLog.playback.debug("Sonos speaker missed a \(kind) read (\(self.consecutiveReadFailures)/\(Self.unreachableFailureThreshold)).")
        }
    }

    public func apply(kind: SonosProfileKind, changes: [SonosPlaybackChange]) async {
        if kind == .night {
            nightChanges = changes
            await setNight(true)
        } else {
            await changeSpeaker { [self] in
                guard !isFinished else { return }
                await write(changes, into: \.base)
                await refresh(announce: false)
            }
        }
    }

    func startInitialProfiles(
        recover before: SonosSettingsSnapshot?,
        titleChanges: [SonosPlaybackChange],
        nightActive: Bool,
        nightChanges: [SonosPlaybackChange]
    ) async -> Bool {
        var didWrite = false
        await changeSpeaker { [self] in
            guard !isFinished, !Task.isCancelled else { return }
            let owed = before?.values.filter { $0.key != .volume } ?? [:]
            if !owed.isEmpty { unrestored = owed }

            let activeNight = nightActive ? nightChanges : []
            guard !owed.isEmpty || !titleChanges.isEmpty || !activeNight.isEmpty else { return }

            guard let initial = await currentState() else {
                saveOriginals()
                return
            }
            guard !Task.isCancelled else { return }

            var virtualState = initial
            var netOrder: [SonosSetting] = []
            var netValues: [SonosSetting: Int] = [:]

            func queue(_ setting: SonosSetting, _ value: Int) {
                if netValues[setting] == nil { netOrder.append(setting) }
                netValues[setting] = value
                Self.applyLocally(setting, value, to: &virtualState)
            }

            let baseSettings = Set(titleChanges.map(\.setting))
            let nightSettings = Set(activeNight.map(\.setting))

            for setting in SonosSetting.allCases {
                guard let saved = owed[setting] else { continue }
                if !baseSettings.contains(setting) && !nightSettings.contains(setting) {
                    if initial.value(for: setting) != saved {
                        queue(setting, saved)
                    } else {
                        unrestored[setting] = nil
                    }
                } else {
                    Self.applyLocally(setting, saved, to: &virtualState)
                }
            }

            if !titleChanges.isEmpty {
                let planned = base.plan(titleChanges, state: virtualState)
                for change in planned {
                    if let trueOriginal = owed[change.setting] {
                        base.recordOverride(setting: change.setting, original: trueOriginal, written: change.value)
                        unrestored[change.setting] = nil
                    }
                    if initial.value(for: change.setting) != change.value {
                        queue(change.setting, change.value)
                    }
                }
                for change in titleChanges where owed[change.setting] != nil && base.originals[change.setting] == nil {
                    if let trueOriginal = owed[change.setting] {
                        base.recordOverride(setting: change.setting, original: trueOriginal, written: change.value)
                        unrestored[change.setting] = nil
                    }
                }
            }

            if nightActive, !activeNight.isEmpty {
                let planned = night.plan(activeNight, state: virtualState)
                for change in planned {
                    if let trueOriginal = owed[change.setting], base.originals[change.setting] == nil {
                        night.recordOverride(setting: change.setting, original: trueOriginal, written: change.value)
                        unrestored[change.setting] = nil
                    }
                    if initial.value(for: change.setting) != change.value {
                        queue(change.setting, change.value)
                    }
                }
                isNightOn = true
            }

            let netWrites = netOrder.compactMap { setting in
                netValues[setting].map { SonosPlaybackChange(setting: setting, value: $0) }
            }
            saveOriginals()
            guard !netWrites.isEmpty else {
                if isNightOn, showsVolume { present(nightToast()) }
                return
            }
            didWrite = true
            var updatedLive = initial
            let failed = await sendCancellable(netWrites) { written in
                Self.applyLocally(written.setting, written.value, to: &updatedLive)
            }
            live = updatedLive
            for setting in owed.keys where !failed.contains(setting) && !baseSettings.contains(setting) && !nightSettings.contains(setting) {
                unrestored[setting] = nil
            }
            saveOriginals()
            if !Task.isCancelled, isNightOn, showsVolume { present(nightToast()) }
        }
        return didWrite
    }

    private func changeSpeaker(_ change: @escaping @MainActor () async -> Void) async {
        let previous = lastChange
        let task = Task { @MainActor in
            await previous?.value
            await change()
        }
        lastChange = task
        await task.value
    }

    func recover(_ before: SonosSettingsSnapshot) async {
        await changeSpeaker { [self] in
            guard !isFinished else { return }
            unrestored = before.values.filter { $0.key != .volume }
            await putBack(unrestored)
        }
    }

    private func putBack(_ owed: [SonosSetting: Int]) async {
        guard let state = await currentState() else { return }
        let writes = SonosSetting.allCases.compactMap { setting -> SonosPlaybackChange? in
            guard let saved = owed[setting], state.value(for: setting) != saved else { return nil }
            return SonosPlaybackChange(setting: setting, value: saved)
        }
        let failed = await send(writes)
        for setting in owed.keys where !failed.contains(setting) { unrestored[setting] = nil }
        saveOriginals()
    }

    public func setNight(_ on: Bool) async {
        await changeSpeaker { [self] in await switchNight(on) }
    }

    public func toggleNight() async {
        await changeSpeaker { [self] in await switchNight(!isNightOn) }
    }

    private func switchNight(_ on: Bool) async {
        guard !isFinished, on != isNightOn else { return }
        if on {
            await write(nightChanges, into: \.night)
            isNightOn = true
            await refresh(announce: false)
            if showsVolume { present(nightToast()) }
        } else {
            await restore(\.night)
            isNightOn = false
            await refresh(announce: false)
            if showsVolume { showVolumeToast() }
        }
    }

    public func finish() async {
        endPolling()
        toastTask?.cancel()
        toast = nil
        await changeSpeaker { [self] in
            isFinished = true
            let owed = unrestored.filter { $0.key != .volume }
            await restore(\.night)
            await restore(\.base)
            if !owed.isEmpty { await putBack(owed) }
            isNightOn = false
        }
    }

    private func showVolumeToast() {
        guard let live else { return }
        let badges: [MediaBadge]
        switch formatLabelMode {
        case .never:
            badges = []
        case .always:
            badges = contentBadges
        case .whenItChanges:
            if contentBadges.isEmpty {
                lastShownBadges = nil
                badges = []
            } else if lastShownBadges == contentBadges {
                badges = []
            } else {
                lastShownBadges = contentBadges
                badges = contentBadges
            }
        }
        present(.volume(
            room: player.roomName, level: live.volume, isMuted: live.isMuted,
            badges: badges,
            nightLimit: isNightOn ? nightChanges.first { $0.setting == .volume }?.value : nil,
            nightUntil: isNightOn ? nightEnds : nil
        ))
    }

    private func nightToast() -> SonosToast {
        func value(_ setting: SonosSetting) -> Int? { nightChanges.first { $0.setting == setting }?.value }
        return .nightOn(
            until: nightEnds, nightSound: value(.nightMode) == 1,
            subLevel: value(.subLevel), volumeLimit: value(.volume)
        )
    }

    private func present(_ content: SonosToast) {
        toast = content
        toastGeneration += 1
        let generation = toastGeneration
        toastTask?.cancel()
        toastTask = Task { [weak self, toastDuration, sleep] in
            try? await sleep(toastDuration)
            guard !Task.isCancelled, let self, self.toastGeneration == generation else { return }
            self.toast = nil
        }
    }

    private func write(_ changes: [SonosPlaybackChange], into layer: ReferenceWritableKeyPath<SonosPlaybackSession, SonosProfileLayer>) async {
        guard !changes.isEmpty else { return }
        guard let state = await currentState() else { return }
        let writes = self[keyPath: layer].plan(changes, state: state)
        guard !writes.isEmpty else { return }
        saveOriginals()
        await send(writes)
    }

    private func restore(_ layer: ReferenceWritableKeyPath<SonosPlaybackSession, SonosProfileLayer>) async {
        let owned = self[keyPath: layer]
        guard !owned.isEmpty else { return }
        let fresh = try? await controller.state(of: player)
        if let fresh { live = fresh }
        if layer == \.night, owned.originals[.volume] != nil {
            if let fresh {
                if fresh.isMuted || fresh.volume != owned.written[.volume] {
                    base.discardVolumeRestore()
                }
            } else {
                base.discardVolumeRestore()
            }
        }
        let writes = owned.restorePlan(state: fresh ?? live, isFresh: fresh != nil)
        self[keyPath: layer] = SonosProfileLayer()
        let failed = await send(writes)
        for (setting, value) in owned.originals where setting == .volume || unrestored[setting] == nil {
            unrestored[setting] = failed.contains(setting) && base.originals[setting] == nil ? value : nil
        }
        saveOriginals()
    }

    private func saveOriginals() {
        let originals = night.originals
            .merging(base.originals) { _, older in older }
            .merging(unrestored) { _, older in older }
        keepOriginals(originals.isEmpty ? nil : SonosSettingsSnapshot(originals))
    }

    private func currentState() async -> SonosLiveState? {
        if let fresh = try? await controller.state(of: player) {
            live = fresh
            return fresh
        }
        return live
    }

    @discardableResult
    private func send(_ writes: [SonosPlaybackChange]) async -> Set<SonosSetting> {
        var failed = Set<SonosSetting>()
        quietUntil = ContinuousClock.now + .milliseconds(1500)
        for change in writes {
            do {
                try await controller.set(change.setting, to: change.value, on: player)
            } catch {
                PlozzLog.playback.debug("Sonos setting write failed: \(change.setting.rawValue)")
                if case .fault = error as? SonosError { continue }
                failed.insert(change.setting)
            }
        }
        return failed
    }

    private func sendCancellable(
        _ writes: [SonosPlaybackChange],
        onWritten: (SonosPlaybackChange) -> Void
    ) async -> Set<SonosSetting> {
        var failed = Set<SonosSetting>()
        quietUntil = ContinuousClock.now + .milliseconds(1500)
        for change in writes {
            if Task.isCancelled {
                failed.insert(change.setting)
                continue
            }
            do {
                try await controller.set(change.setting, to: change.value, on: player)
                onWritten(change)
            } catch {
                PlozzLog.playback.debug("Sonos setting write failed: \(change.setting.rawValue)")
                if case .fault = error as? SonosError { continue }
                failed.insert(change.setting)
            }
        }
        return failed
    }

    nonisolated private static func applyLocally(_ setting: SonosSetting, _ value: Int, to state: inout SonosLiveState) {
        switch setting {
        case .volume: state.volume = value
        case .nightMode: state.nightMode = value != 0
        case .speechEnhancement:
            state.speechLevel = value
            state.speechEnhancement = value != 0
        case .tvDialogSync: state.tvDialogSync = value
        case .surroundLevel: state.surroundLevel = value
        case .musicSurroundLevel: state.musicSurroundLevel = value
        case .subLevel: state.subLevel = value
        case .volumeLimit: break
        case .bass: state.bass = value
        case .treble: state.treble = value
        case .loudness: state.loudness = value != 0
        case .trueplay: state.trueplay = value != 0
        case .heightLevel: state.heightLevel = value
        case .musicSurroundMode: state.musicSurroundMode = value
        }
    }
}
