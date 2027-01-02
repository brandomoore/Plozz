import CoreModels
import Foundation

// MARK: - Plex API DTOs

/// Plex Media Server sends numeric IDs, but Discover can send nonnumeric strings that cannot
/// resolve on a local server.
@propertyWrapper
struct LenientInt: Decodable {
    var wrappedValue: Int?
    init(wrappedValue: Int?) { self.wrappedValue = wrappedValue }
    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let i = try? c.decode(Int.self) {
            wrappedValue = i
        } else if let s = try? c.decode(String.self) {
            wrappedValue = Int(s)
        } else {
            wrappedValue = nil
        }
    }
}

extension KeyedDecodingContainer {
    // Synthesized decoding calls `decode` for the wrapper even when the wrapped value is
    // optional, so a missing key otherwise throws.
    func decode(_ type: LenientInt.Type, forKey key: Key) throws -> LenientInt {
        (try? decodeIfPresent(LenientInt.self, forKey: key)) ?? LenientInt(wrappedValue: nil)
    }
}

// MARK: Server: MediaContainer envelopes

struct PlexMediaContainerResponse: Decodable {
    let MediaContainer: PlexMediaContainer
}

struct PlexWatchlistUserStateResponse: Decodable {
    struct Container: Decodable {
        let UserState: [State]
    }
    struct State: Decodable {
        let ratingKey: String
        @LenientInt var watchlistedAt: Int?
    }
    let MediaContainer: Container
}

struct PlexMediaContainer: Decodable {
    let size: Int?
    let totalSize: Int?
    let offset: Int?
    @LenientInt var librarySectionID: Int?
    let Metadata: [PlexMetadata]?
    let Directory: [PlexDirectory]?
    let Hub: [PlexHub]?
}

struct PlexHub: Decodable {
    let key: String?
    let hubIdentifier: String?
    let context: String?
    let title: String?  // l10n:content — server-supplied hub display title
    let type: String?
    let more: Bool?
    let size: Int?
    let totalSize: Int?
    let offset: Int?
    /// Plex search can put actual shows under `Directory`, not just genre folders.
    let Metadata: [PlexMetadata]?
    let Directory: [PlexHubDirectory]?
}

struct PlexHubDirectory: Decodable {
    let show: PlexMetadata?
    let music: PlexMetadata?
    let personTag: PlexRole?
    private enum CodingKeys: String, CodingKey { case type }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        let type = try fields.decodeIfPresent(String.self, forKey: .type)
        personTag = type == "tag" ? try PlexRole(from: decoder) : nil
        switch type {
        case "artist", "album", "track", "playlist": music = try? PlexMetadata(from: decoder)
        default: music = nil
        }
        if type == "show" {
            show = try? PlexMetadata(from: decoder)
        } else {
            show = nil
        }
    }
}

struct PlexDirectory: Decodable {
    let key: String?
    let title: String?  // l10n:content — server-supplied library section title
    let type: String?          // "movie", "show", "artist", "photo"
    let agent: String?
    let scanner: String?
    let thumb: String?
    let art: String?
    let composite: String?
    let size: Int?
    let titleSort: String?

    static func isPersonalAgent(_ identifier: String) -> Bool {
        identifier == "com.plexapp.agents.none" || identifier == "tv.plex.agents.none"
    }

    var usesPersonalVideoAgent: Bool {
        guard type == "movie" else { return false }
        if let agent, !agent.isEmpty {
            return Self.isPersonalAgent(agent)
        }
        return scanner == "Plex Video Files" || scanner == "Plex Video Files Scanner"
    }
}

