import CoreModels
import Foundation
import Observation

@MainActor
public protocol TrackerHistoryHost: AnyObject {
    var historyRuntime: TrackerHistoryRuntime { get }
    var historyProfile: Profile { get }
    var accounts: [Account] { get }
    var trackerWatchHistory: TrackerWatchHistory { get }
    var watchMutationServerScope: WatchMutationServerScope { get }
    func provider(forAccountID id: String) -> (any MediaProvider)?
    func isCurrentWatchMutationServerScope(
        _ scope: WatchMutationServerScope?, isPlexIdentityResolved: (String) -> Bool
    ) -> Bool
}

private struct HistorySyncRevocationScope: Hashable {
    let profileID: String
    let trackerID: String
}

@MainActor @Observable
public final class TrackerHistoryRuntime {
    @ObservationIgnored fileprivate var controllers: [String: (activation: String, controller: TrackerHistorySyncController)] = [:]
    fileprivate var pendingRevocations: Set<HistorySyncRevocationScope> = []
    fileprivate var foreground = false

    public init() {}
}

extension TrackerHistoryHost {
    public var trackerHistorySyncIsForeground: Bool { historyRuntime.foreground }

    public func checkTrackerHistory(
        readers: [any TrackerHistorySyncReading], index: IdentityIndexSnapshotStore,
        isAuthorized: () -> Bool, makeSession: (any TrackerHistorySyncReading) -> TrackerHistoryImportSession
    ) async {
        let scope = watchMutationServerScope
        for tracker in readers {
            guard !Task.isCancelled, trackerHistorySyncIsForeground, !trackerWatchHistory.enabled,
                  isAuthorized(), watchMutationServerScope == scope else { return }
            guard tracker.historySyncIdentity?.allowsForegroundChecks == true else { continue }
            let session = makeSession(tracker)
            defer { session.cancel() }
            guard let grant = session.ongoingSync?.grant,
                  Set(grant.scope.accounts.map(\.accountID)).isSubset(of: index.current.indexedAccountIDs) else { continue }
            await session.ongoingSync?.synchronize(manual: false)
        }
    }

    public func makeTrackerHistoryImportSession(
        tracker: any TrackerHistoryReading, purpose: TrackerHistoryImportSession.Purpose = .enrollment,
        reconciler: WatchStateReconciler,
        syncStore: DurableLocalStateStore? = nil,
        index: @escaping @MainActor @Sendable () -> IdentityIndexSnapshot,
        isPlexIdentityResolved: @escaping @MainActor @Sendable (String) -> Bool,
        isAuthorized: @escaping @MainActor @Sendable () -> Bool
    ) -> TrackerHistoryImportSession {
        let connection = tracker.historyConnectionID
        let syncTracker = tracker as? any TrackerHistorySyncReading
        let activation = syncTracker?.historyActivationID
        let session = makeTrackerHistoryImportSession(
            purpose: purpose, reconciler: reconciler,
            readSnapshot: {
                guard let connection else { throw TrackerHistoryError.scopeChanged }
                return try await tracker.historySnapshot(expectedConnectionID: connection)
            },
            index: index, isPlexIdentityResolved: isPlexIdentityResolved,
            isAuthorized: {
                isAuthorized() && connection != nil && tracker.historyConnectionID == connection
                    && (syncTracker == nil || (activation != nil && syncTracker?.historyActivationID == activation))
            }
        )
        if purpose == .enrollment, let syncStore, let tracker = syncTracker, let activation,
           let identity = tracker.historySyncIdentity, identity.trackerID == tracker.historySyncTrackerID,
           (tracker.historySyncNamespace ?? ProfileStore.defaultProfileID) == watchMutationServerScope.profileID {
            bindTrackerHistorySync(tracker, store: syncStore)
            let scope = watchMutationServerScope
            let controller: TrackerHistorySyncController
            if let entry = historyRuntime.controllers[identity.trackerID], entry.activation == activation,
               entry.controller.identity == identity, entry.controller.contextScope == scope,
               entry.controller.supportedCategories == tracker.historySyncCategories {
                controller = entry.controller
            } else {
                historyRuntime.controllers[identity.trackerID]?.controller.stop()
                controller = TrackerHistorySyncController(
                    identity: identity, scope: scope, store: syncStore,
                    supportedCategories: tracker.historySyncCategories,
                    isAuthorized: { [weak self, weak tracker] in
                        guard let self else { return false }
                        return self.trackerHistorySyncIsForeground && !self.trackerWatchHistory.enabled && isAuthorized()
                            && !self.historyRuntime.pendingRevocations.contains(.init(
                                profileID: scope.profileID, trackerID: identity.trackerID
                            ))
                            && tracker?.historyActivationID == activation && tracker?.historySyncIdentity == identity
                            && self.watchMutationServerScope == scope
                            && self.isCurrentWatchMutationServerScope(scope, isPlexIdentityResolved: isPlexIdentityResolved)
                    },
                    makeSession: { [weak self, weak tracker] selectedScope, permitsDelivery in
                        guard let self else { throw TrackerHistoryError.scopeChanged }
                        // Enrollment rechecks the full profile; a delivery session
                        // may only compare and apply to selected media shares.
                        let sharesOnly = !selectedScope.accounts.isEmpty
                            && selectedScope.accounts.allSatisfy { $0.providerKind == .mediaShare }
                        return self.makeTrackerHistoryImportSession(
                            purpose: sharesOnly ? .transfer : .enrollment, reconciler: reconciler, scope: selectedScope,
                            readSnapshot: {
                                guard let tracker, let connection = tracker.historyConnectionID else {
                                    throw TrackerHistoryError.scopeChanged
                                }
                                return try await tracker.historySnapshot(expectedConnectionID: connection)
                            },
                            index: index, isPlexIdentityResolved: isPlexIdentityResolved,
                            isAuthorized: permitsDelivery
                        )
                    }
                )
                historyRuntime.controllers[identity.trackerID] = (activation, controller)
            }
            session.ongoingSync = controller
        }
        return session
    }

