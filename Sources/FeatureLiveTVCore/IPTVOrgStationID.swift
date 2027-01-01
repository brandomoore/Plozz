import Foundation

public struct IPTVOrgStationID: Hashable, Sendable {
    public let channelID: String
    public let feedID: String?

    public var country: String {
        String(channelID.suffix(2))
    }

    public var rawValue: String { feedID.map { "\(channelID)@\($0)" } ?? channelID }

    public init?(_ value: String?) {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty, value.utf8.count <= 256 else { return nil }
        let parts = value.split(separator: "@", maxSplits: 1, omittingEmptySubsequences: false)
        let channel = String(parts[0])
        let feed = parts.count == 2 ? String(parts[1]) : nil
        guard channel.range(of: #"^[A-Za-z0-9&+!]+\.[a-z]{2}$"#, options: .regularExpression) != nil
        else { return nil }
        if let feed, feed.range(of: #"^[A-Za-z0-9]+$"#, options: .regularExpression) == nil { return nil }
        channelID = channel
        feedID = feed
    }
}
