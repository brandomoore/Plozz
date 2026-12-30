import CoreModels
import CoreNetworking
import Foundation

/// What a player hands the Sonos session when it opens: derived from the household's saved
/// profiles, the kind of title and the time of day. Pure data so it can be tested.
public struct SonosPlaybackPlan: Equatable, Sendable {
    public var roomID: String
    /// The title's own kind, used for `titleChanges`.
    public var titleKind: SonosProfileKind
    /// The profile to apply now: `.night` while the schedule is on and active, else the
    /// title's kind. `nil` when there is nothing to write.
    public var appliedKind: SonosProfileKind?
    public var titleChanges: [SonosPlaybackChange]
    public var nightChanges: [SonosPlaybackChange]
    public var isNightActive: Bool
    /// Clock time Night lasts until ("07:00").
    public var nightEnds: String
    public var showsVolume: Bool
    public var showsFormat: Bool
}

public enum SonosPlaybackStart {
    /// The plan for a title of `kind` starting at `date`; `nil` when no room is chosen.
    public static func plan(
        profiles: SonosSoundProfiles, kind: SonosProfileKind, at date: Date, calendar: Calendar = .current
    ) -> SonosPlaybackPlan? {
        guard let roomID = profiles.selectedPlayerID else { return nil }
        let titleKind = kind == .night ? SonosProfileKind.tvShows : kind
        let titleChanges = changes(from: profiles.changes(for: titleKind))
        let nightChanges = changes(from: profiles.changes(for: .night))
        let nightActive = profiles.nightSchedule.isActive(at: date, calendar: calendar)
        let applied: SonosProfileKind? = nightActive ? .night : (titleChanges.isEmpty ? nil : titleKind)
        return SonosPlaybackPlan(
            roomID: roomID,
            titleKind: titleKind,
            appliedKind: applied,
            titleChanges: titleChanges,
            nightChanges: nightChanges,
            isNightActive: nightActive,
            nightEnds: clock(minutes: profiles.nightSchedule.endMinutes),
            showsVolume: profiles.showVolumeOnScreen,
            showsFormat: profiles.formatLabelMode != .never
        )
    }

    /// Rows → writes. "Don't change" rows are dropped, a later row wins per setting, and the
    /// volume limit becomes a `.volume` change (the session only ever lowers volume; when both
    /// a start volume and a limit are set the lower one applies).
    public static func changes(from rows: [SonosProfileChange]) -> [SonosPlaybackChange] {
        var order: [SonosSetting] = []
        var values: [SonosSetting: Int] = [:]
        for row in rows {
            guard let setting = row.setting else { continue }
            let target: SonosSetting = setting == .volumeLimit ? .volume : setting
            let value = target.clamped(row.value)
            if values[target] == nil {
                order.append(target)
                values[target] = value
            } else if target == .volume {
                values[target] = min(values[target] ?? value, value)
            } else {
                values[target] = value
            }
        }
        return order.compactMap { setting in values[setting].map { SonosPlaybackChange(setting: setting, value: $0) } }
    }

    /// What the night schedule asks for between two clock readings: `true` when Night began, `false` when it ended, nil when
    /// neither happened. Night turned on by hand ends at the same time, as its label says, even with the schedule off.
    static func nightChange(
        _ schedule: SonosNightSchedule, from: Date, to: Date, calendar: Calendar = .current
    ) -> Bool? {
        func passed(_ minutes: Int) -> Bool {
            guard let next = calendar.nextDate(
                after: from, matching: DateComponents(hour: minutes / 60, minute: minutes % 60, second: 0),
                matchingPolicy: .nextTime
            ) else { return false }
            return next <= to
        }
        guard from < to, schedule.startMinutes != schedule.endMinutes,
              passed(schedule.endMinutes) || (schedule.isEnabled && passed(schedule.startMinutes)) else { return nil }
        return schedule.isActive(at: to, calendar: calendar)
    }

    /// Keeps `session` on the schedule while a title or channel stays open. Returns when cancelled.
    @MainActor
    static func followNight(
        _ session: SonosPlaybackSession, store: any SonosSoundProfilesStoring = SonosSoundProfilesStore(namespace: nil),
        every interval: Duration = .seconds(30), clock now: () -> Date = { .now }
    ) async {
        var last = now()
        while !Task.isCancelled {
            try? await Task.sleep(for: interval)
            guard !Task.isCancelled else { return }
            let current = now()
            if let on = nightChange(store.load().nightSchedule, from: last, to: current),
               !on || !session.nightChanges.isEmpty {
                await session.setNight(on)
            }
            last = current
        }
    }

