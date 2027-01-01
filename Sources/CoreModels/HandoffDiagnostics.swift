import CryptoKit
import Foundation
#if canImport(OSLog)
import OSLog
#endif

public enum HandoffDiagnostics {
    private static let gate = Gate()

    public static var isEnabled: Bool { gate.isEnabled }

    #if PLOZZ_DIAGNOSTICS && os(tvOS)
    public static let remoteTouchTrace = ProcessInfo.processInfo.environment["PLOZZ_REMOTE_TRACE"] == "1"
    #else
    public static var remoteTouchTrace: Bool { false }
    #endif

    public static func setEnabled(_ enabled: Bool) { gate.setEnabled(enabled) }

    #if canImport(OSLog)
    private static let logger = Logger(subsystem: "com.plozz.app", category: "handoff")
    #endif

    private static let mirrorsStandardOut: Bool =
        ProcessInfo.processInfo.environment["PLZXHAND_STDOUT"] == "1"
    private static let recorder = PlaybackTraceRecorder(
        directory: FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Plozz", isDirectory: true)
    ) { issue in
        #if canImport(OSLog)
        logger.error("Playback trace storage: \(issue.rawValue, privacy: .public)")
        #endif
    }

    public static func emit(_ line: String) {
        guard gate.isEnabled else { return }
        #if canImport(OSLog)
        logger.notice("PLZXHAND \(line, privacy: .public)")
        #endif
        #if PLOZZ_DIAGNOSTICS
        recorder.append(line)
        #endif
        if mirrorsStandardOut {
            try? FileHandle.standardOutput.write(contentsOf: Data(("PLZXHAND " + line + "\n").utf8))
        }
    }

    public static func ms(_ from: Date, _ to: Date = Date()) -> String {
        String(format: "%.0fms", to.timeIntervalSince(from) * 1000)
    }

    public static func correlationID(_ value: String?) -> String {
        guard let value, !value.isEmpty else { return "none" }
        let digits = Array("0123456789abcdef".utf8)
        var hex: [UInt8] = []
        hex.reserveCapacity(16)
        for byte in SHA256.hash(data: Data(value.utf8)).prefix(8) {
            hex.append(digits[Int(byte >> 4)])
            hex.append(digits[Int(byte & 15)])
        }
        return String(decoding: hex, as: UTF8.self)
    }

    public static func persistentPlaybackLogText() -> String {
        #if PLOZZ_DIAGNOSTICS
        recorder.snapshot()
        #else
        ""
        #endif
    }

    static func preservePlaybackFailure(_ entry: PlaybackDiagnosticJournal.Entry) {
        #if PLOZZ_DIAGNOSTICS
        guard isEnabled else { return }
        recorder.append(playbackFailureLine(entry), failure: true, attempt: entry.attempt, timestamp: entry.timestamp)
        #endif
    }

    static func playbackFailureLine(_ entry: PlaybackDiagnosticJournal.Entry) -> String {
        "playback FAILURE event=\(entry.event.rawValue) session=\(entry.session) attempt=\(entry.attempt)"
            + " stage=\(entry.stage?.rawValue ?? entry.liveFailure?.stage.rawValue ?? "unknown")"
            + " provider=\(entry.facts.provider?.rawValue ?? "unknown")"
            + " engine=\(entry.facts.engine?.rawValue ?? "unknown")"
            + " code=\(entry.failure?.code.rawValue ?? entry.liveFailure?.engineFailure.rawValue ?? "unknown")"
            + " domain=\(entry.failure?.domain?.rawValue ?? entry.liveFailure?.domain.rawValue ?? "unknown")"
            + " nativeCode=\((entry.failure?.nativeCode ?? entry.liveFailure?.code).map(String.init) ?? "none")"
            + " httpStatus=\((entry.failure?.httpStatus ?? entry.liveFailure?.httpStatus).map(String.init) ?? "none")"
    }

    public static func errorCode(_ error: AppError) -> String {
        switch error {
        case .serverUnreachable: return "serverUnreachable"
        case .invalidResponse: return "invalidResponse"
        case .unauthorized: return "unauthorized"
        case .profilePINRequired: return "profilePINRequired"
        case .accessRestricted: return "accessRestricted"
        case .invalidCredentials: return "invalidCredentials"
        case .notFound: return "notFound"
        case .conflict: return "conflict"
        case .rateLimited: return "rateLimited"
        case .quickConnectUnavailable: return "quickConnectUnavailable"
        case .quickConnectExpired: return "quickConnectExpired"
        case .cancelled: return "cancelled"
        case .decoding: return "decoding"
        case .unknown: return "unknown"
        }
    }

    public static func redactedDetail(_ raw: String) -> String {
        var result = raw.replacingOccurrences(
            of: #"https?://\S+"#,
            with: "<url>",
            options: .regularExpression
        )
        result = result.replacingOccurrences(
            of: #"(?i)(authorization|x-plex-token|token|secret|api[_-]?key)\s*[:=]\s*([^\s&]+)"#,
            with: "$1=<redacted>",
            options: .regularExpression
        )
        result = result
            .replacingOccurrences(
                of: #"\s+"#,
                with: " ",
                options: .regularExpression
            )
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return String(result.prefix(500))
    }

    private final class Gate: @unchecked Sendable {
        private let lock = NSLock()
        private var enabled: Bool = {
            #if PLOZZ_DIAGNOSTICS
            true
            #else
            ProcessInfo.processInfo.environment["PLZXHAND_STDOUT"] == "1"
            #endif
        }()
        var isEnabled: Bool { lock.lock(); defer { lock.unlock() }; return enabled }
        func setEnabled(_ value: Bool) { lock.lock(); enabled = value; lock.unlock() }
    }

}
