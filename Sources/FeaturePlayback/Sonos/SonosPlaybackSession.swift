import CoreModels
import CoreNetworking
import Foundation
import Observation

/// Reads the home-theater speaker once a second while the player is open, shows the volume
/// toast when it moves, and applies the sound profile for what is playing, including the
/// Night switch on the transport. All writes go through `SonosControlling` and are undone by
/// `finish()`.
@MainActor
@Observable
public final class SonosPlaybackSession {
    /// The last reading from the speaker; nil until the first poll succeeds.
    public private(set) var live: SonosLiveState?
    public private(set) var isNightOn = false
    /// The toast on screen now, if any.
    public private(set) var toast: SonosToast?
    static let unreachableFailureThreshold = 2
    /// False after consecutive failed polls (or a single failed baseline read, or a dropped healthy event stream);
    /// true again after the next good read or pushed event.
    public private(set) var isReachable = true
    @ObservationIgnored private(set) var consecutiveReadFailures = 0
    var speakerScale: Int?
    var speakerClient: SonosClient? { controller as? SonosClient }

    @ObservationIgnored public let player: SonosPlayer
    @ObservationIgnored public var showsVolume: Bool
    @ObservationIgnored public var showsFormat: Bool
    @ObservationIgnored var contentBadges: [MediaBadge] = []
    /// Clock time Night lasts until, as shown ("07:00").
    @ObservationIgnored public var nightEnds: String
    @ObservationIgnored public var nightChanges: [SonosPlaybackChange]

    @ObservationIgnored private let controller: any SonosControlling
    @ObservationIgnored private let interval: Duration
    @ObservationIgnored private let toastDuration: Duration
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void
    @ObservationIgnored private var base = SonosProfileLayer()
    @ObservationIgnored private var night = SonosProfileLayer()
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var toastTask: Task<Void, Never>?
    @ObservationIgnored private var toastGeneration = 0
    @ObservationIgnored private var readsSinceFullState = 0
    /// True while the speaker pushes its volume changes (`SonosVolumeEventHub`); polling then only backs it up.
    @ObservationIgnored var hasEvents = false
    /// Counts pushed changes, so a read that was already under way when one arrived does not put the old level back.
    @ObservationIgnored private var eventCount = 0
    /// The app-wide session stays quiet while a player shows its own toast.
    @ObservationIgnored var isAppWide = false
    /// Changes Plozz itself just wrote are not announced as volume changes.
    @ObservationIgnored private var quietUntil = ContinuousClock.now
    @ObservationIgnored private var eventsTask: Task<Void, Never>?
    /// Receives the speaker's values from before Plozz's unrestored changes, or nil once all are back. Saved, they
    /// outlive an app that is closed in the middle of a title.
    @ObservationIgnored var keepOriginals: @MainActor (SonosSettingsSnapshot?) -> Void = { _ in }
    /// Originals whose restoring write did not reach the speaker.
    @ObservationIgnored private var unrestored: [SonosSetting: Int] = [:]
    @ObservationIgnored private var lastChange: Task<Void, Never>?
    @ObservationIgnored private var isFinished = false

    public init(
        player: SonosPlayer,
        controller: any SonosControlling,
        nightChanges: [SonosPlaybackChange] = [],
        nightEnds: String = "07:00",
        showsVolume: Bool = true,
        showsFormat: Bool = true,
        interval: Duration = .seconds(1),
        toastDuration: Duration = .milliseconds(1600),
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.player = player
        self.controller = controller
        self.nightChanges = nightChanges
        self.nightEnds = nightEnds
        self.showsVolume = showsVolume
        self.showsFormat = showsFormat
        self.interval = interval
        self.toastDuration = toastDuration
        self.sleep = sleep
    }

    // MARK: Polling

    /// Starts reading the speaker: once a second until its events arrive, then a slow check every 15 s. Call when the player appears; idempotent.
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

    // MARK: Events

    /// Subscribes to the speaker's volume events so the toast follows a change at once.
    func attachEvents() {
        guard eventsTask == nil else { return }
        eventsTask = Task { [weak self] in
            // Detached before this ran: subscribing now would leave a connection nobody closes.
            guard let self, !Task.isCancelled else { return }
            // Events count as working once the first one arrives (`receive`); until then polling stays quick.
            _ = await SonosVolumeEventHub.shared.attach(self)
        }
    }

    func detachEvents() {
        eventsTask?.cancel()
        eventsTask = nil
        hasEvents = false
        SonosVolumeEventHub.shared.detach(self)
    }

    /// Called when the shared WebSocket drops. If events had been arriving, mark the session unreachable so the
    /// monitor can reconnect/rediscover instead of assuming the event stream is still healthy.
    func handleEventsDropped() {
        let wasHealthy = hasEvents
        hasEvents = false
        if wasHealthy { isReachable = false }
    }

