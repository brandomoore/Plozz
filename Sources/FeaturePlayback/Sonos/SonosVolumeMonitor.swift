import CoreModels
import CoreNetworking
import Foundation

/// Players with a running Sonos session show their own toast (above the transport, with Night). While one is running the
/// app-wide monitor stays quiet so the volume never shows twice.
@MainActor
enum SonosPlaybackActivity {
    static var runningSessions = 0
    /// The last player's teardown, while it is still writing to the speaker.
    private(set) static var pendingFinish: Task<Void, Never>?

    /// Ends `session` in a task of its own, so its writes are not cancelled with the player that is going away.
    @discardableResult
    static func finish(_ session: SonosPlaybackSession) -> Task<Void, Never> {
        session.endPolling()
        let previous = pendingFinish
        let task = Task { @MainActor in
            await previous?.value
            await session.finish()
        }
        pendingFinish = task
        return task
    }
}

/// Shows the volume toast anywhere in the app once the chosen room is found, not only during playback. It reads the
/// speaker and never writes to it. The remote's volume buttons never reach the app, so the toast follows the speaker.
@MainActor
enum SonosVolumeMonitor {
    /// Runs until cancelled. `present` receives the session to draw, or nil when there is none.
    static func run(
        store: any SonosSoundProfilesStoring = SonosSoundProfilesStore(namespace: nil),
        discovery: any SonosDiscovering = SonosClient(),
        controller: any SonosControlling = SonosClient(),
        interval: Duration = .seconds(1),
        retry: Duration = .seconds(20),
        longestRetry: Duration = .seconds(300),
        present: @MainActor (SonosPlaybackSession?) -> Void
    ) async {
        var session: SonosPlaybackSession?
        // A search can probe every address on the network, so one for a speaker that stays away runs ever less often.
        var wait = retry
        defer { session?.detachEvents(); present(nil) }
        while !Task.isCancelled {
            let profiles = store.load()
            guard let roomID = profiles.selectedPlayerID, profiles.showVolumeOnScreen else {
                if session != nil { session?.detachEvents(); session = nil; present(nil) }
                try? await Task.sleep(for: .seconds(5))
                continue
            }
            if session?.player.id != roomID || session?.isReachable == false {
                session?.detachEvents()
                session = await connect(roomID: roomID, discovery: discovery, controller: controller)
                session?.isAppWide = true
                session?.attachEvents()
                session?.showsFormat = profiles.formatLabelMode != .never
                present(session)
                guard session != nil else {
                    let end = ContinuousClock.now + wait
                    wait = min(wait * 2, longestRetry)
                    // Another room chosen meanwhile is looked for at once.
                    while !Task.isCancelled, ContinuousClock.now < end, store.load().selectedPlayerID == roomID {
                        try? await Task.sleep(for: min(retry, .seconds(5)))
                    }
                    if store.load().selectedPlayerID != roomID { wait = retry }
                    continue
                }
                wait = retry
            }
            await session?.poll(announce: SonosPlaybackActivity.runningSessions == 0)
            try? await Task.sleep(for: session?.hasEvents == true ? .seconds(15) : interval)
        }
    }

    private static func connect(
        roomID: String, discovery: any SonosDiscovering, controller: any SonosControlling
    ) async -> SonosPlaybackSession? {
        // A speaker found before is asked first; only one that no longer answers is worth searching the network for.
        if let known = SonosKnownPlayers.player(id: roomID), await controller.isPresent(known),
           let session = await open(known, controller: controller) {
            return session
        }
        guard !Task.isCancelled, let players = try? await discovery.discover(timeout: .seconds(4)),
              let player = SonosKnownPlayers.remember(players).first(where: { $0.id == roomID }) else {
            PlozzLog.playback.debug("Sonos room not found for the volume toast; trying again later.")
            return nil
        }
        return await open(player, controller: controller)
    }

    /// Nil when the speaker does not answer. A found speaker that cannot be read counts as away: treating it as connected
    /// would search the network again at once, without the growing pause.
    private static func open(_ player: SonosPlayer, controller: any SonosControlling) async -> SonosPlaybackSession? {
        let session = SonosPlaybackSession(player: player, controller: controller)
        // The first read is the baseline: no toast for the level the speaker already had.
        await session.refresh(announce: false)
        return session.isReachable ? session : nil
    }
}

