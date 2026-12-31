import CoreModels
import CoreNetworking
import Foundation

@MainActor
enum SonosPlaybackActivity {
    static var runningSessions = 0
    private(set) static var pendingFinish: Task<Void, Never>?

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

    static func resetForTesting() {
        runningSessions = 0
        pendingFinish = nil
    }
}

@MainActor
enum SonosVolumeMonitor {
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
        var wait = retry
        defer { session?.detachEvents(); present(nil) }
        while !Task.isCancelled {
            let profiles = store.load()
            guard let roomID = profiles.selectedPlayerID, profiles.showVolumeOnScreen else {
                if session != nil { session?.detachEvents(); session = nil; present(nil) }
                await waitForChangeOrTimeout(.seconds(5))
                continue
            }
            if session?.player.id != roomID || session?.isReachable == false {
                session?.detachEvents()
                session = await connect(roomID: roomID, formatLabelMode: profiles.formatLabelMode, discovery: discovery, controller: controller)
                session?.isAppWide = true
                session?.attachEvents()
                present(session)
                guard session != nil else {
                    let end = ContinuousClock.now + wait
                    wait = min(wait * 2, longestRetry)
                    while !Task.isCancelled, ContinuousClock.now < end, store.load().selectedPlayerID == roomID {
                        await waitForChangeOrTimeout(min(retry, .seconds(5)))
                    }
                    if store.load().selectedPlayerID != roomID { wait = retry }
                    continue
                }
                wait = retry
            } else {
                session?.formatLabelMode = profiles.formatLabelMode
            }
            await session?.poll(announce: SonosPlaybackActivity.runningSessions == 0)
            try? await SonosTimer.sleep(for: session?.hasEvents == true ? .seconds(15) : interval)
        }
    }

    private static func waitForChangeOrTimeout(_ duration: Duration) async {
        await withTaskGroup(of: Void.self) { group in
            group.addTask { try? await SonosTimer.sleep(for: duration) }
            group.addTask {
                for await _ in NotificationCenter.default.notifications(named: SonosSoundProfilesStore.didChangeNotification) {
                    break
                }
            }
            _ = await group.next()
            group.cancelAll()
        }
    }

    private static func connect(
        roomID: String,
        formatLabelMode: SonosFormatLabelMode,
        discovery: any SonosDiscovering,
        controller: any SonosControlling
    ) async -> SonosPlaybackSession? {
        if let known = SonosKnownPlayers.player(id: roomID), await controller.isPresent(known),
           let session = await open(known, formatLabelMode: formatLabelMode, controller: controller) {
            return session
        }
        guard !Task.isCancelled, let players = try? await discovery.discover(timeout: .seconds(4)),
              let player = SonosKnownPlayers.remember(players).first(where: { $0.id == roomID }) else {
            PlozzLog.playback.debug("Sonos room not found for the volume toast; trying again later.")
            return nil
        }
        return await open(player, formatLabelMode: formatLabelMode, controller: controller)
    }

    private static func open(
        _ player: SonosPlayer,
        formatLabelMode: SonosFormatLabelMode,
        controller: any SonosControlling
    ) async -> SonosPlaybackSession? {
        let session = SonosPlaybackSession(player: player, controller: controller, formatLabelMode: formatLabelMode)
        await session.refresh(announce: false)
        return session.isReachable ? session : nil
    }
}

#if canImport(SwiftUI) && canImport(UIKit)
import SwiftUI

private struct SonosVolumeOverlayModifier: ViewModifier {
    private struct MonitorKey: Equatable {
        let isActive: Bool
        let isEnabled: Bool
        let namespace: String?
    }

    let namespace: String?
    let isEnabled: Bool
    @Environment(\.scenePhase) private var scenePhase
    @State private var session: SonosPlaybackSession?

    func body(content: Content) -> some View {
        let key = MonitorKey(isActive: scenePhase == .active, isEnabled: isEnabled, namespace: namespace)
        content
            .overlay {
                if isEnabled, let session {
                    SonosToastHost(session: session, transportVisible: false)
                }
            }
            .task(id: key) {
                guard key.isActive, key.isEnabled else {
                    session = nil
                    return
                }
                let store = SonosSoundProfilesStore(namespace: namespace)
                await SonosVolumeMonitor.run(store: store) { session = $0 }
            }
    }
}

public extension View {
    func sonosVolumeOverlay(namespace: String? = nil, isEnabled: Bool = true) -> some View {
        modifier(SonosVolumeOverlayModifier(namespace: namespace, isEnabled: isEnabled))
    }
}
#endif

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

    func attach(_ session: SonosPlaybackSession) async -> Bool {
        let host = session.player.host
        var subscription = subscriptions[host] ?? Subscription(events: nil, sessions: [])
        subscription.sessions.removeAll { $0.session == nil || $0.session === session }
        subscription.sessions.append(Weak(session))
        session.speakerScale = subscription.scale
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
                    try? await SonosTimer.sleep(for: .seconds(60))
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

    func resetForTesting() {
        for (_, subscription) in subscriptions {
            subscription.scaleTask?.cancel()
            subscription.starting?.cancel()
            subscription.events?.stop()
        }
        subscriptions = [:]
    }
}
