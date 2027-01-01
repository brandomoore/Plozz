import Foundation

extension ClientDevice {
    static let modelIdentifier: String = {
        #if targetEnvironment(simulator)
        return ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] ?? ""
        #elseif os(macOS) || targetEnvironment(macCatalyst)
        var bytes = [CChar](repeating: 0, count: 256)
        var count = bytes.count
        guard sysctlbyname("hw.model", &bytes, &count, nil, 0) == 0 else { return "" }
        return String(decoding: bytes.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }, as: UTF8.self)
        #else
        return DiagnosticsReport.machineIdentifier
        #endif
    }()

    public static let modelName = current.modelName(for: modelIdentifier)

    // Use public model names, not unique IDs or raw machine strings. See https://api.ipsw.me/v4/devices.
    func modelName(for identifier: String) -> String { // l10n:content — public hardware names for media server sessions
        switch identifier {
        case "AppleTV5,3": "Apple TV HD"
        case "AppleTV6,2": "Apple TV 4K"
        case "AppleTV11,1": "Apple TV 4K (2nd gen)"
        case "AppleTV14,1": "Apple TV 4K (3rd gen)"

        case "iPhone11,2": "iPhone XS"
        case "iPhone11,4", "iPhone11,6": "iPhone XS Max"
        case "iPhone11,8": "iPhone XR"
        case "iPhone12,1": "iPhone 11"
        case "iPhone12,3": "iPhone 11 Pro"
        case "iPhone12,5": "iPhone 11 Pro Max"
        case "iPhone12,8": "iPhone SE (2nd gen)"
        case "iPhone13,1": "iPhone 12 mini"
        case "iPhone13,2": "iPhone 12"
        case "iPhone13,3": "iPhone 12 Pro"
        case "iPhone13,4": "iPhone 12 Pro Max"
        case "iPhone14,2": "iPhone 13 Pro"
        case "iPhone14,3": "iPhone 13 Pro Max"
        case "iPhone14,4": "iPhone 13 mini"
        case "iPhone14,5": "iPhone 13"
        case "iPhone14,6": "iPhone SE (3rd gen)"
        case "iPhone14,7": "iPhone 14"
        case "iPhone14,8": "iPhone 14 Plus"
        case "iPhone15,2": "iPhone 14 Pro"
        case "iPhone15,3": "iPhone 14 Pro Max"
        case "iPhone15,4": "iPhone 15"
        case "iPhone15,5": "iPhone 15 Plus"
        case "iPhone16,1": "iPhone 15 Pro"
        case "iPhone16,2": "iPhone 15 Pro Max"
        case "iPhone17,1": "iPhone 16 Pro"
        case "iPhone17,2": "iPhone 16 Pro Max"
        case "iPhone17,3": "iPhone 16"
        case "iPhone17,4": "iPhone 16 Plus"
        case "iPhone17,5": "iPhone 16e"
        case "iPhone18,1": "iPhone 17 Pro"
        case "iPhone18,2": "iPhone 17 Pro Max"
        case "iPhone18,3": "iPhone 17"
        case "iPhone18,4": "iPhone Air"
        case "iPhone18,5": "iPhone 17e"
        case "iPhone19,2": "iPhone 18 Pro"
        case "iPhone19,3", "iPhone19,7": "iPhone 18 Pro Max"
        case "iPhone19,4": "iPhone Duo"

        case "iPad7,11", "iPad7,12": "iPad (7th gen)"
        case "iPad8,1", "iPad8,2", "iPad8,3", "iPad8,4": "iPad Pro 11-inch (1st gen)"
        case "iPad8,5", "iPad8,6", "iPad8,7", "iPad8,8": "iPad Pro 12.9-inch (3rd gen)"
        case "iPad8,9", "iPad8,10": "iPad Pro 11-inch (2nd gen)"
        case "iPad8,11", "iPad8,12": "iPad Pro 12.9-inch (4th gen)"
        case "iPad11,1", "iPad11,2": "iPad mini 5"
        case "iPad11,3", "iPad11,4": "iPad Air 3"
        case "iPad11,6", "iPad11,7": "iPad (8th gen)"
        case "iPad12,1", "iPad12,2": "iPad (9th gen)"
        case "iPad13,1", "iPad13,2": "iPad Air 4"
        case "iPad13,4", "iPad13,5", "iPad13,6", "iPad13,7": "iPad Pro 11-inch (M1)"
        case "iPad13,8", "iPad13,9", "iPad13,10", "iPad13,11": "iPad Pro 12.9-inch (M1)"
        case "iPad13,16", "iPad13,17": "iPad Air (M1)"
        case "iPad13,18", "iPad13,19": "iPad (10th gen)"
        case "iPad14,1", "iPad14,2": "iPad mini 6"
        case "iPad14,3", "iPad14,4": "iPad Pro 11-inch (M2)"
        case "iPad14,5", "iPad14,6": "iPad Pro 12.9-inch (M2)"
        case "iPad14,8", "iPad14,9": "iPad Air 11-inch (M2)"
        case "iPad14,10", "iPad14,11": "iPad Air 13-inch (M2)"
        case "iPad15,3", "iPad15,4": "iPad Air 11-inch (M3)"
        case "iPad15,5", "iPad15,6": "iPad Air 13-inch (M3)"
        case "iPad15,7", "iPad15,8": "iPad (A16)"
        case "iPad16,1", "iPad16,2": "iPad mini (A17 Pro)"
        case "iPad16,3", "iPad16,4": "iPad Pro 11-inch (M4)"
        case "iPad16,5", "iPad16,6": "iPad Pro 13-inch (M4)"
        case "iPad16,8", "iPad16,9": "iPad Air 11-inch (M4)"
        case "iPad16,10", "iPad16,11": "iPad Air 13-inch (M4)"
        case "iPad17,1", "iPad17,2": "iPad Pro 11-inch (M5)"
        case "iPad17,3", "iPad17,4": "iPad Pro 13-inch (M5)"
        case "iPad19,1", "iPad19,2": "iPad mini (A20 Pro)"

        case "Mac13,1", "Mac13,2", "Mac14,13", "Mac14,14", "Mac15,14", "Mac16,9", "Mac17,14", "Mac17,15": "Mac Studio"
        case "Mac14,2", "Mac14,15", "Mac15,12", "Mac15,13", "Mac16,12", "Mac16,13", "Mac17,3", "Mac17,4": "MacBook Air"
        case "Mac14,3", "Mac14,12", "Mac16,10", "Mac16,11", "Mac17,16", "Mac18,5": "Mac mini"
        case "Mac14,8": "Mac Pro"
        case "Mac15,4", "Mac15,5", "Mac16,2", "Mac16,3", "Mac18,2": "iMac"
        case "Mac17,5": "MacBook Neo"
        case "Mac14,5", "Mac14,6", "Mac14,7", "Mac14,9", "Mac14,10", "Mac15,3", "Mac15,6", "Mac15,7",
             "Mac15,8", "Mac15,9", "Mac15,10", "Mac15,11", "Mac16,1", "Mac16,5", "Mac16,6", "Mac16,7",
             "Mac16,8", "Mac17,2", "Mac17,6", "Mac17,7", "Mac17,8", "Mac17,9", "Mac17,10", "Mac17,11",
             "Mac17,12", "Mac17,13", "Mac18,1": "MacBook Pro"
        case _ where identifier.hasPrefix("MacBookPro"): "MacBook Pro"
        case _ where identifier.hasPrefix("MacBookAir"): "MacBook Air"
        case _ where identifier.hasPrefix("Macmini"): "Mac mini"
        case _ where identifier.hasPrefix("MacPro"): "Mac Pro"
        case _ where identifier.hasPrefix("iMacPro"): "iMac Pro"
        case _ where identifier.hasPrefix("iMac"): "iMac"
        default: rawValue
        }
    }
}