struct PlexMetadata: Decodable {
    let ratingKey: String?
    let key: String?
    let librarySectionID: Int?
    let guid: String?
    let type: String?          // "movie", "show", "season", "episode", "clip"
    let subtype: String?
    @LenientInt var extraType: Int?
    let primaryExtraKey: String?
    let title: String?  // l10n:content — server-supplied media item title
    let originalTitle: String?
    let parentTitle: String?
    let grandparentTitle: String?
    let parentRatingKey: String?
    let parentKey: String?
    let grandparentRatingKey: String?
    let summary: String?
    let tagline: String?
    let index: Int?            // episode number (or season index)
    let parentIndex: Int?      // season number for an episode
    let year: Int?
    let originallyAvailableAt: String?
    let addedAt: Int?
    @LenientInt var watchlistedAt: Int?
    let titleSort: String?
    let duration: Int?         // milliseconds
    let viewOffset: Int?       // milliseconds resumed-to
    let viewCount: Int?
    var viewedLeafCount: Int?
    let lastViewedAt: Int?
    let editionTitle: String?
    let thumb: String?
    let art: String?
    let theme: String?
    let grandparentThumb: String?
    let parentThumb: String?
    var leafCount: Int?
    let childCount: Int?
    let composite: String?
    let playlistType: String?
    let parentYear: Int?
    let contentRating: String?
    let CommonSenseMedia: [PlexCommonSenseMedia]?
    let rating: Double?
    let ratingImage: String?
    let audienceRating: Double?
    let userRating: Double?
    let audienceRatingImage: String?
    let Rating: [PlexRating]?
    let Guid: [PlexGuid]?
    let Genre: [PlexTag]?
    let Tag: [PlexTag]?
    let Role: [PlexRole]?
    let Director: [PlexRole]?
    let Writer: [PlexRole]?
    let studio: String?
    let Media: [PlexMedia]?
    let Image: [PlexImage]?
    /// Plex only returns markers with `includeMarkers=1`; offsets are milliseconds from the
    /// start of the item.
    let Marker: [PlexMarker]?
    let Chapter: [PlexChapter]?
    let Preferences: PlexItemPreferences?

    var isServerClip: Bool {
        guard type == "clip" || type == "video", ratingKey?.isEmpty == false else { return false }
        let guid = guid?.lowercased() ?? ""
        guard !guid.hasPrefix("iva://"), !guid.hasPrefix("provider://") else { return false }
        return Media?.contains(where: { media in
            media.Part?.contains(where: { $0.key?.lowercased().hasPrefix("/services/iva/") == true }) == true
        }) != true
    }
}

struct PlexChapter: Decodable {
    let tag: String?
    let startTimeOffset: Int64?
    let thumb: String?
}

struct PlexItemPreferences: Decodable {
    struct Entry: Decodable {
        let id: String
        let episodeOrdering: String?

        private enum CodingKeys: String, CodingKey { case id, value }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            id = try values.decode(String.self, forKey: .id)
            episodeOrdering = id == "episodeOrdering"
                ? try values.decodeIfPresent(String.self, forKey: .value) : nil
        }
    }

    let Setting: [Entry]?
}

struct PlexImage: Decodable {
    let alt: String?
    let type: String?
    let url: String?

    private enum CodingKeys: String, CodingKey { case alt, type, url }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        alt = c.flexibleString(.alt)
        type = c.flexibleString(.type)
        url = c.flexibleString(.url)
    }
}

struct PlexGuid: Decodable {
    let id: String?
}

struct PlexRating: Decodable {
    let image: String?
    let value: Double?
    let type: String?

    private enum CodingKeys: String, CodingKey { case image, value, type }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        image = c.flexibleString(.image)
        value = c.flexibleDouble(.value)
        type = c.flexibleString(.type)
    }
}

struct PlexTag: Decodable {
    let tag: String?
}

struct PlexRole: Decodable {
    let id: Int?
    let tag: String?
    let role: String?
    let thumb: String?
    /// Discover resolves people by `tagKey`, not `id`, which identifies a tag only within one
    /// library section.
    let tagKey: String?

    private enum CodingKeys: String, CodingKey {
        case id, tag, role, thumb, tagKey
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tagKey = try? c.decodeIfPresent(String.self, forKey: .tagKey)
        id = c.flexibleInt(.id)
        tag = c.flexibleString(.tag)
        role = c.flexibleString(.role)
        thumb = c.flexibleString(.thumb)
    }
}

