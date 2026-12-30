import Foundation

// MARK: - Provider capabilities (additive, non-breaking)

public struct ProviderCapability: OptionSet, Codable, Hashable, Sendable {
    public let rawValue: Int

    public init(rawValue: Int) {
        self.rawValue = rawValue
    }

    public static let video = ProviderCapability(rawValue: 1 << 0)
    public static let music = ProviderCapability(rawValue: 1 << 1)
    public static let remoteSubtitles = ProviderCapability(rawValue: 1 << 2)
    public static let libraryCollections = ProviderCapability(rawValue: 1 << 3)
    public static let videoPlaylists = ProviderCapability(rawValue: 1 << 4)
    public static let personalCollections = ProviderCapability(rawValue: 1 << 5)

    public static let videoOnly: ProviderCapability = [.video]
}

public protocol CapabilityReporting {
    var capabilities: ProviderCapability { get }
}

public extension CapabilityReporting {
    var capabilities: ProviderCapability { .videoOnly }
}

public extension Sequence {
    func advertisesCapability(_ capability: ProviderCapability) -> Bool {
        contains { element in
            if capability.contains(.music), element is MusicProvider {
                return true
            }
            if let reporting = element as? CapabilityReporting {
                return reporting.capabilities.contains(capability)
            }
            return false
        }
    }
}
