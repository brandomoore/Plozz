import Foundation

public struct MediaSourceRef: Codable, Hashable, Identifiable, Sendable {
    public var accountID: String
    public var itemID: String
    public var libraryID: String?
    /// An untyped cached peer can point to a different media kind. Trust it only if it
    /// identifies the item itself.
    public var kind: MediaItemKind?
    public var providerKind: ProviderKind?
    public var serverName: String?
    public var accountName: String?
    public var locality: SourceLocality?
    /// Share cards must retain external links in the inventory or an empty list can make a link
    /// look like a playable server default.
    public var versions: [MediaVersion]
    public var edition: String?

    public var selectableVersions: [MediaVersion] {
        versions.map { $0.qualified(accountID: accountID, itemID: itemID, edition: edition) }
    }

    public var resumePosition: TimeInterval?
    public var playedPercentage: Double?
    public var unwatchedEpisodeCount: Int?
    public var isPlayed: Bool
    public var hasBeenPlayed: Bool
    public var isFavorite: Bool
    public var lastPlayedAt: Date?

    public init(
        accountID: String,
        itemID: String,
        libraryID: String? = nil,
        kind: MediaItemKind? = nil,
        providerKind: ProviderKind? = nil,
        serverName: String? = nil,
        accountName: String? = nil,
        locality: SourceLocality? = nil,
        versions: [MediaVersion] = [],
        edition: String? = nil,
        resumePosition: TimeInterval? = nil,
        playedPercentage: Double? = nil,
        unwatchedEpisodeCount: Int? = nil,
        isPlayed: Bool = false,
        hasBeenPlayed: Bool? = nil,
        isFavorite: Bool = false,
        lastPlayedAt: Date? = nil
    ) {
        self.accountID = accountID
        self.itemID = itemID
        self.libraryID = libraryID
        self.kind = kind
        self.providerKind = providerKind
        self.serverName = serverName
        self.accountName = accountName
        self.locality = locality
        self.versions = versions
        self.edition = edition
        self.resumePosition = resumePosition
        self.playedPercentage = playedPercentage
        self.unwatchedEpisodeCount = unwatchedEpisodeCount
        self.isPlayed = isPlayed
        self.hasBeenPlayed = hasBeenPlayed ?? isPlayed
        self.isFavorite = isFavorite
        self.lastPlayedAt = lastPlayedAt
    }

    private enum CodingKeys: String, CodingKey {
        case accountID, itemID, libraryID, kind, providerKind, serverName, accountName
        case locality, versions, edition, resumePosition, playedPercentage, isPlayed
        case hasBeenPlayed, isFavorite, lastPlayedAt, unwatchedEpisodeCount
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        accountID = try container.decode(String.self, forKey: .accountID)
        itemID = try container.decode(String.self, forKey: .itemID)
        libraryID = try container.decodeIfPresent(String.self, forKey: .libraryID)
        kind = try container.decodeIfPresent(MediaItemKind.self, forKey: .kind)
        providerKind = try container.decodeIfPresent(ProviderKind.self, forKey: .providerKind)
        serverName = try container.decodeIfPresent(String.self, forKey: .serverName)
        accountName = try container.decodeIfPresent(String.self, forKey: .accountName)
        locality = try container.decodeIfPresent(SourceLocality.self, forKey: .locality)
        versions = try container.decodeIfPresent([MediaVersion].self, forKey: .versions) ?? []
        edition = try container.decodeIfPresent(String.self, forKey: .edition)
        resumePosition = try container.decodeIfPresent(TimeInterval.self, forKey: .resumePosition)
        playedPercentage = try container.decodeIfPresent(Double.self, forKey: .playedPercentage)
        unwatchedEpisodeCount = try container.decodeIfPresent(Int.self, forKey: .unwatchedEpisodeCount)
        isPlayed = try container.decodeIfPresent(Bool.self, forKey: .isPlayed) ?? false
        hasBeenPlayed = try container.decodeIfPresent(Bool.self, forKey: .hasBeenPlayed) ?? isPlayed
        isFavorite = try container.decodeIfPresent(Bool.self, forKey: .isFavorite) ?? false
        lastPlayedAt = try container.decodeIfPresent(Date.self, forKey: .lastPlayedAt)
    }

    public var id: String { "\(accountID):\(itemID)" }

    public var displayName: String {
        if let serverName, !serverName.trimmingCharacters(in: .whitespaces).isEmpty {
            return serverName
        }
        if let accountName, !accountName.trimmingCharacters(in: .whitespaces).isEmpty {
            if let providerKind {
                return "\(providerKind.displayName) · \(accountName)"
            }
            return accountName
        }
        return providerKind?.displayName ?? "Server"
    }

    public func isKindCompatible(with itemKind: MediaItemKind, selfIDs: Set<String>) -> Bool {
        if selfIDs.contains(id) { return true }
        if let kind { return kind == itemKind }
        return false
    }

    public static func retainingKindCompatible(
        _ refs: [MediaSourceRef],
        itemKind: MediaItemKind,
        selfIDs: Set<String>
    ) -> [MediaSourceRef] {
        refs.filter { $0.isKindCompatible(with: itemKind, selfIDs: selfIDs) }
    }
}
