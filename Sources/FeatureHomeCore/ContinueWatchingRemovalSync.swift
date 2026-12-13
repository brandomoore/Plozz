import CoreModels
import Foundation
import OSLog

/// A preview change triggers a complete read. Only a confirmed listing followed
/// by a confirmed absence can authorize a matching peer's native dismissal.
@MainActor
final class ContinueWatchingRemovalSync {
    let defaults: UserDefaults
    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    private static let log = Logger(subsystem: "com.plozz.app", category: "watch-history")

    func reconcile(
        previews: [String: [MediaItem]], accounts: [ResolvedAccount], namespace: String?,
        identitySources: @escaping @Sendable (MediaItem) -> [MediaSourceRef],
        handler: any HistoryRemovalSyncHandling, isCurrent: @escaping @MainActor @Sendable () -> Bool
    ) async {
        let revisions = accounts.map { $0.provider.trackerWatchHistory?.revision }
        guard !accounts.contains(where: { $0.provider.trackerWatchHistory?.enabled == true }),
              accounts.count > 1, isCurrent(), let (scope, outbox) = handler.historyRemovalDestination(namespace: namespace),
              scope == WatchMutationServerScope(profileID: scope.profileID, resolvedAccounts: accounts) else { return }
        func origins() -> ContinueWatchingOrigin {
            ContinueWatchingOrigin(namespace: namespace, accounts: accounts, defaults: defaults)
        }
        var inventories: [String: [MediaItem]] = [:]
        var failed = Set<String>()
        func inventory(_ account: ResolvedAccount) async throws -> [MediaItem] {
            let id = account.account.id
            if let cached = inventories[id] { return cached }
            guard !failed.contains(id), let reader = account.provider as? any CompleteWatchHistoryProviding else {
                throw AppError.invalidResponse
            }
            do {
                let items = try await Self.inventory(reader, accountID: id)
                inventories[id] = items
                return items
            } catch {
                failed.insert(id)
                throw error
            }
        }
        let current: @MainActor @Sendable () -> Bool = { [weak handler, weak outbox] in
            guard !Task.isCancelled, isCurrent(), accounts.map({ $0.provider.trackerWatchHistory?.revision }) == revisions,
                  let destination = handler?.historyRemovalDestination(namespace: namespace) else { return false }
            return destination.scope == scope && destination.outbox === outbox
        }
        let snapshot = origins()
        listingLoop: for listing in snapshot.listingsToVerify(previews: previews, namespace: namespace, accounts: accounts) {
            guard current() else { return }
            guard let owner = accounts.first(where: { $0.account.id == listing.accountID }),
                  let reader = owner.provider as? any CompleteWatchHistoryProviding else { continue }
            do {
                let listed = try await inventory(owner).contains(where: { Self.belongs($0, to: listing) })
                guard current() else { return }
                if listed {
                    if !listing.wasListed || listing.missingSince != nil {
                        try listing.update(listed: true, missingSince: nil, defaults: defaults)
                    }
                    continue
                }
                guard listing.wasListed else { continue }
                // A deleted/inaccessible catalog item isn't a history dismissal.
                let anchor = try await Self.detail(listing.titleID, account: owner)
                let ownership = origins()
                guard current(), anchor.kind == listing.kind,
                      listing.owns(anchor, in: ownership, identitySources: identitySources) else { continue }
                let competitors = listing.possibleNewerOrigins(for: anchor, in: ownership)
                for other in competitors {
                    guard current(), let account = accounts.first(where: { $0.account.id == other.accountID }) else { return }
                    let detail = try await Self.detail(other.itemID, account: account)
                    guard detail.kind == anchor.kind, Self.contradicts(anchor, detail) else { continue listingLoop }
                }
                guard current() else { return }
                let cutoff = listing.missingSince ?? Date()
                if listing.missingSince == nil {
                    guard try listing.update(listed: true, missingSince: cutoff, defaults: defaults) else { continue }
                }
                var settled = true
                let refs = identitySources(anchor)
                let observed = snapshot.corroborating([anchor])
                for peer in accounts where peer.account.id != listing.accountID && peer.provider is any CompleteWatchHistoryProviding {
                    do {
                        let rows = try await inventory(peer)
                        for item in rows {
                            let title = ContinueWatchingOrigin.anchor(item)
                            guard title.kind == anchor.kind, (item.lastPlayedAt ?? .distantPast) <= cutoff,
                                  refs.contains(where: { $0.accountID == peer.account.id && $0.itemID == title.id && $0.kind == title.kind })
                                    || listing.owns(item, in: observed, identitySources: identitySources)
                                    || Self.matches(anchor, title)
                                    || (!title.title.isEmpty && MediaItemIdentity.normalizedTitle(title.title)
                                        == MediaItemIdentity.normalizedTitle(anchor.title)) else { continue }
                            settled = false
                            let peerTitle = try await Self.detail(title.id, account: peer)
                            guard current(), Self.matches(anchor, peerTitle),
                                  listing.owns(peerTitle, in: observed, identitySources: identitySources) else { continue }
                            let target = WatchMutationTarget(accountID: peer.account.id, itemID: item.id, providerKind: peer.provider.kind)
                            let queued = await outbox.snapshot().pending
                            guard !queued.contains(where: { $0.optimisticTargets.contains(target) }) else { continue }
                            let intent = Self.dismissal(item, target: target, at: cutoff).bindingServerScope(scope)
                                .requiringAuthorization(owner: self, sourcePrecondition: { _, provider, actual in
                                    guard actual == target, provider is any ContinueWatchingRemovable,
                                          let destination = provider as? any CompleteWatchHistoryProviding else {
                                        throw WatchMutationAuthorizationError.denied
                                    }
                                    let peers = try await Self.inventory(destination, accountID: actual.accountID)
                                    guard let row = peers.first(where: { $0.id == actual.itemID && $0.kind == item.kind }),
                                          ContinueWatchingOrigin.anchor(row).id == title.id,
                                          (row.lastPlayedAt ?? .distantPast) <= cutoff else { throw WatchMutationAuthorizationError.superseded }
                                    let freshPeer = try await Self.detail(title.id, provider: destination, accountID: actual.accountID)
                                    guard Self.matches(anchor, freshPeer),
                                          Self.matches(try await Self.detail(listing.titleID, account: owner), freshPeer),
                                          !(try await Self.inventory(reader, accountID: listing.accountID)).contains(where: {
                                              Self.belongs($0, to: listing)
                                          }) else { throw WatchMutationAuthorizationError.superseded }
                                }, validator: { mirror in
                                    await MainActor.run {
                                        guard current() else { return false }
                                        let live = ContinueWatchingOrigin(namespace: namespace, accounts: accounts, defaults: mirror.defaults)
                                        return listing.isMissing(anchor, since: cutoff, in: live, identitySources: identitySources)
                                            && listing.possibleNewerOrigins(for: anchor, in: live).isSubset(of: competitors)
                                            && listing.owns(peerTitle, in: live.corroborating([anchor]), identitySources: identitySources)
                                    }
                                })
                            if await outbox.enqueue(intent) { await outbox.drain() }
                        }
                    } catch {
                        settled = false
                        Self.log.error("Peer history removal not confirmed: \(String(describing: type(of: error)))")
                    }
                }
                // Keep the transition durable until all peers give a clean readback.
                if settled, listing.missingSince != nil, current() {
                    try listing.update(listed: false, missingSince: nil, defaults: defaults)
                }
            } catch {
                Self.log.error("Origin history removal not confirmed: \(String(describing: type(of: error)))")
            }
        }
    }

