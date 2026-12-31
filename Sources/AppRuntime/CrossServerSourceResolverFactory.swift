import CoreModels
import CoreNetworking
import DiscoveryBrowseKit
import Foundation
import HeroKit

public func crossServerSourceResolver(
    in accounts: [ResolvedAccount],
    identitySources: @escaping @Sendable (MediaItem) -> [MediaSourceRef],
    libraryScope: (@MainActor @Sendable () -> LibraryMatchScope?)? = nil
) -> (@Sendable (MediaItem) async -> CrossServerSourceResolution)? {
    guard !accounts.isEmpty else { return nil }
    let serverInfo = accounts.sourceServerInfo()
    let orderedAccountIDs = accounts.map(\.account.id)
    let providersByAccountID: [String: any MediaProvider] = Dictionary(
        accounts.map { ($0.account.id, $0.provider) },
        uniquingKeysWith: { first, _ in first }
    )
    return { primary in
        let scope: LibraryMatchScope
        if let libraryScope {
            guard let current = await libraryScope() else { return .init() }
            scope = current
        } else {
            scope = .unrestricted
        }
        let result = await CrossServerSourceResolver.resolveWithEvidence(
            primary: primary,
            otherAccountIDs: orderedAccountIDs.filter(scope.includesAccount),
            search: { accountID, query in
                guard let provider = providersByAccountID[accountID] else { return [] }
                return await searchWithDeadline(
                    provider,
                    query: query,
                    limit: 25,
                    seconds: 4,
                    excludingLibraries: scope.disabledLibraryIDs(for: accountID)
                ).filter { scope.allows(accountID: accountID, libraryID: $0.libraryID) }
            },
            serverInfo: { serverInfo[$0] },
            identitySources: scope.scopedIndex(identitySources)
        )
        if let libraryScope, await libraryScope() != scope { return .init() }
        if primary.needsRequestLibraryVerification,
           !result.sources.isEmpty || primary.availability?.reportsLibraryCopy == true {
            let matches = await DiscoverRuntime.resolveLibrarySources(
                [primary], accounts: accounts.filter { scope.includesAccount($0.account.id) },
                identitySources: { _ in result.sources }, visibility: .init(disabledKeys: scope.disabledKeys),
                isCurrent: { libraryScope == nil || libraryScope?() == scope }
            )
            guard !Task.isCancelled, let copy = matches.first, copy.hasLibraryPrimary else {
                return .init(rejectedSourceIDs: result.rejectedSourceIDs)
            }
            let verified = copy.sources.filter { !result.rejectedSourceIDs.contains($0.id) }
            let excluded = Set(result.sources.map(\.id)).subtracting(verified.map(\.id))
            return .init(sources: verified, rejectedSourceIDs: result.rejectedSourceIDs.union(excluded))
        }
        return result
    }
}

public func heroLibraryTargetResolver(
    in accounts: [ResolvedAccount],
    identitySources: @escaping @Sendable (MediaItem) -> [MediaSourceRef],
    visibility: @escaping @Sendable () async -> HomeLibraryVisibility = { .default },
    allowsDiscovery: @escaping @Sendable () async -> Bool = { true }
) -> (@Sendable (MediaItem) async -> MediaItem?)? {
    makeHeroLibraryTargetResolver(in: accounts, identitySources: identitySources,
                                  visibility: visibility, allowsDiscovery: allowsDiscovery)
}

public func relatedTitleLibrarySearch(
    in accounts: [ResolvedAccount],
    libraryScope: @escaping @MainActor @Sendable () -> LibraryMatchScope? = { .unrestricted }
) -> (@Sendable (String, Int) async -> [MediaItem])? {
    pooledLibrarySearch(in: accounts, libraryScope: libraryScope)
}

public func relatedTitleLibraryItemLoader(
    in accounts: [ResolvedAccount]
) -> @Sendable (MediaSourceRef) async -> MediaItem? {
    let providers = Dictionary(
        accounts.map { ($0.account.id, $0.provider) },
        uniquingKeysWith: { first, _ in first }
    )
    return { source in
        guard !Task.isCancelled else { return nil }
        guard let provider = providers[source.accountID] else {
            PlozzLog.app.error("Related: indexed source has no active account; falling back to library search.")
            return nil
        }
        let lookup = Task<MediaItem?, Never> {
            do {
                try Task.checkCancellation()
                let item = try await provider.item(id: source.itemID)
                try Task.checkCancellation()
                return item.taggingSource(source.accountID)
            } catch {
                if !Task.isCancelled, !(error is CancellationError) {
                    PlozzLog.app.error("Related: indexed item lookup failed; falling back to library search.")
                }
                return nil
            }
        }
        let timeout = DispatchWorkItem { lookup.cancel() }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 4, execute: timeout)
        let item = await withTaskCancellationHandler {
            await lookup.value
        } onCancel: {
            lookup.cancel()
        }
        timeout.cancel()
        guard !Task.isCancelled else { return nil }
        if lookup.isCancelled {
            PlozzLog.app.error("Related: indexed item lookup timed out; falling back to library search.")
            return nil
        }
        return item
    }
}

public func relatedTitleLibraryBatchLoaders(
    in accounts: [ResolvedAccount]
) -> [String: @Sendable ([String]) async -> [MediaItem]] {
    var loaders: [String: @Sendable ([String]) async -> [MediaItem]] = [:]
    for account in accounts {
        guard let provider = account.provider as? any LibraryItemBatchProviding else { continue }
        let accountID = account.account.id
        loaders[accountID] = { ids in
            guard !Task.isCancelled, !ids.isEmpty else { return [] }
            let lookup = Task<[MediaItem], Never> {
                do {
                    try Task.checkCancellation()
                    let items = try await provider.libraryItems(ids: ids)
                    try Task.checkCancellation()
                    let requested = Set(ids)
                    guard items.allSatisfy({ requested.contains($0.id) }),
                          Set(items.map(\.id)).count == items.count else {
                        throw AppError.invalidResponse
                    }
                    return items.map { $0.taggingSource(accountID) }
                } catch {
                    if !Task.isCancelled, !(error is CancellationError), (error as? AppError) != .cancelled {
                        PlozzLog.app.error("Related: indexed batch failed; falling back to individual lookups.")
                    }
                    return []
                }
            }
            let timeout = DispatchWorkItem { lookup.cancel() }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 4, execute: timeout)
            let items = await withTaskCancellationHandler {
                await lookup.value
            } onCancel: {
                lookup.cancel()
            }
            timeout.cancel()
            guard !Task.isCancelled else { return [] }
            if lookup.isCancelled {
                PlozzLog.app.error("Related: indexed batch timed out; falling back to individual lookups.")
                return []
            }
            return items
        }
    }
    return loaders
}
