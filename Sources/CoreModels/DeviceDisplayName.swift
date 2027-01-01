import Foundation

public enum ClientDevice: String, Sendable, CaseIterable {
    case mac = "Mac"
    case iPhone = "iPhone"
    case iPad = "iPad"
    case appleTV = "Apple TV"
    case unknown = "Apple device"

    public static let current: ClientDevice = {
        #if os(macOS) || targetEnvironment(macCatalyst)
        return .mac
        #elseif os(tvOS)
        return .appleTV
        #elseif os(iOS)
        if ProcessInfo.processInfo.isiOSAppOnMac { return .mac }
        return family(modelIdentifier: modelIdentifier)
        #else
        return .unknown
        #endif
    }()

    static func family(modelIdentifier: String) -> Self {
        if modelIdentifier.hasPrefix("iPad") { return .iPad }
        if modelIdentifier.hasPrefix("iPhone") { return .iPhone }
        if modelIdentifier.hasPrefix("AppleTV") { return .appleTV }
        if modelIdentifier.hasPrefix("Mac") { return .mac }
        return .unknown
    }

    public var platform: String {
        switch self {
        case .mac: "macOS"
        case .appleTV: "tvOS"
        case .iPhone, .iPad: "iOS"
        case .unknown: "Unknown"
        }
    }

    // Session monitors infer the platform from the product before consulting other fields.
    public var sessionProduct: String { // l10n:content — media server client identification
        "Plozz for \(self == .mac ? platform : rawValue)"
    }
}

/// Unlike `gethostname()`, `ProcessInfo.hostName` can prompt for local network access and block on
/// reverse DNS long enough to trigger the launch watchdog. Keep it off the main thread.
public enum DeviceDisplayName {
    private static let cacheKey = "com.plozz.deviceDisplayName.cached.v1"

    public static var serverName: String {
        #if targetEnvironment(simulator)
        let host = ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"]
        #else
        let host = posixHostName()
        #endif
        return serverName(host: host, model: ClientDevice.modelName)
    }

    static func serverName(host: String?, model: String) -> String {
        guard let host, !host.isEmpty else { return model }
        let name = fromHostName(host, fallback: model)
        guard !name.contains("."), !name.contains(","),
              name.rangeOfCharacter(from: .controlCharacters) == nil,
              !ClientDevice.allCases.contains(where: { $0.rawValue.caseInsensitiveCompare(name) == .orderedSame })
        else { return model }
        return name
    }

    public static func current(
        fallback: @autoclosure () -> String,
        defaults: UserDefaults = .standard
    ) -> String {
        if let cached = defaults.string(forKey: cacheKey), !cached.isEmpty {
            return cached
        }
        let fb = fallback()
        if let posix = posixHostName() {
            let pretty = fromHostName(posix, fallback: fb)
            if pretty != fb {
                defaults.set(pretty, forKey: cacheKey)
                return pretty
            }
        }
        scheduleBackgroundRefresh(fallback: fb, defaults: defaults)
        return fb
    }

    private static func posixHostName() -> String? {
        var buffer = [CChar](repeating: 0, count: 256)
        guard gethostname(&buffer, buffer.count) == 0 else { return nil }
        let name = String(cString: buffer).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.lowercased() != "localhost" else { return nil }
        return name
    }

    private static let refreshFlag = NSLock()
    private static var refreshStarted = false

    private static func scheduleBackgroundRefresh(fallback: String, defaults: UserDefaults) {
        refreshFlag.lock()
        guard !refreshStarted else { refreshFlag.unlock(); return }
        refreshStarted = true
        refreshFlag.unlock()
        DispatchQueue.global(qos: .utility).async {
            let host = ProcessInfo.processInfo.hostName
            let pretty = fromHostName(host, fallback: fallback)
            if pretty != fallback {
                defaults.set(pretty, forKey: cacheKey)
            }
        }
    }

    public static func fromHostName(_ hostName: String, fallback: String) -> String {
        let trimmed = hostName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.lowercased() != "localhost" else { return fallback }
        let base = trimmed.replacingOccurrences(of: ".local", with: "")
        guard !base.isEmpty else { return fallback }
        let pretty = base
            .split(separator: "-")
            .map(prettifyWord)
            .joined(separator: " ")
        return pretty.isEmpty ? fallback : pretty
    }

    private static func prettifyWord(_ word: Substring) -> String {
        let s = String(word)
        switch s.lowercased() {
        case "tv": return "TV"
        case "ipad": return "iPad"
        case "iphone": return "iPhone"
        case "ipod": return "iPod"
        case "imac": return "iMac"
        case "macbook": return "MacBook"
        default:
            guard let first = s.first else { return s }
            return first.uppercased() + s.dropFirst()
        }
    }
}
