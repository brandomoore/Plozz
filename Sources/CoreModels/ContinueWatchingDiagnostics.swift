import Foundation

public enum ContinueWatchingDiagnostics {
    public static func emit(_ line: String) {
        FanoutDiagnostics.emit("CWSYNC " + line)
    }

    public static var isEnabled: Bool { FanoutDiagnostics.isEnabled }

    public struct ServerRow: Sendable, Equatable {
        public var id: String
        public var kind: String
        public var title: String
        public var viewOffsetMS: Int?
        public var durationMS: Int?
        public var viewCount: Int?
        public var lastViewedAt: Date?

        public init(
            id: String,
            kind: String,
            title: String,
            viewOffsetMS: Int? = nil,
            durationMS: Int? = nil,
            viewCount: Int? = nil,
            lastViewedAt: Date? = nil
        ) {
            self.id = id
            self.kind = kind
            self.title = title
            self.viewOffsetMS = viewOffsetMS
            self.durationMS = durationMS
            self.viewCount = viewCount
            self.lastViewedAt = lastViewedAt
        }

        public var progressFraction: Double? {
            guard let durationMS, durationMS > 0, let viewOffsetMS else { return nil }
            return min(Double(viewOffsetMS) / Double(durationMS), 1)
        }

        public var looksAlreadyWatched: Bool {
            if (viewCount ?? 0) > 0, (viewOffsetMS ?? 0) == 0 { return true }
            if let fraction = progressFraction, fraction >= 0.95 { return true }
            return false
        }
    }

    // MARK: - Pure line builders (testable, no logging dependency)

    public static func serverFeedLine(  // l10n:content — developer-facing diagnostic
        provider: String,  // l10n:content — developer-facing diagnostic
        accountID: String,
        endpoint: String,  // l10n:content — developer-facing diagnostic
        rows: [ServerRow]
    ) -> String {
        let suspect = rows.filter(\.looksAlreadyWatched)
        var line = "feed provider=\(provider) account=\(accountID) endpoint=\(endpoint) "
            + "rows=\(rows.count) suspect=\(suspect.count)"
        for row in rows {
            line += "\n  " + describe(row)
        }
        return line
    }

    public static func describe(_ row: ServerRow) -> String {  // l10n:content — developer-facing diagnostic
        var parts: [String] = ["id=\(row.id)", "kind=\(row.kind)"]
        parts.append("title=\"\(row.title)\"")
        parts.append("offset=" + (row.viewOffsetMS.map { "\($0)ms" } ?? "nil"))
        parts.append("duration=" + (row.durationMS.map { "\($0)ms" } ?? "nil"))
        parts.append("pct=" + (row.progressFraction.map { String(format: "%.1f%%", $0 * 100) } ?? "nil"))
        parts.append("viewCount=" + (row.viewCount.map(String.init) ?? "nil"))
        parts.append("lastViewed=" + (row.lastViewedAt.map(timestamp) ?? "nil"))
        if row.looksAlreadyWatched { parts.append("<<SUSPECT-ALREADY-WATCHED") }
        return parts.joined(separator: " ")
    }

    public static func writeLine(  // l10n:content — developer-facing diagnostic
        provider: String,  // l10n:content — developer-facing diagnostic
        endpoint: String,  // l10n:content — developer-facing diagnostic
        itemID: String,
        detail: String,  // l10n:content — developer-facing diagnostic
        ok: Bool,
        error: String? = nil  // l10n:content — developer-facing diagnostic
    ) -> String {
        var line = "write provider=\(provider) endpoint=\(endpoint) id=\(itemID) \(detail) ok=\(ok)"
        if let error { line += " error=\(error)" }
        return line
    }

    public static func overlayLine(  // l10n:content — developer-facing diagnostic
        fetched: Int,
        reconciled: Int,
        pending: Int,
        unmatched: [String]
    ) -> String {
        var line = "overlay fetched=\(fetched) reconciled=\(reconciled) pending=\(pending) "
            + "unmatched=\(unmatched.count)"
        if !unmatched.isEmpty {
            line += " <<PENDING-PLAY-WITH-NO-CARD targets=[\(unmatched.joined(separator: ", "))]"
        }
        return line
    }

    public static func homeMutationLine(  // l10n:content — developer-facing diagnostic
        played: Bool?,
        resumePosition: TimeInterval?,
        onRow: Bool,
        reloadScheduled: Bool,
        state: String  // l10n:content — developer-facing diagnostic
    ) -> String {
        "home-mutation played=\(played.map(String.init(describing:)) ?? "nil") "
            + "resume=\(resumePosition.map { String(format: "%.0f", $0) } ?? "nil") "
            + "onRow=\(onRow) reloadScheduled=\(reloadScheduled) state=\(state)"
            + ((onRow || reloadScheduled) ? "" : " <<DROPPED-NO-ROW-UPDATE")
    }

    public static func refreshLine(  // l10n:content — developer-facing diagnostic
        trigger: String,  // l10n:content — developer-facing diagnostic
        willReload: Bool,
        reason: String  // l10n:content — developer-facing diagnostic
    ) -> String {
        "refresh trigger=\(trigger) willReload=\(willReload) reason=\(reason)"
    }

    /// Plex’s resume feed can retain titles dismissed from the hub. A failed hub lookup is not
    /// evidence of dismissal.
    public static func feedVersusHubLine(  // l10n:content — developer-facing diagnostic
        feed: [ServerRow],
        hub: [ServerRow]?,
        hubEndpoint: String,  // l10n:content — developer-facing diagnostic
        hubError: String? = nil  // l10n:content — developer-facing diagnostic
    ) -> String {
        guard let hub else {
            return "diff hub=\(hubEndpoint) UNAVAILABLE error=\(hubError ?? "unknown") "
                + "<<CANNOT-CONFIRM-DISMISSALS"
        }
        let feedIDs = feed.map(\.id)
        let hubIDs = Set(hub.map(\.id))
        let feedIDSet = Set(feedIDs)
        let feedOnly = feed.filter { !hubIDs.contains($0.id) }
        let hubOnly = hub.filter { !feedIDSet.contains($0.id) }

        var line = "diff hub=\(hubEndpoint) feed=\(feed.count) hub=\(hub.count) "
            + "feedOnly=\(feedOnly.count) hubOnly=\(hubOnly.count)"
        for row in feedOnly {
            line += "\n  FEED-ONLY " + describe(row)
                + " <<SHOWN-BY-US-BUT-NOT-BY-PLEX"
        }
        for row in hubOnly {
            line += "\n  HUB-ONLY " + describe(row)
                + " <<PLEX-SHOWS-IT-WE-DO-NOT"
        }
        return line
    }

    public static func carryForwardLine(titles: [String]) -> String {  // l10n:content — developer-facing diagnostic
        "carry-forward kept=\(titles.count) titles=[\(titles.joined(separator: ", "))] "
            + "reason=written-but-not-yet-in-feed"
    }

    private static func timestamp(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }
}