struct PlexMedia: Decodable {
    @LenientInt var id: Int?
    let duration: Int?
    /// Plex reports both media and stream bitrates in kilobits per second.
    let bitrate: Int?
    let container: String?
    let videoCodec: String?
    let audioCodec: String?
    let videoResolution: String?
    let aspectRatio: VideoRatio?
    let width: Int?
    let height: Int?
    let audioChannels: Int?
    let videoProfile: String?
    let audioProfile: String?
    let videoStreamDisplayTitle: String?
    let Part: [PlexPart]?

    var isUnavailable: Bool {
        Part?.contains { $0.exists == false || $0.accessible == false } == true
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.flexibleInt(.id)
        duration = c.flexibleInt(.duration)
        bitrate = c.flexibleInt(.bitrate)
        container = c.flexibleString(.container)
        videoCodec = c.flexibleString(.videoCodec)
        audioCodec = c.flexibleString(.audioCodec)
        videoResolution = c.flexibleString(.videoResolution)
        aspectRatio = try c.decodeIfPresent(VideoRatio.self, forKey: .aspectRatio)
        width = c.flexibleInt(.width)
        height = c.flexibleInt(.height)
        audioChannels = c.flexibleInt(.audioChannels)
        videoProfile = c.flexibleString(.videoProfile)
        audioProfile = c.flexibleString(.audioProfile)
        videoStreamDisplayTitle = c.flexibleString(.videoStreamDisplayTitle)
        Part = try c.decodeIfPresent([PlexPart].self, forKey: .Part)
    }

    private enum CodingKeys: String, CodingKey {
        case id, duration, bitrate, container, videoCodec, audioCodec, videoResolution
        case width, height, aspectRatio, audioChannels, videoProfile, audioProfile, videoStreamDisplayTitle, Part
    }
}

struct PlexMarker: Decodable {
    let type: String?
    let startTimeOffset: Int?
    let endTimeOffset: Int?

    private enum CodingKeys: String, CodingKey {
        case type, startTimeOffset, endTimeOffset
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        type = c.flexibleString(.type)
        startTimeOffset = c.flexibleInt(.startTimeOffset)
        endTimeOffset = c.flexibleInt(.endTimeOffset)
    }
}

struct PlexPart: Decodable {
    @LenientInt var id: Int?
    let key: String?           // e.g. "/library/parts/123/16000/file.mkv"
    let accessible: Bool?
    let exists: Bool?
    let file: String?
    let size: Int64?
    let duration: Int?
    let container: String?
    let indexes: String?
    let Stream: [PlexStream]?

    private enum CodingKeys: String, CodingKey {
        case id, key, accessible, exists, file, size, duration, container, indexes, Stream
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        _id = try c.decode(LenientInt.self, forKey: .id)
        key = try c.decodeIfPresent(String.self, forKey: .key)
        accessible = c.flexibleBool(.accessible)
        exists = c.flexibleBool(.exists)
        file = try c.decodeIfPresent(String.self, forKey: .file)
        size = try c.decodeIfPresent(Int64.self, forKey: .size)
        duration = try c.decodeIfPresent(Int.self, forKey: .duration)
        container = try c.decodeIfPresent(String.self, forKey: .container)
        indexes = try c.decodeIfPresent(String.self, forKey: .indexes)
        Stream = try c.decodeIfPresent([PlexStream].self, forKey: .Stream)
    }
}