    /// "HH:mm" for minutes since midnight.
    public static func clock(minutes: Int) -> String {
        let day = 24 * 60
        let normalized = ((minutes % day) + day) % day
        return String(format: "%02d:%02d", normalized / 60, normalized % 60)
    }

    /// Kind of profile for a video of `kind`.
    public static func profileKind(for kind: MediaItemKind) -> SonosProfileKind {
        switch kind {
        case .movie: .movies
        case .episode: .tvShows
        default: .otherVideo
        }
    }

    // MARK: Launching

    /// Looks for the saved room (at most `discoveryTimeout`), builds the session and applies the
    /// profile. `nil`, silently, when Sonos is not set up or the room is not on the network.
    @MainActor
    public static func launch(
        kind: SonosProfileKind,
        store: any SonosSoundProfilesStoring = SonosSoundProfilesStore(namespace: nil),
        discovery: any SonosDiscovering = SonosClient(),
        controller: any SonosControlling = SonosClient(),
        discoveryTimeout: Duration = .seconds(3),
        now: Date = .now
    ) async -> SonosPlaybackSession? {
        // The last player may still be putting the speaker back. Reading it now would take that player's profile for
        // the room's own settings, and leave it on the speaker for good.
        await SonosPlaybackActivity.pendingFinish?.value
        guard !Task.isCancelled else { return nil }
        let profiles = store.load()
        guard let plan = plan(profiles: profiles, kind: kind, at: now) else {
            PlozzLog.playback.debug("Sonos not set up; playback continues without it.")
            return nil
        }
        let player: SonosPlayer
        if let known = SonosKnownPlayers.player(id: plan.roomID),
           await controller.isPresent(known) {
            // Found already (the app-wide volume monitor or an earlier title): one quick read checks it is still there,
            // so the profile lands within a moment of Play instead of after a network search.
            player = known
        } else {
            guard !Task.isCancelled else { return nil }
            let players: [SonosPlayer]
            do {
                players = try await discovery.discover(timeout: discoveryTimeout)
            } catch {
                PlozzLog.playback.debug("Sonos discovery failed; playback continues without it.")
                return nil
            }
            SonosKnownPlayers.remember(players)
            guard let found = players.first(where: { $0.id == plan.roomID }) else {
                PlozzLog.playback.debug("Saved Sonos room not found; playback continues without it.")
                return nil
            }
            player = found
        }
        guard !Task.isCancelled else { return nil }
        let session = SonosPlaybackSession(
            player: player, controller: controller,
            nightChanges: plan.nightChanges, nightEnds: plan.nightEnds,
            showsVolume: plan.showsVolume, showsFormat: plan.showsFormat
        )
        session.keepOriginals = { before in
            var saved = store.load()
            guard saved.before != before else { return }
            saved.before = before
            store.save(saved)
        }
        var didWrite = false
        if let before = profiles.before {
            guard !Task.isCancelled else { return nil }
            await session.recover(before)
            didWrite = true
        }
        if !plan.titleChanges.isEmpty {
            guard !Task.isCancelled else {
                if didWrite { await SonosPlaybackActivity.finish(session).value }
                return nil
            }
            await session.apply(kind: plan.titleKind, changes: plan.titleChanges)
            didWrite = true
        }
        if plan.isNightActive, !plan.nightChanges.isEmpty {
            guard !Task.isCancelled else {
                if didWrite { await SonosPlaybackActivity.finish(session).value }
                return nil
            }
            await session.apply(kind: .night, changes: plan.nightChanges)
            didWrite = true
        }
        guard !Task.isCancelled else {
            if didWrite { await SonosPlaybackActivity.finish(session).value }
            return nil
        }
        return session
    }
}

/// Speakers found this run, by id, so starting a title does not search the network again.
@MainActor
enum SonosKnownPlayers {
    private static var players: [String: SonosPlayer] = [:]

    static func player(id: String) -> SonosPlayer? { players[id] }

    @discardableResult
    static func remember(_ found: [SonosPlayer]) -> [SonosPlayer] {
        for player in found { players[player.id] = player }
        return found
    }

    static func forget() { players = [:] }
}

#if canImport(SwiftUI) && canImport(UIKit)
import Observation
import SwiftUI

/// Where a player keeps its Sonos session. Created with the player so a UIKit-hosted
/// transport, which does not inherit the SwiftUI environment, can still be handed it.
@MainActor
@Observable
public final class SonosPlaybackHolder {
    public internal(set) var session: SonosPlaybackSession? {
        didSet { session?.contentBadges = contentBadges }
    }
    @ObservationIgnored var contentBadges: [MediaBadge] = [] {
        didSet { session?.contentBadges = contentBadges }
    }
    @ObservationIgnored fileprivate var run: Task<Void, Never>?
    /// Night as it was when the app was left, so one turned on or off by hand is the same on return.
    @ObservationIgnored fileprivate var nightWhenLeft: (date: Date, isOn: Bool)?

