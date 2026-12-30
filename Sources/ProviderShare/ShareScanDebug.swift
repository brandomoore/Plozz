import Foundation

enum ShareScanDebug {
    static let scanInterval: TimeInterval? = {
        guard let raw = ProcessInfo.processInfo.environment["PLZSCAN_INTERVAL"],
              let value = TimeInterval(raw), value >= 0
        else { return nil }
        return value
    }()

    static let forceDeep: Bool? = {
        switch ProcessInfo.processInfo.environment["PLZSCAN_DEEP"] {
        case "1": return true
        case "0": return false
        default: return nil
        }
    }()

    static var isActive: Bool {
        scanInterval != nil || forceDeep != nil
    }

    static var summary: String {
        var parts: [String] = []
        if let scanInterval { parts.append("interval=\(scanInterval)s") }
        if let forceDeep { parts.append("deep=\(forceDeep)") }
        return parts.isEmpty ? "off" : parts.joined(separator: " ")
    }
}
