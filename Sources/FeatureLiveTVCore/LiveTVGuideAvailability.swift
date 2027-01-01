import Foundation

public enum LiveTVGuideAvailability: Equatable, Sendable {
    case unknown
    case available
    case none

    public struct Inputs: Equatable, Sendable {
        public var includesLibraryChannels: Bool
        public var serverOffersGuide: Bool
        public var isSettled: Bool
        public var hasGuideSource: Bool
        public var guideSourcesLoaded: Bool
        public var guideChannelCount: Int

        public init(
            includesLibraryChannels: Bool, serverOffersGuide: Bool, isSettled: Bool, hasGuideSource: Bool,
            guideSourcesLoaded: Bool, guideChannelCount: Int
        ) {
            self.includesLibraryChannels = includesLibraryChannels
            self.serverOffersGuide = serverOffersGuide
            self.isSettled = isSettled
            self.hasGuideSource = hasGuideSource
            self.guideSourcesLoaded = guideSourcesLoaded
            self.guideChannelCount = guideChannelCount
        }
    }

    public static func resolve(_ inputs: Inputs) -> LiveTVGuideAvailability {
        if inputs.includesLibraryChannels || inputs.serverOffersGuide { return .available }
        guard inputs.isSettled else { return .unknown }
        if !inputs.hasGuideSource { return .none }
        if inputs.guideSourcesLoaded && inputs.guideChannelCount == 0 { return .none }
        return .available
    }

    public func updated(to new: LiveTVGuideAvailability, hasChannels: Bool) -> LiveTVGuideAvailability {
        new == .unknown && hasChannels ? self : new
    }
}
