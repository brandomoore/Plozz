import Foundation
import CoreModels
#if canImport(OSLog)
import OSLog
#endif

public enum HomePerfDiagnostics {
    #if canImport(OSLog)
    private static let signposter = OSSignposter(
        subsystem: "com.plozz.app",
        category: "homeperf"
    )
    private static let logger = Logger(subsystem: "com.plozz.app", category: "homeperf")
    private static let animationLog = OSLog(subsystem: "com.plozz.app", category: "homeanimation")
    @MainActor private static var pendingAnimation: (name: StaticString, end: DispatchWorkItem)?
    #endif

    private static let store = Store()
    private static let outputQueue = DispatchQueue(label: "com.plozz.homeperf.output", qos: .utility)

    public static let isStdoutMirrorEnabled: Bool =
        ProcessInfo.processInfo.environment["PLZPERF_STDOUT"] == "1"

    private static let isAnimationCaptureEnabled =
        ProcessInfo.processInfo.environment["PLZPERF_ANIMATIONS"] == "1"

    @MainActor
    public static func recordNavigationAnimation(receding: Bool) {
        guard isAnimationCaptureEnabled else { return }
        #if canImport(OSLog)
        if let pendingAnimation {
            pendingAnimation.end.cancel()
            os_signpost(.end, log: animationLog, name: pendingAnimation.name)
        }
        let name: StaticString = receding ? "HomeRecede" : "HomeReturn"
        os_signpost(.animationBegin, log: animationLog, name: name)
        let end = DispatchWorkItem {
            MainActor.assumeIsolated {
                os_signpost(.end, log: animationLog, name: name)
                pendingAnimation = nil
            }
        }
        pendingAnimation = (name, end)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: end)
        #endif
    }

    private static let start = DispatchTime.now().uptimeNanoseconds

    public static func emitLine(_ line: @autoclosure () -> String) {
        guard isStdoutMirrorEnabled else { return }
        let origin = start
        let now = DispatchTime.now().uptimeNanoseconds
        let stamp = String(format: "t+%.0fms", Double(now &- origin) / 1_000_000)
        let text = "PLZPERF \(stamp) \(line())"
        #if canImport(OSLog)
        logger.notice("\(text, privacy: .public)")
        #endif
        outputQueue.async {
            if BrowseDiagnostics.isEnabled {
                BrowseDiagnostics.emit(text)
            } else {
                try? FileHandle.standardOutput.write(contentsOf: Data((text + "\n").utf8))
            }
        }
    }

    public static var lastCurateMs: Double? { store.lastCurateMs }
    public static var lastArtworkMs: Double? { store.lastArtworkMs }

    public static func measureCurate<T>(_ body: () async -> T) async -> T {
        #if canImport(OSLog)
        let interval = signposter.beginInterval("HomeHero.curate")
        #endif
        let startNs = DispatchTime.now().uptimeNanoseconds
        let result = await body()
        store.recordCurate(elapsedMs(since: startNs))
        #if canImport(OSLog)
        signposter.endInterval("HomeHero.curate", interval)
        #endif
        return result
    }

    public static func measureArtwork<T>(_ body: () async -> T) async -> T {
        #if canImport(OSLog)
        let interval = signposter.beginInterval("HomeHero.artwork")
        #endif
        let startNs = DispatchTime.now().uptimeNanoseconds
        let result = await body()
        store.recordArtwork(elapsedMs(since: startNs))
        #if canImport(OSLog)
        signposter.endInterval("HomeHero.artwork", interval)
        #endif
        return result
    }

    private static func elapsedMs(since startNs: UInt64) -> Double {
        Double(DispatchTime.now().uptimeNanoseconds &- startNs) / 1_000_000
    }

    private final class Store: @unchecked Sendable {
        private let lock = NSLock()
        private var _lastCurateMs: Double?
        private var _lastArtworkMs: Double?

        var lastCurateMs: Double? { lock.lock(); defer { lock.unlock() }; return _lastCurateMs }
        var lastArtworkMs: Double? { lock.lock(); defer { lock.unlock() }; return _lastArtworkMs }

        func recordCurate(_ ms: Double) { lock.lock(); _lastCurateMs = ms; lock.unlock() }
        func recordArtwork(_ ms: Double) { lock.lock(); _lastArtworkMs = ms; lock.unlock() }
    }
}