    private static func dismissal(_ item: MediaItem, target: WatchMutationTarget, at cutoff: Date) -> WatchMutation {
        WatchMutation(capturedAt: cutoff, canonicalMediaID: WatchMutation.canonicalMediaID(
            providerIDs: item.providerIDs, title: item.title, year: item.productionYear, kind: item.kind, fallback: target.id
        ), seasonNumber: item.seasonNumber, episodeNumber: item.episodeNumber,
        clearResume: true, targets: [target], kind: item.kind, isExplicitReset: true)
    }

    private nonisolated static func inventory(_ reader: any CompleteWatchHistoryProviding, accountID: String) async throws -> [MediaItem] {
        try Task.checkCancellation()
        guard (reader as? any MediaProvider)?.trackerWatchHistory?.enabled != true else { throw CancellationError() }
        let rows = try await reader.completeWatchHistory()
        guard rows.allSatisfy({ !$0.id.isEmpty && $0.kind != .unknown && ($0.sourceAccountID == nil || $0.sourceAccountID == accountID)
            && ($0.kind != .episode || $0.seriesID?.isEmpty == false) }) else {
            throw AppError.invalidResponse
        }
        return rows.map { $0.taggingSource(accountID) }
    }

    private nonisolated static func belongs(_ item: MediaItem, to listing: ContinueWatchingOrigin.Listing) -> Bool {
        let anchor = ContinueWatchingOrigin.anchor(item)
        return anchor.kind == listing.kind && anchor.id == listing.titleID
    }

    private nonisolated static func detail(_ id: String, account: ResolvedAccount) async throws -> MediaItem {
        try await detail(id, provider: account.provider, accountID: account.account.id)
    }

    private nonisolated static func detail(_ id: String, provider: any MediaProvider, accountID: String) async throws -> MediaItem {
        let item = try await provider.item(id: id)
        guard item.id == id, item.sourceAccountID == nil || item.sourceAccountID == accountID else { throw AppError.invalidResponse }
        return item.taggingSource(accountID)
    }

    private nonisolated static func contradicts(_ a: MediaItem, _ b: MediaItem) -> Bool {
        MediaItemIdentity.externalIdentitiesConflict(MediaItemIdentity.identities(for: a), MediaItemIdentity.identities(for: b))
            || MediaItemIdentity.titlesPlausiblyContradict(titleA: a.title, yearA: a.productionYear, kindA: a.kind,
                                                         titleB: b.title, yearB: b.productionYear, kindB: b.kind)
    }

    private nonisolated static func matches(_ a: MediaItem, _ b: MediaItem) -> Bool {
        a.kind == b.kind && !contradicts(a, b)
            && Set(MediaItemIdentity.identities(for: a)).intersection(MediaItemIdentity.identities(for: b)).contains {
                if case .external = $0 { return true }; return false
            }
    }
}