    /// A pushed volume or mute change.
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
        if announce, showsVolume, ContinuousClock.now >= quietUntil { showVolumeToast() }
    }

    /// One read. A change of volume or mute shows the toast when `announce` is set.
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
            if announce, showsVolume, let previous,
               previous.volume != fresh.volume || previous.isMuted != fresh.isMuted {
                showVolumeToast()
            }
        } catch {
            recordReadFailure("state")
        }
    }

    /// One poll: the volume and mute only, with the full state (the format line, Night) read every 20th time or when
    /// nothing is known yet. The full read is many requests and waits for the slowest, which made the toast lag.
    /// With healthy WebSocket events the idle app-wide monitor only sends a lightweight volume/reachability check,
    /// avoiding 14 concurrent SOAP requests every 15 seconds.
    public func poll(announce: Bool) async {
        let needsFullState = live == nil
            || (!isAppWide && !hasEvents && readsSinceFullState >= 20)
            || (!isAppWide && hasEvents && readsSinceFullState >= 4)
        guard !needsFullState else {
            readsSinceFullState = 0
            await refresh(announce: announce)
            return
        }
        readsSinceFullState += 1
        do {
            let eventsBefore = eventCount
            let reading = try await controller.volume(of: player)
            recordReadSuccess()
            guard eventCount == eventsBefore, var updated = live, updated.volume != reading.volume || updated.isMuted != reading.isMuted else { return }
            updated.volume = reading.volume
            updated.isMuted = reading.isMuted
            live = updated
            if announce, showsVolume { showVolumeToast() }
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

    // MARK: Profiles

    /// Applies the profile for what is starting. Night's own profile is the Night switch.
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

    /// Changes to the speaker run one at a time, in the order they were asked for, and to the end: a Night press
    /// still being written when the player closes is finished first and then undone.
    private func changeSpeaker(_ change: @escaping @MainActor () async -> Void) async {
        let previous = lastChange
        let task = Task { @MainActor in
            await previous?.value
            await change()
        }
        lastChange = task
        await task.value
    }

    /// Puts back what an earlier run of the app left changed because it was closed mid-title. The volume stays where
    /// it is: a profile never makes the room louder, and nobody knows who set it since.
    func recover(_ before: SonosSettingsSnapshot) async {
        await changeSpeaker { [self] in
            guard !isFinished else { return }
            unrestored = before.values.filter { $0.key != .volume }
            await putBack(unrestored)
        }
    }

    /// Writes values that are still owed to the speaker. What gets no answer stays in `unrestored`.
    private func putBack(_ owed: [SonosSetting: Int]) async {
        guard let state = await currentState() else { return }
        let writes = SonosSetting.allCases.compactMap { setting -> SonosPlaybackChange? in
            // A value the speaker did not report this time is written all the same, or it would be lost.
            guard let saved = owed[setting], state.value(for: setting) != saved else { return nil }
            return SonosPlaybackChange(setting: setting, value: saved)
        }
        let failed = await send(writes)
        for setting in owed.keys where !failed.contains(setting) { unrestored[setting] = nil }
        saveOriginals()
    }

    /// The moon button / Night row. Turning it on lowers only what the profile says; turning it
    /// off puts back what it changed and leaves the profile for the title as it was.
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

    /// Puts the speaker back to how it was before the session and stops polling.
    public func finish() async {
        endPolling()
        toastTask?.cancel()
        toast = nil
        await changeSpeaker { [self] in
            isFinished = true
            // Left over from a Night that could not be undone, or from an earlier run: one more try. A volume is not
            // among them, as nobody knows who set it since.
            let owed = unrestored.filter { $0.key != .volume }
            await restore(\.night)
            await restore(\.base)
            if !owed.isEmpty { await putBack(owed) }
            isNightOn = false
        }
    }

    // MARK: Toast

    private func showVolumeToast() {
        guard let live else { return }
        present(.volume(
            room: player.roomName, level: live.volume, isMuted: live.isMuted,
            badges: showsFormat ? contentBadges : [],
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

    // MARK: Writing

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
        let writes = owned.restorePlan(state: fresh ?? live, isFresh: fresh != nil)
        self[keyPath: layer] = SonosProfileLayer()
        let failed = await send(writes)
        // A value still owed from before this layer is the real one: it stays until it is written back.
        for (setting, value) in owned.originals where setting == .volume || unrestored[setting] == nil {
            // Undoing Night can fail for a setting the title's profile also holds: that one's original is the real one.
            unrestored[setting] = failed.contains(setting) && base.originals[setting] == nil ? value : nil
        }
        saveOriginals()
    }

    /// The oldest value wins: one that could not be put back, then what the title's profile found, then Night's.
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

    /// Returns the settings that never got an answer. One the speaker refused is not worth trying again.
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
}