struct PlexStream: Decodable {
    @LenientInt var id: Int?
    let streamType: Int?       // 1 video, 2 audio, 3 subtitle
    let index: Int?
    let codec: String?
    let profile: String?
    let language: String?
    let languageTag: String?
    let languageCode: String?
    let displayTitle: String?
    let extendedDisplayTitle: String?
    let title: String? // l10n:content — container track title
    let hearingImpaired: Bool?
    let visualImpaired: Bool?
    let selected: Bool?
    let `default`: Bool?
    let forced: Bool?
    let key: String?
    let width: Int?
    let height: Int?
    let pixelAspectRatio: VideoRatio?
    let frameRate: Double?
    let bitDepth: Int?
    let scanType: String?
    let colorTrc: String?
    let DOVIPresent: Bool?
    let DOVIProfile: Int?
    let DOVILevel: Int?
    let DOVIBLPresent: Bool?
    let DOVIBLCompatID: Int?
    let channels: Int?
    let samplingRate: Int?
    let audioChannelLayout: String?
    let bitrate: Int?

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.flexibleInt(.id)
        streamType = c.flexibleInt(.streamType)
        index = c.flexibleInt(.index)
        codec = c.flexibleString(.codec)
        profile = c.flexibleString(.profile)
        language = c.flexibleString(.language)
        languageTag = c.flexibleString(.languageTag)
        languageCode = c.flexibleString(.languageCode)
        displayTitle = c.flexibleString(.displayTitle)
        extendedDisplayTitle = c.flexibleString(.extendedDisplayTitle)
        title = c.flexibleString(.title)
        hearingImpaired = c.flexibleBool(.hearingImpaired)
        visualImpaired = c.flexibleBool(.visualImpaired)
        selected = c.flexibleBool(.selected)
        `default` = c.flexibleBool(.default)
        forced = c.flexibleBool(.forced)
        key = c.flexibleString(.key)
        width = c.flexibleInt(.width)
        height = c.flexibleInt(.height)
        frameRate = c.flexibleDouble(.frameRate)
        pixelAspectRatio = try c.decodeIfPresent(VideoRatio.self, forKey: .pixelAspectRatio)
        bitDepth = c.flexibleInt(.bitDepth)
        scanType = c.flexibleString(.scanType)
        colorTrc = c.flexibleString(.colorTrc)
        DOVIPresent = c.flexibleBool(.DOVIPresent)
        DOVIProfile = c.flexibleInt(.DOVIProfile)
        DOVILevel = c.flexibleInt(.DOVILevel)
        DOVIBLPresent = c.flexibleBool(.DOVIBLPresent)
        DOVIBLCompatID = c.flexibleInt(.DOVIBLCompatID)
        channels = c.flexibleInt(.channels)
        samplingRate = c.flexibleInt(.samplingRate)
        audioChannelLayout = c.flexibleString(.audioChannelLayout)
        bitrate = c.flexibleInt(.bitrate)
    }

    private enum CodingKeys: String, CodingKey {
        case id, streamType, index, codec, profile, language, languageTag, languageCode
        case displayTitle, extendedDisplayTitle, selected, `default`, forced, key
        case title, hearingImpaired, visualImpaired
        case width, height, pixelAspectRatio, frameRate, bitDepth, scanType, colorTrc
        case DOVIPresent, DOVIProfile, DOVILevel, DOVIBLPresent, DOVIBLCompatID
        case channels, samplingRate, audioChannelLayout, bitrate
    }
}

// MARK: - On-demand subtitle search

struct PlexSubtitleSearchResponse: Decodable {
    let MediaContainer: Container

    struct Container: Decodable {
        let Stream: [PlexSubtitleSearchStream]?
    }
}

struct PlexSubtitleSearchStream: Decodable {
    let key: String?
    let title: String?  // l10n:content — provider-supplied subtitle release title
    let language: String?
    let languageCode: String?
    let format: String?
    let providerTitle: String?
    let score: Int?
    let forced: Bool?
    let hearingImpaired: Bool?

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        key = c.flexibleString(.key)
        title = c.flexibleString(.title)
        language = c.flexibleString(.language)
        languageCode = c.flexibleString(.languageCode)
        format = c.flexibleString(.format)
        providerTitle = c.flexibleString(.providerTitle)
        score = c.flexibleInt(.score)
        forced = c.flexibleBool(.forced)
        hearingImpaired = c.flexibleBool(.hearingImpaired)
    }

    private enum CodingKeys: String, CodingKey {
        case key, title, language, languageCode, format, providerTitle, score, forced, hearingImpaired
    }
}

// MARK: Plex.tv: PIN flow

struct PlexPinDTO: Decodable {
    let id: Int
    let code: String
    let authToken: String?
}

// MARK: Plex.tv: account user

struct PlexUserDTO: Decodable {
    let id: Int?
    let uuid: String?
    let username: String?
    let title: String?  // l10n:content — server-supplied Plex account display name
    let email: String?
    let thumb: String?
}

