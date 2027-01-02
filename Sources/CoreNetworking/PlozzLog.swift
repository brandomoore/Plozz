import Foundation
import CoreModels
#if canImport(OSLog)
import OSLog
#endif

public struct PlozzLogger: Sendable {
    private let category: String

    #if canImport(OSLog)
    private let logger: Logger

    init(category: String) {
        self.category = category
        self.logger = Logger(subsystem: PlozzLog.subsystem, category: category)
    }

    public func debug(_ message: String) {  // l10n:content — developer-facing log message, never localized
        logger.debug("\(message, privacy: .public)")
        PlozzLog.record(.debug, category: category, message: message)
    }
    public func info(_ message: String) {  // l10n:content — developer-facing log message, never localized
        logger.info("\(message, privacy: .public)")
        PlozzLog.record(.info, category: category, message: message)
    }
    public func error(_ message: String) {  // l10n:content — developer-facing log message, never localized
        logger.error("\(message, privacy: .public)")
        PlozzLog.record(.error, category: category, message: message)
    }
    #else
    init(category: String) { self.category = category }
    public func debug(_ message: String) { PlozzLog.record(.debug, category: category, message: message) }  // l10n:content — developer-facing log message, never localized
    public func info(_ message: String) { PlozzLog.record(.info, category: category, message: message) }  // l10n:content — developer-facing log message, never localized
    public func error(_ message: String) { PlozzLog.record(.error, category: category, message: message) }  // l10n:content — developer-facing log message, never localized
    #endif
}

public enum PlozzLog {
    static let subsystem = "com.plozz.app"
    private static let mirrorsStandardOut =
        ProcessInfo.processInfo.environment["PLOZZ_LOG_STDOUT"] == "1"
    private static let standardOutLock = NSLock()

    public static let networking = PlozzLogger(category: "networking")
    public static let auth = PlozzLogger(category: "auth")
    public static let discovery = PlozzLogger(category: "discovery")
    public static let playback = PlozzLogger(category: "playback")
    public static let app = PlozzLogger(category: "app")
    public static let sync = PlozzLogger(category: "sync")

    private static let bootMirrorsStdout: Bool =
        ProcessInfo.processInfo.environment["PLZBOOT_STDOUT"] == "1"

    public static func boot(_ message: String) {  // l10n:content — developer-facing boot telemetry, never localized
        app.info("PLZBOOT \(message)")
        if bootMirrorsStdout {
            try? FileHandle.standardOutput.write(contentsOf: Data(("PLZBOOT " + message + "\n").utf8))
        }
    }

    static let sensitiveHeaders: Set<String> = [
        "authorization",
        "token",
        "x-emby-authorization",
        "x-emby-token",
        "x-connect-usertoken",
        "x-mediabrowser-token",
        "x-plex-token",
        "x-profile-token"
    ]

    public static func redact(headers: [String: String]) -> [String: String] {
        headers.reduce(into: [String: String]()) { result, pair in
            if sensitiveHeaders.contains(pair.key.lowercased()) {
                result[pair.key] = "<redacted>"
            } else {
                result[pair.key] = pair.value
            }
        }
    }

    public static func redact(url: URL) -> String {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return "<private>"
        }
        let sensitiveQuery: Set<String> = [
            "secret", "api_key", "apikey", "x-plex-token", "token", "pin",
            "opentoken", "livestreamid", "playsessionid", "username", "password", "st",
            "access_token", "refresh_token", "signature", "sig", "u", "t", "s", "p"
        ]
        components.queryItems = components.queryItems?.map { item in
            (sensitiveQuery.contains(item.name.lowercased())
                || item.name.lowercased().hasPrefix("x-amz-")
                || item.name.lowercased().hasPrefix("x-goog-"))
                ? URLQueryItem(name: item.name, value: "<redacted>")
                : item
        }
        return components.string ?? url.path
    }

    // MARK: - Recent-log ring buffer

    public enum Level: String, Codable, Sendable {
        case debug, info, error
    }

    public struct LogEntry: Sendable, Identifiable {
        public let id: UUID
        public let date: Date
        public let level: Level
        public let category: String
        public let message: String  // l10n:content — developer-facing captured log line, never localized
    }

    private final class RingBuffer: @unchecked Sendable {
        private let lock = NSLock()
        private var entries: [LogEntry] = []
        private let capacity: Int

        init(capacity: Int) {
            self.capacity = capacity
            entries.reserveCapacity(capacity)
        }

        func append(_ entry: LogEntry) {
            lock.lock(); defer { lock.unlock() }
            entries.append(entry)
            if entries.count > capacity {
                entries.removeFirst(entries.count - capacity)
            }
        }

        func snapshot() -> [LogEntry] {
            lock.lock(); defer { lock.unlock() }
            return entries
        }
    }

    private static let ring = RingBuffer(capacity: 500)

    static func record(_ level: Level, category: String, message: String) {  // l10n:content — developer-facing log message, never localized
        ring.append(LogEntry(id: UUID(), date: Date(), level: level, category: category, message: message))
        guard mirrorsStandardOut else { return }
        standardOutLock.lock()
        defer { standardOutLock.unlock() }
        try? FileHandle.standardOutput.write(
            contentsOf: Data(("PLZLOG [\(level.rawValue)] \(category): \(message)\n").utf8)
        )
    }

    public static func recentEntries(limit: Int = 200) -> [LogEntry] {
        let all = ring.snapshot()
        guard limit < all.count else { return all }
        return Array(all.suffix(limit))
    }

    /// Local logs can contain server and media details. Use activityExport for outbound
    /// reports.
    public static func recentLogText(limit: Int = 100) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return recentEntries(limit: limit)
            .map { "\(formatter.string(from: $0.date)) [\($0.level.rawValue)] \($0.category): \($0.message)" }
            .joined(separator: "\n")
    }

    public struct ActivityExport: Encodable, Sendable {
        private let schema = 1
        private let entries: [ActivityEntry]

        fileprivate init(entries: [LogEntry], scope: DiagnosticExportScope) {
            self.entries = entries.suffix(500).map {
                ActivityEntry(ageMilliseconds: scope.ageMilliseconds(for: $0.date),
                              category: ActivityCategory(rawValue: $0.category) ?? .other, level: $0.level)
            }
        }

        public var supportText: String { // l10n:content — fixed technical support protocol fields, not UI copy
            (["format=plozz-activity-1", "message_text=excluded"] + entries.map {
                let age = $0.ageMilliseconds.map(String.init) ?? "unknown"
                return "age_ms=\(age) category=\($0.category.rawValue) level=\($0.level.rawValue)"
            }).joined(separator: "\n")
        }
    }

    private enum ActivityCategory: String, Encodable, Sendable {
        case networking, auth, discovery, playback, app, sync, other
    }

    private struct ActivityEntry: Encodable, Sendable {
        let ageMilliseconds: Int?
        let category: ActivityCategory
        let level: Level
    }

    public static func activityExport(
        entries: [LogEntry]? = nil, scope: DiagnosticExportScope = DiagnosticExportScope()
    ) -> ActivityExport {
        ActivityExport(entries: entries ?? recentEntries(limit: 500), scope: scope)
    }

    public static func privacyFilteredLogText(entries: [LogEntry]) -> String {
        activityExport(entries: entries).supportText
    }
}
