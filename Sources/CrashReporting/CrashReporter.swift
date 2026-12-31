import CoreModels
import Foundation

public struct CrashReportContext: Sendable {
    public var releaseName: String
    public var version: String
    public var build: String
    public var environment: String
    public var systemVersion: String
    public var deviceModel: String
    /// These strings go into crash reports and must identify provider kinds, never server names
    /// or URLs.
    public var providers: [String]

    public init(
        releaseName: String,
        version: String,
        build: String,
        environment: String,
        systemVersion: String,
        deviceModel: String,
        providers: [String]
    ) {
        self.releaseName = releaseName
        self.version = version
        self.build = build
        self.environment = environment
        self.systemVersion = systemVersion
        self.deviceModel = deviceModel
        self.providers = providers
    }

    public static func make(
        bundleIdentifier: String,
        version: String,
        build: String,
        providers: [String],
        environment: String
    ) -> CrashReportContext {
        CrashReportContext(
            releaseName: "\(bundleIdentifier)@\(version)+\(build)",
            version: version,
            build: build,
            environment: environment,
            systemVersion: currentSystemVersion(),
            deviceModel: deviceModelIdentifier(),
            providers: providers
        )
    }

    static func currentSystemVersion() -> String {  // l10n:content — crash-report tag metadata, never displayed to users
        let v = ProcessInfo.processInfo.operatingSystemVersion
        #if os(tvOS)
        let platform = "tvOS"
        #elseif os(iOS)
        let platform = "iOS"
        #elseif os(macOS)
        let platform = "macOS"
        #else
        let platform = "Apple OS"
        #endif
        return "\(platform) \(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
    }

    static func deviceModelIdentifier() -> String {
        var system = utsname()
        uname(&system)
        let mirror = Mirror(reflecting: system.machine)
        let identifier = mirror.children.reduce(into: "") { partial, element in
            guard let value = element.value as? Int8, value != 0 else { return }
            partial.append(Character(UnicodeScalar(UInt8(value))))
        }
        return identifier.isEmpty ? "unknown" : identifier
    }
}

public enum CrashReportScreen: String, Sendable {
    case startup, home, library, allLibraries, detail, settings, watchlist, search
    case music, liveTV, downloads, playback, profiles, unknown

    public init(context: String) {
        switch context {
        case "startup": self = .startup
        case "home": self = .home
        case "library": self = .library
        case "allLibraries": self = .allLibraries
        case "detail": self = .detail
        case "settings": self = .settings
        case "watchlist": self = .watchlist
        case "search": self = .search
        case "music": self = .music
        case "liveTV": self = .liveTV
        case "downloads": self = .downloads
        case "playback": self = .playback
        case "profiles": self = .profiles
        default: self = context.hasPrefix("library:") ? .library : .unknown
        }
    }
}

@MainActor
public protocol CrashReporter: AnyObject {
    var isActive: Bool { get }
    func start(context: CrashReportContext)
    func update(context: CrashReportContext)
    func setScreen(_ screen: CrashReportScreen)
    func stop()
}

@MainActor
public final class NoopCrashReporter: CrashReporter {
    public init() {}
    public private(set) var isActive = false
    public func start(context: CrashReportContext) {}
    public func update(context: CrashReportContext) {}
    public func setScreen(_ screen: CrashReportScreen) {}
    public func stop() {}
}

@MainActor
public final class CrashReportingController {
    private let reporter: CrashReporter
    private var screen: CrashReportScreen = .startup

    public let isConfigured: Bool

    public init(dsn: String = CrashReportingController.bundleDSN()) {
        let trimmed = dsn.trimmingCharacters(in: .whitespacesAndNewlines)
        let isUnresolvedBuildSetting =
            trimmed.hasPrefix("$(") && trimmed.hasSuffix(")")
        #if canImport(Sentry)
        if trimmed.isEmpty || isUnresolvedBuildSetting {
            self.reporter = NoopCrashReporter()
            self.isConfigured = false
        } else {
            self.reporter = SentryCrashReporter(dsn: trimmed)
            self.isConfigured = true
        }
        #else
        self.reporter = NoopCrashReporter()
        self.isConfigured = false
        #endif
    }

    init(reporter: CrashReporter, isConfigured: Bool) {
        self.reporter = reporter
        self.isConfigured = isConfigured
    }

    public func apply(enabled: Bool, context: CrashReportContext) {
        CommunityInsights.shared.setActive(isConfigured && enabled)
        guard isConfigured else { return }
        if enabled {
            if reporter.isActive {
                reporter.update(context: context)
            } else {
                reporter.start(context: context)
                reporter.setScreen(screen)
            }
        } else if reporter.isActive {
            reporter.stop()
        }
    }

    public func setScreen(_ screen: CrashReportScreen) {
        guard self.screen != screen else { return }
        self.screen = screen
        if isConfigured && reporter.isActive {
            reporter.setScreen(screen)
        }
    }

    public static nonisolated func bundleDSN() -> String {
        (Bundle.main.object(forInfoDictionaryKey: "PlozzSentryDSN") as? String) ?? ""
    }
}
