import Foundation

public enum NetworkLedger {
    public static let isEnabled: Bool =
        ProcessInfo.processInfo.environment["PLZNET_STDOUT"] == "1"

    private static let writeLock = NSLock()
    private static let mirrorsThroughLogger =
        ProcessInfo.processInfo.environment["PLOZZ_LOG_STDOUT"] == "1"

    public static func querySummary(_ items: [URLQueryItem]) -> String {  // l10n:content — developer-facing diagnostic
        let allowed = ["ParentId", "IncludeItemTypes", "Filters", "Limit", "StartIndex", "SortBy", "Ids"]
        var parts: [String] = []
        for key in allowed {
            guard let value = items.first(where: {
                $0.name.caseInsensitiveCompare(key) == .orderedSame
            })?.value, !value.isEmpty else { continue }
            parts.append("\(key)=\(value.count > 28 ? String(value.prefix(28)) + "~" : value)")
        }
        return parts.joined(separator: ",")
    }

    public static func makeLine(
        method: String,
        path: String,
        status: Int?,
        milliseconds: Int,
        bytes: Int,
        coalesced: Bool,
        route: String,
        query: String = "",
        error: Int? = nil
    ) -> String {  // l10n:content — developer-facing diagnostic, never localized
        let statusText = status.map(String.init) ?? "-"
        let errorText = error.map { " error=\($0)" } ?? ""
        let queryText = query.isEmpty ? "" : " q=\(query)"
        return "\(method) path=\(path) status=\(statusText) ms=\(milliseconds) "
            + "bytes=\(bytes) coalesced=\(coalesced ? 1 : 0) route=\(route)\(queryText)\(errorText)"
    }

    public static func emit(_ line: @autoclosure () -> String) {
        guard isEnabled else { return }
        let text = "PLZNET " + line()
        if !mirrorsThroughLogger {
            PlozzLog.networking.info(text)
        }
        writeLock.lock()
        defer { writeLock.unlock() }
        try? FileHandle.standardOutput.write(contentsOf: Data((text + "\n").utf8))
    }
}
