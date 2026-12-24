import CoreModels
import CoreNetworking
import Foundation

/// Keeps every connected tracker's Dropped list in step with the active
/// profile's dropped shows.
///
/// A pass runs when the watchlist prepares or refreshes (launch, profile
/// switch, returning to the app) and shortly after the viewer drops or undrops
/// something here or on another device. Changes that came from a tracker don't
/// start another pass.
@MainActor
public final class DroppedShowTrackerRuntime {
    public static let shared = DroppedShowTrackerRuntime()

    private let model: DroppedShowsModel
    private let engine: DroppedShowTrackerSync
    private var destinations: @MainActor () -> [any DroppedShowDestination] = { [] }
    private var isReady: @MainActor () -> Bool = { false }
    private var bridge: @MainActor () async -> AnimeIDBridge? = { nil }
    private var observer: NSObjectProtocol?
    private var scheduled: Task<Void, Never>?
    private var running: Task<Void, Never>?
    private var rerun = false

    init(model: DroppedShowsModel? = nil, defaults: UserDefaults = .standard) {
        let model = model ?? .shared
        self.model = model
        engine = DroppedShowTrackerSync(model: model, defaults: defaults)
    }

    /// Points the runtime at a shell's trackers. `isReady` is false while the
    /// trackers still hold another profile's credentials or the profile is locked.
    public func attach(
        destinations: @escaping @MainActor () -> [any DroppedShowDestination],
        isReady: @escaping @MainActor () -> Bool,
        bridge: @escaping @MainActor () async -> AnimeIDBridge? = { nil }
    ) {
        self.destinations = destinations
        self.isReady = isReady
        self.bridge = bridge
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(
            forName: .droppedShowsDidChange, object: nil, queue: .main
        ) { [weak self] note in
            let origin = note.userInfo?["origin"] as? String
            MainActor.assumeIsolated {
                guard origin != DroppedShowChangeOrigin.tracker.rawValue else { return }
                self?.requestSync(after: .seconds(2))
            }
        }
    }

    /// Runs a pass after `delay`, replacing any pass already waiting.
    public func requestSync(after delay: Duration = .zero) {
        scheduled?.cancel()
        scheduled = Task { [weak self] in
            if delay > .zero {
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled else { return }
            }
            self?.start()
        }
    }

    private func start() {
        guard running == nil else {
            rerun = true
            return
        }
        running = Task { [weak self] in
            await self?.pass()
            guard let self else { return }
            running = nil
            if rerun {
                rerun = false
                start()
            }
        }
    }

    private func pass() async {
        guard isReady() else { return }
        let connected = destinations().filter { !$0.reconciliationScope.hasSuffix("#disconnected") }
        guard !connected.isEmpty else { return }
        let namespace = model.activeNamespace
        let current: @MainActor () -> Bool = { [weak self] in
            guard let self else { return false }
            return isReady() && model.activeNamespace == namespace
        }
        let bridge = await bridge()
        for destination in connected {
            guard current() else { return }
            do {
                let report = try await engine.sync(destination, namespace: namespace, bridge: bridge, isCurrent: current)
                if report != .init() {
                    PlozzLog.app.info(
                        "Dropped shows synced tracker=\(destination.id.rawValue) imported=\(report.imported) pushed=\(report.pushed) failed=\(report.failed)"
                    )
                }
            } catch is CancellationError {
                return
            } catch {
                PlozzLog.app.info(
                    "Dropped shows sync skipped tracker=\(destination.id.rawValue) reason=\(String(describing: type(of: error)))"
                )
            }
        }
    }
}

package extension TrackerServices {
    /// Trackers with a Dropped list Plozz can read and change.
    var droppedShowDestinations: [any DroppedShowDestination] {
        let peers: [(any DroppedShowDestination)?] = [
            trakt.watchlistDestination, simkl.watchlistDestination,
            anilist.watchlistDestination, mal.watchlistDestination
        ]
        return peers.compactMap { $0 }
    }
}
