import CoreModels
import CoreNetworking
import Foundation
import Observation

public struct LiveTVGuideRefreshResult: Sendable, Equatable {
    public var nextDue: Date?
    public var failed = false
    public var transferredAccountIDs: [String] = []
    public var failedAccountIDs: [String] = []
    public var committedInputs: [String: SavedGuideCommittedInputs] = [:]
    public var isComplete: Bool { !failed && failedAccountIDs.isEmpty }
    public init(
        nextDue: Date? = nil, failed: Bool = false, transferredAccountIDs: [String] = [],
        failedAccountIDs: [String] = [], committedInputs: [String: SavedGuideCommittedInputs] = [:]
    ) {
        self.nextDue = nextDue
        self.failed = failed
        self.transferredAccountIDs = transferredAccountIDs
        self.failedAccountIDs = failedAccountIDs
        self.committedInputs = committedInputs
    }
}

public struct LiveTVGuideRefreshScope {
    public var accountIDs: [String]
    public var authorizationID: String
    public var isAuthorized: Bool
    public var isForeground: Bool
    public var resolver: LiveTVServerProviderResolver

    public init(
        accountIDs: [String], authorizationID: String, isAuthorized: Bool, isForeground: Bool = true,
        resolver: @escaping LiveTVServerProviderResolver
    ) {
        self.accountIDs = accountIDs
        self.authorizationID = authorizationID
        self.isAuthorized = isAuthorized
        self.isForeground = isForeground
        self.resolver = resolver
    }
}

@MainActor @Observable
public final class LiveTVGuideRefreshCoordinator: SavedGuideRefreshControlling {
    public private(set) var isRefreshing = false
    public var isAvailable: Bool {
        scope.isAuthorized && scope.isForeground && !scope.accountIDs.isEmpty
    }

    @ObservationIgnored public var didRefresh: (@MainActor (LiveTVGuideRefreshResult) async -> Void)?

    private var scope: LiveTVGuideRefreshScope
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var flight: Flight?
    @ObservationIgnored private var undelivered: [String: SavedGuideCommittedInputs] = [:]
    @ObservationIgnored private var retiredTask: Task<Void, Never>?

    private final class Flight {
        let generation: Int
        var manualRequested: Bool
        var pinned: Bool
        var task: Task<Void, Never>?
        var predecessor: Task<Void, Never>?
        var waiters: [UUID: CheckedContinuation<LiveTVGuideRefreshResult?, Never>] = [:]
        init(generation: Int, manual: Bool) {
            self.generation = generation
            manualRequested = manual
            pinned = manual
        }
    }

    public init(scope: LiveTVGuideRefreshScope = .init(
        accountIDs: [], authorizationID: "", isAuthorized: false, resolver: { _ in nil }
    )) {
        self.scope = scope
    }

    public func configure(_ new: LiveTVGuideRefreshScope) {
        let changed = new.accountIDs != scope.accountIDs || new.authorizationID != scope.authorizationID
        if changed { undelivered = [:] }
        scope = new
        if changed || !isAvailable { retire() }
    }

    public var currentAccountIDs: [String] { scope.accountIDs }
    public var currentAuthorizationID: String { scope.authorizationID }

    public func requestManualRefresh() {
        guard let flight = admit(.manual) else { return }
        flight.pinned = true
    }

    public func refresh(_ trigger: SavedGuideRefreshTrigger) async -> LiveTVGuideRefreshResult? {
        guard let flight = admit(trigger) else { return nil }
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                flight.waiters[id] = continuation
            }
        } onCancel: {
            Task { @MainActor in self.detach(id, from: flight) }
        }
    }

    private func admit(_ trigger: SavedGuideRefreshTrigger) -> Flight? {
        guard isAvailable else { return nil }
        if let flight, flight.generation == generation {
            if flight.task?.isCancelled != true {
                if trigger == .manual { flight.manualRequested = true }
                return flight
            }
            retiredTask = flight.task
        }
        let flight = Flight(generation: generation, manual: trigger == .manual)
        self.flight = flight
        isRefreshing = true
        flight.predecessor = retiredTask
        flight.task = Task(priority: .utility) { await self.perform(flight) }
        return flight
    }

    private func detach(_ id: UUID, from flight: Flight) {
        flight.waiters.removeValue(forKey: id)?.resume(returning: nil)
        if flight.waiters.isEmpty, !flight.pinned { flight.task?.cancel() }
    }

    private func retire() {
        generation += 1
        guard let flight else { return }
        self.flight = nil
        isRefreshing = false
        flight.task?.cancel()
        retiredTask = flight.task
        for waiter in flight.waiters.values { waiter.resume(returning: nil) }
        flight.waiters.removeAll()
    }

    private func isCurrent(_ flight: Flight) -> Bool {
        self.flight === flight && flight.generation == generation && isAvailable && !Task.isCancelled
    }

    private func perform(_ flight: Flight) async {
        var result = LiveTVGuideRefreshResult()
        var scheduledWithoutTransfer: [String] = []
        await flight.predecessor?.value
        flight.predecessor = nil
        let accountIDs = scope.accountIDs
        let authorizationID = scope.authorizationID
        func discard() {
            guard scope.accountIDs == accountIDs, scope.authorizationID == authorizationID else { return }
            for (id, inputs) in result.committedInputs { undelivered[id] = undelivered[id]?.merged(with: inputs) ?? inputs }
        }
        for pass in 0..<2 {
            let ids = pass == 0 ? accountIDs : scheduledWithoutTransfer
            if pass == 1 { scheduledWithoutTransfer = []; guard flight.manualRequested else { break } }
            for id in ids {
                guard isCurrent(flight) else { discard(); return finish(flight, nil) }
                guard let context = scope.resolver(id), context.kind == .iptv else { continue }
                let trigger: SavedGuideRefreshTrigger = flight.manualRequested ? .manual : .scheduled
                do {
                    if let report = try await context.provider.refreshSavedLiveTVGuide(trigger: trigger) {
                        if let due = report.nextDue { result.nextDue = min(result.nextDue ?? due, due) }
                        if report.transferredGuides > 0 { result.transferredAccountIDs.append(id) }
                        if !report.committedInputs.isEmpty {
                            result.committedInputs[id] = result.committedInputs[id]?.merged(with: report.committedInputs)
                                ?? report.committedInputs
                        }
                        if pass == 0, trigger == .scheduled, report.transferredGuides == 0 {
                            scheduledWithoutTransfer.append(id)
                        }
                    }
                } catch {
                    guard isCurrent(flight) else { discard(); return finish(flight, nil) }
                    result.failed = true
                    result.failedAccountIDs.append(id)
                    PlozzLog.app.error("Saved guide refresh failed; saved listings retained")
                }
            }
        }
        guard isCurrent(flight) else { discard(); return finish(flight, nil) }
        for (id, inputs) in undelivered {
            result.committedInputs[id] = inputs.merged(with: result.committedInputs[id] ?? SavedGuideCommittedInputs())
        }
        undelivered = [:]
        if let didRefresh { await didRefresh(result) }
        if isCurrent(flight) { finish(flight, result) } else { discard(); finish(flight, nil) }
    }

    private func finish(_ flight: Flight, _ result: LiveTVGuideRefreshResult?) {
        if self.flight === flight {
            self.flight = nil
            isRefreshing = false
        }
        let waiters = flight.waiters
        flight.waiters.removeAll()
        for waiter in waiters.values { waiter.resume(returning: result) }
    }
}
