import CoreModels
import Foundation

package func searchWithDeadline(
    _ provider: any MediaProvider,
    query: String,
    limit: Int,
    seconds: Double,
    excludingLibraries: [String] = []
) async -> [MediaItem] {
    let searchTask = Task { () -> [MediaItem] in
        let items: [MediaItem]
        do {
            items = try await provider.search(query: query, limit: limit, excludingLibraries: excludingLibraries)
        } catch {
            if !Task.isCancelled { PlozzLog.networking.error("Library identity search failed.") }
            return []
        }
        guard provider.catalogIdentityRequiresEnrichment else { return items }
        let prepared = await IdentityEnrichment.prepare(items, enrichIdentifiedItems: true) { item in
            try await provider.item(id: item.id)
        }
        guard !Task.isCancelled else { return [] }
        if prepared.inconclusive {
            FanoutDiagnostics.emit("source.search incomplete identities provider=\(provider.kind.rawValue)")
        }
        let fullByID = Dictionary(
            prepared.indexable.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        return items.compactMap { item in
            guard item.kind == .movie || item.kind == .series else { return item }
            guard var full = fullByID[item.id] else { return nil }
            full.libraryID = item.libraryID ?? full.libraryID
            full.sourceAccountID = item.sourceAccountID ?? full.sourceAccountID
            return full
        }
    }
    // Dispatch keeps the deadline responsive even when cooperative tasks are saturated.
    let timeout = DispatchWorkItem { searchTask.cancel() }
    DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + seconds, execute: timeout)
    defer { timeout.cancel() }
    return await withTaskCancellationHandler {
        await searchTask.value
    } onCancel: {
        searchTask.cancel()
    }
}

package func pooledLibrarySearch(
    in accounts: [ResolvedAccount],
    libraryScope: @escaping @MainActor @Sendable () -> LibraryMatchScope?
) -> (@Sendable (String, Int) async -> [MediaItem])? {
    guard !accounts.isEmpty else { return nil }
    let entries = accounts.map { ($0.account.id, $0.provider) }
    return { query, limit in
        guard !Task.isCancelled, let scope = await libraryScope() else { return [] }
        let hits = await withTaskGroup(of: [MediaItem].self) { group in
            for (accountID, provider) in entries where scope.includesAccount(accountID) {
                group.addTask {
                    await searchWithDeadline(
                        provider, query: query, limit: limit, seconds: 4,
                        excludingLibraries: scope.disabledLibraryIDs(for: accountID)
                    )
                    .filter { scope.allows(accountID: accountID, libraryID: $0.libraryID) }
                    .map { $0.taggingSource(accountID) }
                }
            }
            var pooled: [MediaItem] = []
            // Raw item IDs are local to an account, not unique across servers.
            var seen = Set<String>()
            for await hits in group {
                for hit in hits {
                    let key = "\(hit.sourceAccountID ?? "_"):\(hit.id)"
                    if seen.insert(key).inserted { pooled.append(hit) }
                }
            }
            return pooled
        }
        guard !Task.isCancelled, await libraryScope() == scope else { return [] }
        return hits
    }
}
