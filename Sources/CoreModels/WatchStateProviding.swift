import Foundation

public protocol WatchStateProviding: Sendable {
    func setPlayed(_ played: Bool, itemID: String) async throws
    func setPlayed(_ played: Bool, itemID: String, kind: MediaItemKind?, capturedAt: Date) async throws
}

public extension WatchStateProviding {
    func setPlayed(_ played: Bool, itemID: String, kind: MediaItemKind?, capturedAt: Date) async throws {
        if let timestamped = self as? any PlayedStateWriting {
            try await timestamped.setPlayed(played, itemID: itemID, capturedAt: capturedAt)
        } else {
            try await setPlayed(played, itemID: itemID)
        }
    }
}

/// Ordered episode IDs belong to one server. Never apply a watched-through selection to copies on
/// other servers.
package struct WatchedThroughSelection: Sendable {
    private let orderedIDs: [String]
    private let seasons: Set<String>
    package let mutation: MediaItemMutation

    package init(item: MediaItem, context: MediaItemActionContext) {
        let episodes = MediaItemActionCatalog.siblingsToMarkUpToHere(item, in: context.orderedSiblings)
        seasons = Set(context.precedingContainerIDs)
        var ids = Set<String>()
        orderedIDs = (context.precedingContainerIDs + episodes.map(\.id) + [item.id]).filter { ids.insert($0).inserted }
        let scoped = item.sourceAccountID.map { account in Set(ids.map { "\(account):\($0)" }) } ?? []
        mutation = MediaItemMutation(itemIDs: ids, scopedItemIDs: scoped, played: true,
                                     resumePosition: 0, playedPercentage: 1, kind: item.kind)
    }

    package func markPlayed(on watch: any WatchStateProviding, capturedAt: Date,
                            authorization: WatchMutationDeliveryAuthorization) async throws {
        try await WatchMutationDeliveryAuthorization.$current.withValue(authorization) {
            var firstFailure: Error?
            for id in orderedIDs {
                try Task.checkCancellation()
                try await WatchMutationDeliveryAuthorization.check()
                do {
                    try await watch.setPlayed(true, itemID: id, kind: seasons.contains(id) ? .season : .episode,
                                              capturedAt: capturedAt)
                } catch {
                    if error is CancellationError || error is WatchMutationAuthorizationError { throw error }
                    if let failure = error as? AppError, failure.deniesLibraryAccess || failure.interruptsAccountReads {
                        throw failure
                    }
                    if firstFailure == nil { firstFailure = error }
                }
            }
            try Task.checkCancellation()
            try await WatchMutationDeliveryAuthorization.check()
            if let firstFailure { throw firstFailure }
        }
    }
}

public protocol PlayedStateWriting: WatchStateProviding {
    /// A provider can order extras locally but store ordinary titles on the server. Timestamped
    /// writes alone do not justify skipping freshness checks.
    var usesLocalWatchStateOnly: Bool { get }

    func setPlayed(_ played: Bool, itemID: String, capturedAt: Date) async throws
}

public extension PlayedStateWriting {
    var usesLocalWatchStateOnly: Bool { false }
}

public protocol ResumeStateWriting: Sendable {
    /// Zero clears the resume point. Use the play time, not the queue drain time, because
    /// Jellyfin orders Continue Watching by LastPlayedDate.
    func setResumePosition(_ seconds: TimeInterval, itemID: String, capturedAt: Date) async throws
}

public protocol ContinueWatchingRemovable: Sendable {
    func removeFromContinueWatching(itemID: String) async throws
}

/// Missing items can trigger writes. Throw if the account-wide Resume and Next Up inventory is
/// partial or pagination is uncertain.
public protocol CompleteWatchHistoryProviding: MediaProvider {
    func completeWatchHistory() async throws -> [MediaItem]
}

@MainActor
public protocol HistoryRemovalSyncHandling: AnyObject, Sendable {
    typealias Destination = (scope: WatchMutationServerScope, outbox: WatchStateReconciler)
    func historyRemovalDestination(namespace: String?) -> Destination?
}
