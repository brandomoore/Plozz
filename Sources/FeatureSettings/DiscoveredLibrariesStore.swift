#if canImport(SwiftUI)
import Foundation
import Observation
import CoreModels

/// Observe discovery only in detail pages. Rebuilding the Settings list during a tvOS tab flip can
/// free a view the focus engine still needs for its snapshot.
@MainActor
@Observable
public final class DiscoveredLibrariesStore {
    public var state: LoadState<[AggregatedLibrary]> = .idle
    public var refreshingAccountIDs: Set<String> = []
    public var unreachableAccountIDs: Set<String> = []
    public var failures: [String: AppError] = [:]
    @ObservationIgnored private var refreshes: [UUID: Set<String>] = [:]
    @ObservationIgnored private var stateBeforeRefresh: LoadState<[AggregatedLibrary]> = .idle

    public init() {}

    public func seed(
        libraries: [AggregatedLibrary], cachedAccountIDs: Set<String>, accountIDs: Set<String>
    ) {
        let current = libraries.filter { accountIDs.contains($0.accountID) }
        state = current.isEmpty
            ? (accountIDs.isSubset(of: cachedAccountIDs) ? .empty : .idle)
            : .loaded(current)
        stateBeforeRefresh = state
        unreachableAccountIDs = []
        failures = [:]
    }

    @discardableResult
    public func beginRefresh(accountIDs: Set<String>) -> UUID {
        let request = UUID()
        if refreshes.isEmpty { stateBeforeRefresh = state }
        refreshes[request] = accountIDs
        refreshingAccountIDs.formUnion(accountIDs)
        if state.value == nil, state != .empty, !accountIDs.isEmpty {
            state = .loading
        }
        return request
    }

    public func cancelRefresh(_ request: UUID) {
        guard refreshes.removeValue(forKey: request) != nil else { return }
        refreshingAccountIDs = refreshes.values.reduce(into: Set<String>()) { $0.formUnion($1) }
        if refreshes.isEmpty, state.isLoading { state = stateBeforeRefresh }
    }

    public func finishRefresh(
        with libraries: [AggregatedLibrary],
        unreachableAccountIDs: Set<String> = [],
        failures: [String: AppError] = [:],
        request: UUID? = nil
    ) {
        state = libraries.isEmpty ? .empty : .loaded(libraries)
        stateBeforeRefresh = state
        self.unreachableAccountIDs = unreachableAccountIDs
        self.failures = failures
        if let request {
            cancelRefresh(request)
        } else {
            refreshes.removeAll()
            refreshingAccountIDs.removeAll()
        }
    }
}
#endif
