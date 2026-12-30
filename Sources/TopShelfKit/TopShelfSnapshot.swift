import Foundation

public struct TopShelfSnapshot: Codable, Equatable, Sendable {
    public enum MediaOption: String, Codable, Equatable, Sendable {
        case hd, ultraHD, hdr, dolbyVision, dolbyAtmos, closedCaptions, sdh
    }

    public struct NamedAttribute: Codable, Equatable, Sendable {
        public var name: String  // l10n:content — localized by the app before crossing the process boundary
        public var values: [String]

        public init(name: String, values: [String]) {  // l10n:content — already-resolved label
            self.name = name
            self.values = values
        }
    }

    public var generatedAt: Date
    public var usesFullScreen: Bool
    /// A legacy snapshot without an authorization ID is never eligible for display by the
    /// extension.
    public internal(set) var authorizationID: UUID?
    public internal(set) var displayOwner: Data?

    public var sections: [Section]

    public struct Section: Codable, Equatable, Identifiable, Sendable {
        public var id: String
        public var title: String  // l10n:content — already-resolved section title text; must cross the App Group process boundary as plain text (see TopShelfPublisher.resolved)
        public var items: [Item]

        public init(id: String, title: String, items: [Item]) {  // l10n:content — see `title` above
            self.id = id
            self.title = title
            self.items = items
        }
    }

    public struct Item: Codable, Equatable, Identifiable, Sendable {
        /// Plex rating keys are unique only within a server, so scope shelf identifiers and
        /// deep links by account.
        public var id: String
        public var accountID: String?
        public var title: String  // l10n:content — server-supplied media title
        public var subtitle: String?  // l10n:content — server-supplied media subtitle (e.g. episode label)
        public var imageURL: URL?
        public var playbackProgress: Double?
        public var summary: String?  // l10n:content — spoiler-filtered server synopsis
        public var genre: String?  // l10n:content — server-supplied genre
        public var duration: TimeInterval?
        public var releaseDate: Date?
        public var mediaOptions: [MediaOption]?
        public var namedAttributes: [NamedAttribute]?

        public var shelfIdentifier: String {
            guard let accountID, !accountID.isEmpty else { return id }
            return "\(accountID):\(id)"
        }

        public init(
            id: String,
            accountID: String? = nil,
            title: String,  // l10n:content — server-supplied media title
            subtitle: String? = nil,  // l10n:content — server-supplied media subtitle
            imageURL: URL? = nil,
            playbackProgress: Double? = nil,
            summary: String? = nil,  // l10n:content — spoiler-filtered server synopsis
            genre: String? = nil,  // l10n:content — server-supplied genre
            duration: TimeInterval? = nil,
            releaseDate: Date? = nil,
            mediaOptions: [MediaOption]? = nil,
            namedAttributes: [NamedAttribute]? = nil
        ) {
            self.id = id
            self.accountID = accountID
            self.title = title
            self.subtitle = subtitle
            self.imageURL = imageURL
            self.playbackProgress = playbackProgress
            self.summary = summary
            self.genre = genre
            self.duration = duration
            self.releaseDate = releaseDate
            self.mediaOptions = mediaOptions
            self.namedAttributes = namedAttributes
        }
    }

    public init(generatedAt: Date = Date(), usesFullScreen: Bool = false, sections: [Section]) {
        self.generatedAt = generatedAt
        self.usesFullScreen = usesFullScreen
        self.sections = sections
    }

    private enum CodingKeys: String, CodingKey {
        case generatedAt, usesFullScreen, authorizationID, displayOwner, sections
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        generatedAt = try values.decode(Date.self, forKey: .generatedAt)
        usesFullScreen = try values.decodeIfPresent(Bool.self, forKey: .usesFullScreen) ?? false
        authorizationID = try values.decodeIfPresent(UUID.self, forKey: .authorizationID)
        displayOwner = try values.decodeIfPresent(Data.self, forKey: .displayOwner)
        sections = try values.decode([Section].self, forKey: .sections)
    }
}
