import Foundation
#if canImport(OSLog)
import OSLog
#endif

public enum HeroArtDiagnostics {
    public static let isEnabled: Bool = {
        switch ProcessInfo.processInfo.environment["PLZHEROART"] {
        case "1": return true
        case "0":
            if let latchURL { try? FileManager.default.removeItem(at: latchURL) }
            return false
        default:
            return FileManager.default.fileExists(atPath: latchURL?.path ?? "")
        }
    }()

    /// Apply the latch at startup because lazy initialization of `isEnabled` can miss a request
    /// to turn off tracing if nothing emits a trace.
    public static func armLatchIfTracing() {
        switch ProcessInfo.processInfo.environment["PLZHEROART"] {
        case "1":
            startPersistentTrace()
        case "0":
            if let latchURL { try? FileManager.default.removeItem(at: latchURL) }
        default:
            break
        }
        _ = isEnabled
    }

    private static var latchURL: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("plzheroart.on")
    }

    private static let fileSink = HeroArtDiagnosticsFileSink(enabled: isEnabled)

    #if canImport(OSLog)
    private static let logger = Logger(subsystem: "com.plozz.app", category: "heroart")
    #endif

    private static let clock: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()

    private static let seen = HeroArtDiagnosticsSeen()

    public static func emit(_ line: @autoclosure () -> String) {
        guard isEnabled else { return }
        write(line())
    }

    public static func emitOnce(
        stage: String,
        key: @autoclosure () -> String,
        _ line: () -> String
    ) {
        guard isEnabled, seen.insert("\(stage)|\(key())") else { return }
        write(line())
    }

    private static func write(_ line: String) {
        let stamped = "PLZHEROART \(clock.string(from: Date())) \(line)"
        #if canImport(OSLog)
        logger.notice("\(stamped, privacy: .public)")
        #endif
        fileSink.write(Data((stamped + "\n").utf8))
    }

    public static func brief(_ url: URL?) -> String {
        guard let url else { return "nil" }
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return url.absoluteString
        }
        let path = parts.path.split(separator: "/").suffix(3).joined(separator: "/")
        let interesting = ["tag", "index", "url", "maxWidth"]
        let query = (parts.queryItems ?? [])
            .filter { interesting.contains($0.name) }
            .map { "\($0.name)=\(($0.value ?? "").suffix(40))" }
            .joined(separator: "&")
        return query.isEmpty ? path : "\(path)?\(query)"
    }

    public static func brief(_ reference: ArtworkReference?) -> String {
        guard let reference else { return "nil" }
        switch reference {
        case .remote(let url):
            return brief(url)
        case .networkFile(let file):
            return "file:\(file.catalogArtworkID.suffix(24))"
        }
    }

    public static func startPersistentTrace() {
        guard let latchURL else { return }
        FileManager.default.createFile(atPath: latchURL.path, contents: nil)
    }
}

private final class HeroArtDiagnosticsFileSink: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.plozz.app.heroart-trace", qos: .utility)
    private var handle: FileHandle?

    init(enabled: Bool) {
        guard enabled,
              let caches = FileManager.default
                  .urls(for: .cachesDirectory, in: .userDomainMask).first
        else { return }
        let url = caches.appendingPathComponent("plzheroart.log")
        if !FileManager.default.fileExists(atPath: url.path) {
            FileManager.default.createFile(atPath: url.path, contents: nil)
        }
        handle = try? FileHandle(forWritingTo: url)
        try? handle?.seekToEnd()
    }

    deinit { try? handle?.close() }

    func write(_ data: Data) {
        guard handle != nil else { return }
        queue.async { [weak self] in
            try? self?.handle?.write(contentsOf: data)
        }
    }
}

private final class HeroArtDiagnosticsSeen: @unchecked Sendable {
    private let lock = NSLock()
    private var keys = Set<String>()

    func insert(_ key: String) -> Bool {
        lock.withLock {
            if keys.count > 2_000 { keys.removeAll(keepingCapacity: true) }
            return keys.insert(key).inserted
        }
    }
}
