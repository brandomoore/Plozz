import CoreModels
import Foundation

/// One window per server, not per library. Consume in library/kind/offset order so
/// episodes always see their own series, even when a later page arrives first.
struct LibraryChannelPageReader {
    struct Query: Sendable {
        let libraryID: String
        let kind: MediaItemKind
        var libraryName: String?
    }

    private struct Key: Hashable, Sendable {
        let query: Int
        let offset: Int
    }

    let provider: any LibraryChannelCatalogProviding
    let queries: [Query]

    func read(
        isolation: isolated (any Actor)? = #isolation,
        checkAuthorization: () async throws -> Void,
        willRead: (Query) async -> Void = { _ in },
        consume: (Query, MediaPage) async throws -> Void
    ) async throws {
        let (limit, concurrency) = provider.libraryChannelPaging
        guard (1...500).contains(limit), (1...6).contains(concurrency) else {
            throw LibraryChannelError.invalidRecipe
        }
        var width = concurrency
        var index = 0
        var offset = 0
        var total: Int?
        while index < queries.count {
            try await withThrowingTaskGroup(of: (Key, MediaPage).self) { group in
                var pending: [Key: MediaPage] = [:]
                var running = 0
                var nextQuery = offset == 0 ? index : index + 1
                var nextOffset = offset
                while index < queries.count {
                    let query = queries[index]
                    if offset == 0 {
                        try await checkAuthorization()
                        await willRead(query)
                    }
                    let expected = Key(query: index, offset: offset)
                    while pending[expected] == nil {
                        try await checkAuthorization()
                        // Use idle slots for first pages, but never guess a second offset
                        // before observing the total. Bound out-of-order responses as well.
                        while running < width && pending.count + running < 2 * width {
                            let key: Key
                            if let total, nextOffset < total {
                                key = Key(query: index, offset: nextOffset)
                                nextOffset += limit
                            } else if nextQuery < queries.count, nextQuery - index < width {
                                key = Key(query: nextQuery, offset: 0)
                                nextQuery += 1
                            } else {
                                break
                            }
                            running += 1
                            group.addTask {
                                try Task.checkCancellation()
                                let request = queries[key.query]
                                let result = try await provider.libraryChannelItems(
                                    in: request.libraryID, kind: request.kind,
                                    page: .init(startIndex: key.offset, limit: limit)
                                )
                                return (key, result)
                            }
                        }
                        guard let (key, value) = try await group.next() else { throw LibraryChannelError.catalogChanged }
                        running -= 1
                        pending[key] = value
                    }
                    try await checkAuthorization()
                    guard let page = pending.removeValue(forKey: expected),
                          page.startIndex == offset, page.totalCount >= offset,
                          page.items.count <= limit, page.items.count <= page.totalCount - offset,
                          total.map({ $0 == page.totalCount }) ?? true,
                          !page.items.isEmpty || offset == page.totalCount else {
                        throw LibraryChannelError.catalogChanged
                    }
                    try await consume(query, page)
                    if total == nil { nextOffset = limit }
                    total = page.totalCount
                    offset += page.items.count
                    if offset == page.totalCount {
                        index += 1
                        offset = 0
                        total = nil
                    } else if width == 1 {
                        nextOffset = offset
                    } else if page.items.count < limit {
                        // A server cap invalidates every speculative offset. Resume
                        // serially from the exact number of items actually returned.
                        group.cancelAll()
                        width = 1
                        return
                    }
                }
            }
        }
    }
}