    public func bindTrackerHistorySync(_ tracker: any TrackerHistorySyncReading, store: DurableLocalStateStore?) {
        tracker.onHistorySyncDisconnect = { [weak self, weak tracker] in
            guard let self, let tracker else { throw TrackerHistoryError.scopeChanged }
            let scope = HistorySyncRevocationScope(
                profileID: tracker.historySyncNamespace ?? ProfileStore.defaultProfileID,
                trackerID: tracker.historySyncTrackerID
            )
            self.historyRuntime.pendingRevocations.insert(scope)
            do {
                guard let store else { throw TrackerHistorySyncError.revocationFailed }
                if let controller = self.historyRuntime.controllers[scope.trackerID]?.controller,
                   controller.contextScope.profileID == scope.profileID {
                    controller.disable()
                    if let error = controller.error { throw error }
                } else {
                    try TrackerHistorySyncController.revokePermission(
                        store: store, profileID: scope.profileID, trackerID: scope.trackerID
                    )
                }
                self.historyRuntime.pendingRevocations.remove(scope)
            } catch {
                throw TrackerHistorySyncError.revocationFailed
            }
        }
    }

    public func stopTrackerHistorySync() {
        for entry in historyRuntime.controllers.values { entry.controller.stop() }
    }

    public func setTrackerHistorySyncForeground(_ foreground: Bool) {
        historyRuntime.foreground = foreground
        if !foreground { stopTrackerHistorySync() }
    }

    public func makeTrackerHistoryExportSource(
        reconciler: WatchStateReconciler,
        isPlexIdentityResolved: @escaping @MainActor @Sendable (String) -> Bool,
        isAuthorized: @escaping @MainActor @Sendable () -> Bool
    ) -> TrackerServerHistorySource {
        let scope = watchMutationServerScope
        let current: @MainActor @Sendable () -> Bool = { [weak self] in
            guard let self, isAuthorized(), !self.trackerWatchHistory.enabled,
                  self.watchMutationServerScope == scope else { return false }
            return self.isCurrentWatchMutationServerScope(scope, isPlexIdentityResolved: isPlexIdentityResolved)
        }
        return TrackerServerHistorySource(
            scope: scope, accounts: trackerHistoryDestinations(scope),
            resolveProvider: { [weak self] id in
                guard current(), let provider = self?.provider(forAccountID: id) else { throw TrackerHistoryError.scopeChanged }
                return provider
            },
            isAuthorized: current, isPlaying: { accountID, itemID in
                await reconciler.isLiveSession(accountID: accountID, itemID: itemID, serverScope: scope)
            }
        )
    }

    private func trackerHistoryDestinations(_ scope: WatchMutationServerScope) -> [TrackerHistoryImportSession.Destination] {
        scope.accounts.compactMap { identity in
            guard let account = accounts.first(where: { $0.id == identity.accountID }) else { return nil }
            return .init(account: account, userName: historyProfile.homeUserBinding(forPlexAccount: account.id)?.name)
        }
    }

    private func makeTrackerHistoryImportSession(
        purpose: TrackerHistoryImportSession.Purpose, reconciler: WatchStateReconciler,
        scope selectedScope: WatchMutationServerScope? = nil,
        readSnapshot: @escaping @MainActor @Sendable () async throws -> TrackerHistorySnapshot,
        index: @escaping @MainActor @Sendable () -> IdentityIndexSnapshot,
        isPlexIdentityResolved: @escaping @MainActor @Sendable (String) -> Bool,
        isAuthorized: @escaping @MainActor @Sendable () -> Bool
    ) -> TrackerHistoryImportSession {
        let scope = selectedScope ?? watchMutationServerScope
        let contextScope = watchMutationServerScope
        let destinations = trackerHistoryDestinations(scope)
        let current: @MainActor @Sendable () -> Bool = { [weak self] in
            guard let self, isAuthorized(), !self.trackerWatchHistory.enabled,
                  self.watchMutationServerScope == contextScope else { return false }
            return self.isCurrentWatchMutationServerScope(scope, isPlexIdentityResolved: isPlexIdentityResolved)
        }
        return TrackerHistoryImportSession(
            purpose: purpose, scope: scope, destinations: destinations, reconciler: reconciler, readSnapshot: readSnapshot,
            index: index,
            resolveProvider: { [weak self] accountID in
                guard let self, current(), scope.accounts.contains(where: { $0.accountID == accountID }),
                      let provider = self.provider(forAccountID: accountID) else { throw TrackerHistoryError.scopeChanged }
                return provider
            },
            isAuthorized: current
        )
    }
}