#if canImport(SwiftUI) && canImport(UIKit)
import SwiftUI

private struct SonosVolumeOverlayModifier: ViewModifier {
    @Environment(\.scenePhase) private var scenePhase
    @State private var session: SonosPlaybackSession?

    func body(content: Content) -> some View {
        content
            .overlay {
                if let session {
                    SonosToastHost(session: session, transportVisible: false)
                }
            }
            .task(id: scenePhase == .active) {
                guard scenePhase == .active else { return }
                await SonosVolumeMonitor.run { session = $0 }
            }
    }
}

public extension View {
    /// The Sonos volume toast for the whole app (see `SonosVolumeMonitor`). Attach once, at the window's root.
    func sonosVolumeOverlay() -> some View {
        modifier(SonosVolumeOverlayModifier())
    }
}
#endif

/// One event subscription per speaker, shared by the app-wide session and a player's session.
@MainActor
final class SonosVolumeEventHub {
    static let shared = SonosVolumeEventHub()

    private final class Weak {
        weak var session: SonosPlaybackSession?
        init(_ session: SonosPlaybackSession) { self.session = session }
    }

    private struct Subscription {
        var events: SonosVolumeEvents?
        var sessions: [Weak]
        var starting: Task<Bool, Never>?
        var scale: Int?
        var scaleTask: Task<Void, Never>?
    }

    private var subscriptions: [String: Subscription] = [:]

    /// True once the speaker is sending events to `session`.
    func attach(_ session: SonosPlaybackSession) async -> Bool {
        let host = session.player.host
        var subscription = subscriptions[host] ?? Subscription(events: nil, sessions: [])
        subscription.sessions.removeAll { $0.session == nil || $0.session === session }
        subscription.sessions.append(Weak(session))
        session.speakerScale = subscription.scale
        // One independent read per room, never awaited by playback or the event receiver.
        if subscription.scaleTask == nil, let client = session.speakerClient {
            let player = session.player
            subscription.scaleTask = Task(priority: .utility) { [weak self] in
                while !Task.isCancelled {
                    let scale = await client.volumeScalingFactor(of: player)
                    guard !Task.isCancelled else { return }
                    if let scale {
                        self?.subscriptions[host]?.scale = scale
                        for entry in self?.subscriptions[host]?.sessions ?? [] { entry.session?.speakerScale = scale }
                    }
                    try? await Task.sleep(for: .seconds(60))
                }
            }
        }
        if subscription.events != nil, subscription.starting == nil {
            subscriptions[host] = subscription
            return true
        }
        if let starting = subscription.starting {
            subscriptions[host] = subscription
            return await starting.value
        }
        let deliver: @Sendable (SonosVolumeEvent) -> Void = { event in
            Task { @MainActor in SonosVolumeEventHub.shared.deliver(event, host: host) }
        }
        let events = SonosVolumeEvents(onEvent: deliver)
        events.onDrop = { Task { @MainActor in SonosVolumeEventHub.shared.dropped(host: host) } }
        subscription.events = events
        let playerID = session.player.id
        let starting = Task { @MainActor () -> Bool in
            do {
                try await events.start(host: host, playerID: playerID)
                return true
            } catch {
                PlozzLog.playback.debug("Sonos volume events unavailable; polling instead.")
                return false
            }
        }
        subscription.starting = starting
        subscriptions[host] = subscription
        let started = await starting.value
        guard var current = subscriptions[host], current.events === events else { return started }
        current.starting = nil
        if !started { current.events = nil }
        subscriptions[host] = current
        return started
    }

    func detach(_ session: SonosPlaybackSession) {
        let host = session.player.host
        guard var subscription = subscriptions[host] else { return }
        subscription.sessions.removeAll { $0.session == nil || $0.session === session }
        if subscription.sessions.isEmpty {
            subscription.scaleTask?.cancel()
            subscription.events?.stop()
            subscriptions[host] = nil
        } else {
            subscriptions[host] = subscription
        }
    }

    func dropped(host: String) {
        for entry in subscriptions[host]?.sessions ?? [] { entry.session?.handleEventsDropped() }
    }

    func deliver(_ event: SonosVolumeEvent, host: String) {
        for entry in subscriptions[host]?.sessions ?? [] { entry.session?.receive(event) }
    }
}