// MARK: Plex.tv: Home users

struct PlexHomeUsersDTO: Decodable {
    let users: [PlexHomeUserDTO]
}

/// `protected` refers to the Plex Home PIN, not the account password.
struct PlexHomeUserDTO: Decodable {
    let id: Int?
    let uuid: String?
    let title: String?  // l10n:content — server-supplied Plex Home user display name
    let username: String?
    let admin: Bool?
    let restricted: Bool?
    let protected: Bool?
    let thumb: String?
}

struct PlexHomeSwitchDTO: Decodable {
    let authToken: String?
    let authenticationToken: String?
}

// MARK: Plex.tv: resources (servers)

struct PlexResourceDTO: Decodable {
    let name: String?
    let product: String?
    let clientIdentifier: String?
    let provides: String?
    let accessToken: String?
    let owned: Bool?
    let connections: [PlexConnectionDTO]?
}

struct PlexConnectionDTO: Decodable {
    let `protocol`: String?
    let address: String?
    let port: Int?
    let uri: String?
    let local: Bool?
    let relay: Bool?
    let IPv6: Bool?
}

// MARK: - Lenient scalar decoding

// Plex can encode the same stream attribute as a number, string or Boolean. A type mismatch can
// discard the entire metadata item.
extension KeyedDecodingContainer {
    func flexibleBool(_ key: Key) -> Bool? {
        guard contains(key) else { return nil }
        if let value = try? decode(Bool.self, forKey: key) { return value }
        if let value = try? decode(Int.self, forKey: key) { return value != 0 }
        if let value = try? decode(String.self, forKey: key) {
            switch value.lowercased() {
            case "1", "true", "yes": return true
            case "0", "false", "no": return false
            default: return nil
            }
        }
        return nil
    }

    func flexibleInt(_ key: Key) -> Int? {
        guard contains(key) else { return nil }
        if let value = try? decode(Int.self, forKey: key) { return value }
        if let value = try? decode(String.self, forKey: key) { return Int(value) }
        if let value = try? decode(Double.self, forKey: key) { return Int(value) }
        return nil
    }

    func flexibleDouble(_ key: Key) -> Double? {
        guard contains(key) else { return nil }
        if let value = try? decode(Double.self, forKey: key) { return value }
        if let value = try? decode(String.self, forKey: key) { return Double(value) }
        return nil
    }

    func flexibleString(_ key: Key) -> String? {
        guard contains(key) else { return nil }
        if let value = try? decode(String.self, forKey: key) { return value }
        if let value = try? decode(Int.self, forKey: key) { return String(value) }
        if let value = try? decode(Double.self, forKey: key) { return String(value) }
        return nil
    }
}

// MARK: - Time helpers

enum PlexTime {
    static func seconds(fromMilliseconds ms: Int?) -> TimeInterval? {
        guard let ms else { return nil }
        return TimeInterval(ms) / 1000.0
    }

    static func milliseconds(fromSeconds seconds: TimeInterval) -> Int {
        Int((seconds * 1000.0).rounded())
    }
}


struct PlexPersonRecord: Decodable {
    let tag: String?
    let title: String?  // l10n:content — the person's name, as Plex records it
    let summary: String?  // l10n:content — biography text from Plex
    let thumb: String?
    let bornAt: String?
    let birthPlace: String?

    var displayName: String? {
        [title, tag].compactMap { $0 }.first { !$0.isEmpty }
    }

    var birthYear: String? {
        guard let bornAt, bornAt.count >= 4 else { return nil }
        let year = String(bornAt.prefix(4))
        return Int(year) == nil ? nil : year
    }
}

struct PlexPersonResponse: Decodable {
    struct Container: Decodable {
        let Directory: [PlexPersonRecord]?
        let Metadata: [PlexPersonRecord]?
        let Tag: [PlexPersonRecord]?

        var firstPerson: PlexPersonRecord? {
            Metadata?.first ?? Directory?.first ?? Tag?.first
        }
    }
    let MediaContainer: Container
}
