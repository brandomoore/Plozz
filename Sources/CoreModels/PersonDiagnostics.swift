import Foundation
#if canImport(OSLog)
import OSLog
#endif

public enum PersonDiagnostics {
    public static let isEnabled: Bool = {
        if ProcessInfo.processInfo.environment["PLZPERSON"] == "1" { return true }
        return FileManager.default.fileExists(atPath: latchURL?.path ?? "")
    }()

    public static func armLatchIfTracing() {
        guard ProcessInfo.processInfo.environment["PLZPERSON"] == "1" else { return }
        startPersistentTrace()
    }

    private static var latchURL: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("plzperson.on")
    }

    private static let fileSink = PersonDiagnosticsFileSink(enabled: isEnabled)

    #if canImport(OSLog)
    private static let logger = Logger(subsystem: "com.plozz.app", category: "person")
    #endif

    private static let clock: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()

    public static func emit(_ line: String) {
        guard isEnabled else { return }
        let stamped = "PLZPERSON \(clock.string(from: Date())) \(line)"
        #if canImport(OSLog)
        logger.notice("\(stamped, privacy: .public)")
        #endif
        let data = Data((stamped + "\n").utf8)
        try? FileHandle.standardOutput.write(contentsOf: data)
        fileSink.write(data)
    }

    public static func startPersistentTrace() {
        guard let latchURL else { return }
        FileManager.default.createFile(atPath: latchURL.path, contents: nil)
    }
}

private final class PersonDiagnosticsFileSink: @unchecked Sendable {
    private let lock = NSLock()
    private var handle: FileHandle?

    init(enabled: Bool) {
        guard enabled,
              let caches = FileManager.default
                  .urls(for: .cachesDirectory, in: .userDomainMask).first
        else { return }
        let url = caches.appendingPathComponent("plzperson.log")
        if !FileManager.default.fileExists(atPath: url.path) {
            FileManager.default.createFile(atPath: url.path, contents: nil)
        }
        handle = try? FileHandle(forWritingTo: url)
        try? handle?.seekToEnd()
    }

    deinit { try? handle?.close() }

    func write(_ data: Data) {
        lock.withLock { try? handle?.write(contentsOf: data) }
    }
}
