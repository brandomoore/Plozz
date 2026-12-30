import Foundation
#if canImport(OSLog)
import OSLog
#endif

enum HeroForegroundConfig {
    static let useUIKitForeground: Bool =
        ProcessInfo.processInfo.environment["PLZHERO_UIKIT_FOREGROUND"] != "0"

    static let useSwiftUIFlatChrome: Bool =
        ProcessInfo.processInfo.environment["PLZHERO_SWIFTUI_FLAT"] == "1"

    /// UIGlassEffect resamples the moving backdrop every frame and stalls page transitions, so
    /// keep live glass opt-in.
    enum PillStyle: String {
        case clean, glassish, glass
    }

    static let pillStyle: PillStyle = {
        let raw = ProcessInfo.processInfo.environment["PLZHERO_UIKIT_PILLSTYLE"]?
            .lowercased() ?? ""
        return PillStyle(rawValue: raw) ?? .clean
    }()

    static var useGlass: Bool { pillStyle == .glass }

    static let useGauge: Bool =
        ProcessInfo.processInfo.environment["PLZHERO_UIKIT_GAUGE"] != "0"
}

enum HeroForegroundDiagnostics {
    static let isEnabled: Bool =
        ProcessInfo.processInfo.environment["PLZHERO_UIKIT_STDOUT"] == "1" ||
        ProcessInfo.processInfo.environment["PLZHERO_UIKIT"] == "1"

    private static let mirrorsStandardOut: Bool =
        ProcessInfo.processInfo.environment["PLZHERO_UIKIT_STDOUT"] == "1"

    #if canImport(OSLog)
    private static let logger = Logger(subsystem: "com.plozz.app", category: "heroforeground")
    #endif

    private static let start = DispatchTime.now().uptimeNanoseconds

    private static func stamp() -> String {
        let ms = Double(DispatchTime.now().uptimeNanoseconds &- start) / 1_000_000
        return String(format: "t+%.0fms", ms)
    }

    static func emit(_ line: @autoclosure () -> String) {
        guard isEnabled else { return }
        let text = "PLZHUIFG \(stamp()) \(line())"
        #if canImport(OSLog)
        logger.notice("\(text, privacy: .public)")
        #endif
        if mirrorsStandardOut {
            try? FileHandle.standardOutput.write(contentsOf: Data((text + "\n").utf8))
        }
    }

    @discardableResult
    static func measure<T>(_ label: String, _ body: () -> T) -> T {   // l10n:content — instrumentation label
        guard isEnabled else { return body() }
        let startNs = DispatchTime.now().uptimeNanoseconds
        let result = body()
        let ms = Double(DispatchTime.now().uptimeNanoseconds &- startNs) / 1_000_000
        emit(String(format: "%@ %.2fms", label, ms))
        return result
    }
}