    public init() {}
}

private struct SonosPlaybackModifier: ViewModifier {
    let holder: SonosPlaybackHolder
    let kind: SonosProfileKind?
    let transportVisible: Bool
    let hostsToast: Bool
    let launch: @MainActor (SonosProfileKind) async -> SonosPlaybackSession?
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        // Leaving the app ends the run, so the next app hears the speaker as it was. Returning starts it again.
        let isAway = scenePhase == .background
        let activeKind = isAway ? nil : kind
        content
            .environment(holder.session)
            .overlay {
                if hostsToast, let session = holder.session {
                    SonosToastHost(session: session, transportVisible: transportVisible)
                }
            }
            .onChange(of: isAway) { _, isAway in
                if isAway, let session = holder.session { holder.nightWhenLeft = (.now, session.isNightOn) }
            }
            .task(id: activeKind) { await run(activeKind) }
    }

    private func run(_ kind: SonosProfileKind?) async {
        // `task(id:)` cancels the previous run for this player (the kind changed) without waiting for it, so the runs
        // take turns: the previous one puts the speaker back first.
        let previous = holder.run
        let run = Task { @MainActor in
            await previous?.value
            await hold(kind)
        }
        holder.run = run
        await withTaskCancellationHandler { await run.value } onCancel: { run.cancel() }
    }

    private func hold(_ kind: SonosProfileKind?) async {
        await holdSonosPlayback(kind, holder: holder, launch: launch)
    }
}

@MainActor
func holdSonosPlayback(
    _ kind: SonosProfileKind?,
    holder: SonosPlaybackHolder,
    launch: @MainActor (SonosProfileKind) async -> SonosPlaybackSession?,
    nightSchedule: @MainActor () -> SonosNightSchedule = { SonosSoundProfilesStore(namespace: nil).load().nightSchedule },
    follow: @MainActor (SonosPlaybackSession) async -> Void = { await SonosPlaybackStart.followNight($0) },
    finish: @MainActor (SonosPlaybackSession) async -> Void = { session in
        // The app may be on its way to being suspended: ask for the moment it takes to put the speaker back.
        let done = DispatchSemaphore(value: 0)
        ProcessInfo.processInfo.performExpiringActivity(withReason: "Put the Sonos speaker back") { expired in
            if expired { done.signal() } else { done.wait() }
        }
        await SonosPlaybackActivity.finish(session).value
        done.signal()
    }
) async {
    guard let kind, !Task.isCancelled else { return }
    let session = await launch(kind)
    guard let session else { return }
    guard !Task.isCancelled else {
        await finish(session)
        return
    }
    if let left = holder.nightWhenLeft {
        holder.nightWhenLeft = nil
        // Unless the schedule has begun or ended Night in the meantime.
        if SonosPlaybackStart.nightChange(nightSchedule(), from: left.date, to: .now) == nil {
            await session.setNight(left.isOn)
        }
        guard !Task.isCancelled else {
            await finish(session)
            return
        }
    }
    holder.session = session
    session.beginPolling()
    SonosPlaybackActivity.runningSessions += 1
    // Returns when the player goes away and cancels this run.
    await follow(session)
    SonosPlaybackActivity.runningSessions -= 1
    holder.session = nil
    await finish(session)
}

public extension View {
    /// Starts Sonos for this player: applies the sound profile for `kind`, polls the speaker,
    /// shows the volume toast and restores the speaker when the player goes away. Injects the
    /// session into the environment for optional `@Environment(SonosPlaybackSession.self)` readers.
    /// A `nil` kind waits until the title is known.
    func sonosPlayback(
        _ holder: SonosPlaybackHolder, kind: SonosProfileKind?, transportVisible: Bool, hostsToast: Bool = true,
        launch: @escaping @MainActor (SonosProfileKind) async -> SonosPlaybackSession? = { await SonosPlaybackStart.launch(kind: $0) }
    ) -> some View {
        modifier(SonosPlaybackModifier(
            holder: holder, kind: kind, transportVisible: transportVisible, hostsToast: hostsToast, launch: launch
        ))
    }

    func sonosPlayback(kind: SonosProfileKind?, transportVisible: Bool) -> some View {
        modifier(SonosPlaybackOwningModifier(kind: kind, transportVisible: transportVisible))
    }
}

private struct SonosPlaybackOwningModifier: ViewModifier {
    @State private var holder = SonosPlaybackHolder()
    let kind: SonosProfileKind?
    let transportVisible: Bool

    func body(content: Content) -> some View {
        content.sonosPlayback(holder, kind: kind, transportVisible: transportVisible)
    }
}
#endif
