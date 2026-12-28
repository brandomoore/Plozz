import FeatureLiveTVCore
import Foundation

struct PrototypeServerGuideRequest: Equatable {
    struct Channel: Equatable {
        let id: String
        let reference: LiveTVServerChannelReference
        // A lineup reload can retire a pending guide even when every channel ID survives.
        let catalogRefresh: Date?
    }

    static let rowLimit = 12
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
        catalogRefreshes: [String: Date] = [:]
    ) {
        let channels = Self.nearbyChannelIDs(rows: rows, anchorIndex: anchorIndex, limit: Self.rowLimit)
            .compactMap { id -> Channel? in
                guard let reference = references[id], enabledSourceIDs.contains(reference.sourceID) else { return nil }
                return Channel(id: id, reference: reference, catalogRefresh: catalogRefreshes[reference.sourceID])
            }

        guard !channels.isEmpty else { return nil }
        self.channels = channels
        self.from = from
        self.to = to
    }

    static func nearbyChannelIDs(
        rows: [LiveTVGuideRowID], anchorIndex: Int?, limit: Int
    ) -> [String] {
        guard !rows.isEmpty, limit > 0 else { return [] }
        let center = anchorIndex.flatMap { rows.indices.contains($0) ? $0 : nil } ?? 0
        let lower = max(0, min(center - 3, rows.count - limit))
        let upper = min(rows.count, lower + limit)
        var seen = Set<String>()
        return rows[lower..<upper].compactMap { row in
            seen.insert(row.channelID).inserted ? row.channelID : nil
        }
    }
}

/// A row change replaces pending work, not a same-scope guide download already serving the grid.
struct PrototypeServerGuideWork {
    struct Request: Equatable {
        let window: PrototypeServerGuideRequest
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
