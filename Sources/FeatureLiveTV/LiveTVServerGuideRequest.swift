import FeatureLiveTVCore
import Foundation

struct LiveTVServerGuideRequest: Equatable {
    struct Channel: Equatable {
        let id: String
        let reference: LiveTVServerChannelReference
        let catalogRefresh: Date?
    }

    static let rowsOnScreen = 12
    static let defaultRowsAbove = 3
    #if os(tvOS)
    static let rowLimit = 3 + rowsOnScreen + 1
    #else
    static let rowLimit = 12
    #endif
    let channels: [Channel]
    let from: Date
    let to: Date

    fileprivate struct Authority: Hashable {
        let source: String
        let account: String
        let authorization: String
    }

    fileprivate var authorities: Set<Authority> {
        Set(channels.map { .init(source: $0.reference.sourceID, account: $0.reference.accountID,
                                 authorization: $0.reference.authorizationID) })
    }

    init?(
        rows: [LiveTVGuideRowID],
        anchorIndex: Int?,
        references: [String: LiveTVServerChannelReference],
        enabledSourceIDs: Set<String>,
        from: Date,
        to: Date,
        catalogRefreshes: [String: Date] = [:],
        rowsAbove: Int = defaultRowsAbove,
        feeds: (String) -> [String] = { [$0] }
    ) {
        let channels = Self.nearbyChannelIDs(
            rows: rows, anchorIndex: anchorIndex, limit: Self.rowLimit - Self.defaultRowsAbove + rowsAbove,
            rowsAbove: rowsAbove, feeds: feeds)
            .compactMap { id -> Channel? in
                guard let reference = references[id], enabledSourceIDs.contains(reference.sourceID) else { return nil }
                return Channel(id: id, reference: reference, catalogRefresh: catalogRefreshes[reference.sourceID])
            }

        guard !channels.isEmpty else { return nil }
        self.channels = channels
        self.from = from
        self.to = to
    }

    static let prefetchBatchSize = 40

    static let prefetchChannelLimit = 400

    static func remainingChannelIDs(
        rows: [LiveTVGuideRowID], requested: [String],
        references: [String: LiveTVServerChannelReference], enabledSourceIDs: Set<String>,
        limit: Int = prefetchChannelLimit, feeds: (String) -> [String] = { [$0] }
    ) -> [String] {
        let center = requested.first.flatMap { first in rows.firstIndex { $0.channelID == first } } ?? 0
        var seen = Set(requested)
        var result: [String] = []
        for distance in rows.indices {
            for index in distance == 0 ? [center] : [center - distance, center + distance] where rows.indices.contains(index) {
                for id in feeds(rows[index].channelID) {
                    guard result.count < limit else { return result }
                    guard let reference = references[id], enabledSourceIDs.contains(reference.sourceID),
                          seen.insert(id).inserted else { continue }
                    result.append(id)
                }
            }
        }
        return result
    }

    static func nearbyChannelIDs(
        rows: [LiveTVGuideRowID], anchorIndex: Int?, limit: Int, rowsAbove: Int = defaultRowsAbove,
        feeds: (String) -> [String] = { [$0] }
    ) -> [String] {
        guard !rows.isEmpty, limit > 0 else { return [] }
        let center = anchorIndex.flatMap { rows.indices.contains($0) ? $0 : nil } ?? 0
        let lower = max(0, min(center - rowsAbove, rows.count - limit))
        let upper = min(rows.count, lower + limit)
        var seen = Set<String>()
        return rows[lower..<upper].flatMap { feeds($0.channelID) }.filter { seen.insert($0).inserted }
    }
}

struct LiveTVServerGuideWork {
    struct Request: Equatable {
        let window: LiveTVServerGuideRequest
        let preparationRevision: Int
    }

    private(set) var scheduled: Request?
    private(set) var latest: Request?
    private var started = false

    mutating func update(_ request: Request?) {
        latest = request
        if started, let scheduled, let request,
           scheduled.preparationRevision == request.preparationRevision,
           scheduled.window.from == request.window.from, scheduled.window.to == request.window.to,
           scheduled.window.authorities == request.window.authorities { return }
        scheduled = request
        started = false
    }

    mutating func begin(_ request: Request) -> Bool {
        guard scheduled == request else { return false }
        started = true
        return true
    }

    mutating func finish(_ request: Request) {
        guard scheduled == request else { return }
        scheduled = latest == request ? nil : latest
        started = false
    }
}
