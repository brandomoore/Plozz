import Foundation

public enum LiveTVGuideSection: String, Hashable, Sendable {
    case recent, favorites, channels
    case airing
}

public struct LiveTVGuideRowID: Hashable, Sendable {
    public let channelID: String
    public let section: LiveTVGuideSection

    public init(channelID: String, section: LiveTVGuideSection = .channels) {
        self.channelID = channelID
        self.section = section
    }
}

public struct LiveTVGuideChannel: Identifiable, Equatable, Sendable {
    public let channel: LiveTVChannel
    public let section: LiveTVGuideSection
    public let startsSection: Bool
    public var id: LiveTVGuideRowID { LiveTVGuideRowID(channelID: channel.id, section: section) }
}

public struct LiveTVChannelSequence: Sendable {
    private let ids: [String]
    private let idleSlotIDs: Set<String>

    public init(channels: [LiveTVChannel]) {
        var seen = Set<String>()
        ids = channels.map(\.id).filter { seen.insert($0).inserted }
        idleSlotIDs = Set(channels.lazy.filter { $0.eventSlot?.isIdle == true }.map(\.id))
    }

    public var channelIDs: [String] { ids }

    public func neighbor(
        of channelID: String?, offset: Int, visibleChannels: [LiveTVChannel]
    ) -> String? {
        let visible = Set(visibleChannels.map(\.id))
        let available = ids.filter { visible.contains($0) && !idleSlotIDs.contains($0) }
        guard let channelID, let index = available.firstIndex(of: channelID) else { return nil }
        let step = offset % available.count
        return available[(index + step + available.count) % available.count]
    }
}
