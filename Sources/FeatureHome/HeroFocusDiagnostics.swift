import CoreModels
import Foundation
#if canImport(OSLog)
import OSLog
#endif

public enum HeroFocusDiagnostics {
    private static let gate = Gate()

    public static var isEnabled: Bool { gate.isEnabled }

    public static func setEnabled(_ enabled: Bool) { gate.setEnabled(enabled) }

    public static let forceAlternatingButtonCounts: Bool =
        ProcessInfo.processInfo.environment["PLZHFOCUS_ALTBUTTONS"] == "1"

    #if canImport(OSLog)
    private static let logger = Logger(subsystem: "com.plozz.app", category: "herofocus")
    #endif

    private static let mirrorsStandardOut: Bool =
        ProcessInfo.processInfo.environment["PLZHFOCUS_STDOUT"] == "1"

    private static let start = DispatchTime.now().uptimeNanoseconds

    private static func stamp() -> String {
        let now = DispatchTime.now().uptimeNanoseconds
        let ms = Double(now &- start) / 1_000_000
        return String(format: "t+%.0fms", ms)
    }

    public static func emit(_ line: @autoclosure () -> String) {
        guard gate.isEnabled else { return }
        let stamped = "\(stamp()) \(line())"
        #if canImport(OSLog)
        logger.notice("PLZHFOCUS \(stamped, privacy: .public)")
        #endif
        if mirrorsStandardOut {
            try? FileHandle.standardOutput.write(contentsOf: Data(("PLZHFOCUS " + stamped + "\n").utf8))
        }
    }

    public static func entry(_ stage: StaticString) {
        #if DEBUG
        if HandoffDiagnostics.isEnabled {
            HandoffDiagnostics.emit(
                "navigation.entry stage=\(stage) uptime=\(ProcessInfo.processInfo.systemUptime)"
            )
        }
        #endif
        emit("entry stage=\(stage)")
    }

    private final class Gate: @unchecked Sendable {
        private let lock = NSLock()
        private var enabled =
            ProcessInfo.processInfo.environment["PLZHFOCUS_STDOUT"] == "1" ||
            ProcessInfo.processInfo.environment["PLZHFOCUS"] == "1"
        var isEnabled: Bool { lock.lock(); defer { lock.unlock() }; return enabled }
        func setEnabled(_ value: Bool) { lock.lock(); enabled = value; lock.unlock() }
    }
}
