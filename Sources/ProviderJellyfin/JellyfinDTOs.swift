import CoreModels
import Foundation

// MARK: - Jellyfin API DTOs

struct PublicSystemInfo: Decodable {
    let Id: String?
    let ServerName: String?
    let Version: String?
    let ProductName: String?
}

// MARK: Media segments

struct MediaSegmentsResponse: Decodable {
    let Items: [MediaSegmentDto]?
}

struct MediaSegmentDto: Decodable {
    let Id: String?
    let segmentType: String?
    let StartTicks: Int64?
    let EndTicks: Int64?

    private enum CodingKeys: String, CodingKey {
        case Id
        case segmentType = "Type"
        case StartTicks
        case EndTicks
    }
}

struct QuickConnectResultDTO: Decodable {
    let Authenticated: Bool
    let Secret: String
    let Code: String
}

struct AuthenticationResultDTO: Decodable {
    let AccessToken: String
    let ServerId: String?
    let User: UserDTO
}

struct UserDTO: Decodable {
    let Id: String
    let Name: String
}

struct AuthenticateWithQuickConnectBody: Encodable {
    let Secret: String
}

struct AuthenticateByNameBody: Encodable {
    let Username: String
    let Pw: String
}

struct ItemsResponse: Decodable {
    let Items: [BaseItemDto]
    let TotalRecordCount: Int?
}

struct MovieRecommendationsResponse: Decodable {
    let recommendations: [MovieRecommendationDto]

    private struct EnvelopeKey: CodingKey {
        let stringValue: String
        var intValue: Int? { nil }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { return nil }

        static let items = EnvelopeKey(stringValue: "Items")!
        static let total = EnvelopeKey(stringValue: "TotalRecordCount")!
        static let start = EnvelopeKey(stringValue: "StartIndex")!
    }

    init(from decoder: Decoder) throws {
        if (try? decoder.unkeyedContainer()) != nil {
            recommendations = try [MovieRecommendationDto](from: decoder)
            return
        }
        // Accept only the bridge's exact empty result envelope. Populated item queries have
        // no known recommendation-category mapping.
        let values = try decoder.container(keyedBy: EnvelopeKey.self)
        guard Set(values.allKeys.map(\.stringValue)) == ["Items", "TotalRecordCount", "StartIndex"] else {
            throw DecodingError.dataCorrupted(.init(
                codingPath: decoder.codingPath, debugDescription: "Unrecognized movie recommendation envelope."
            ))
        }
        let items = try values.nestedUnkeyedContainer(forKey: .items)
        let total = try values.decode(Int.self, forKey: .total)
        let start = try values.decode(Int.self, forKey: .start)
        guard items.isAtEnd, total == 0, start == 0 else {
            throw DecodingError.dataCorrupted(.init(
                codingPath: decoder.codingPath, debugDescription: "Expected a complete empty movie recommendation result."
            ))
        }
        recommendations = []
    }
}

struct MovieRecommendationDto: Decodable {
    let Items: [BaseItemDto]?
    let RecommendationType: String
    let BaselineItemName: String?
    let CategoryId: String?

    private enum CodingKeys: String, CodingKey {
        case Items, RecommendationType, BaselineItemName, CategoryId
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        Items = try values.decodeIfPresent([BaseItemDto].self, forKey: .Items)
        RecommendationType = try values.decode(String.self, forKey: .RecommendationType)
        BaselineItemName = try values.decodeIfPresent(String.self, forKey: .BaselineItemName)
        do {
            CategoryId = try values.decodeIfPresent(String.self, forKey: .CategoryId)
        } catch DecodingError.typeMismatch {
            // Preserve exact row identity across Emby's Int64 category IDs and
            // Jellyfin's strings.
            CategoryId = String(try values.decode(Int64.self, forKey: .CategoryId))
        }
    }
}

struct ThemeMediaResponse: Decodable {
    let ThemeSongsResult: ItemsResponse?
}

struct UserViewsResponse: Decodable {
    let Items: [BaseItemDto]
}

struct ChapterInfoDto: Decodable {
    let StartPositionTicks: Int64?
    let MarkerType: String?
    let Name: String?
    let ImageTag: String?
}

struct BaseItemDto: Decodable {
    struct RemuxMetadata: Decodable {
        let HasVerifiedSource: Bool?
        let StremioId: String?
    }
    let Remux: RemuxMetadata?
    var catalogReleaseDay: Date? {
        guard let day = MediaItem.calendarDayReleaseDate(from: PremiereDate) else { return nil }
        return SeasonEpisodeAvailability.localReleaseDay(day)
    }

    var isUnavailableCatalogEpisode: Bool {
        guard Type == "Episode" else { return false }
        if IsPlaceHolder == true || PlayAccess == "None" { return true }
        guard let Remux else { return false }
        return Remux.HasVerifiedSource != true && (catalogReleaseDay.map { $0 > Date() } ?? false)
    }
    let Id: String
    let Name: String?
    let OriginalTitle: String?
    let Status: String?
    let `Type`: String?
    let ExtraType: String?
    let LocationType: String?
    let MediaType: String?
    let PlayAccess: String?
    let IsPlaceHolder: Bool?
    let IsFolder: Bool?
    let SupportsResume: Bool?
    let CollectionType: String?
    let Overview: String?
    let SeriesName: String?
    let SeasonName: String?
    let SeriesId: String?
    let SeasonId: String?
    let ParentId: String?
    let IndexNumber: Int?
    let IndexNumberEnd: Int?
    let ParentIndexNumber: Int?
    let DisplayOrder: String?
    let ProductionYear: Int?
    /// Original release or first-air timestamp in ISO 8601, not the library creation date.
    let PremiereDate: String?
    let DateCreated: String?
    let SortName: String?
    let RunTimeTicks: Int64?
    let OfficialRating: String?
    let CommunityRating: Double?
    let CriticRating: Double?
    let ProviderIds: [String: String]?
    /// Request People explicitly. For voice cast, Actor entries carry the character in Role.
    let People: [BaseItemPersonDto]?
    let Studios: [NamedReferenceDto]?
    /// Emby can return named references instead of or alongside flat tags.
    let Tags: [String]?
    let TagItems: [NamedReferenceDto]?

    var tagNames: [String] {
        guard let TagItems, !TagItems.isEmpty else { return Tags ?? [] }
        var seen = Set<String>()
        return ((Tags ?? []) + TagItems.compactMap(\.Name)).compactMap { value in
            let name = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, seen.insert(name.lowercased()).inserted else { return nil }
            return name
        }
    }

    let Taglines: [String]?
    let UserData: UserItemDataDto?
    let MediaSources: [MediaSourceInfo]?
    let MediaStreams: [MediaStreamDto]?
    let Width: Int?
    let Height: Int?
    let Container: String?
    let SourceType: String?
    let VideoType: String?
    let MediaSourceCount: Int?
    let Path: String?
    let Etag: String?

    var isIndexedSingleVideoFile: Bool {
        guard ["Movie", "Episode", "Video"].contains(`Type` ?? ""),
              LocationType == "FileSystem", VideoType == "VideoFile",
              SourceType == nil || SourceType == "Library", (MediaSourceCount ?? 1) == 1,
              (Width ?? 0) > 0, (Height ?? 0) > 0, Container?.isEmpty == false,
              let path = Path, !path.contains("://"),
              path.hasPrefix("/") || path.hasPrefix("\\\\") || path.dropFirst().hasPrefix(":\\")
        else { return false }
        return ["mkv", "mp4", "m4v", "mov", "avi", "webm", "ts", "m2ts", "mts",
                "wmv", "mpg", "mpeg", "flv", "ogv", "3gp"].contains((path as NSString).pathExtension.lowercased())
    }
    let ImageTags: [String: String]?
    let PrimaryImageAspectRatio: Double?
    let BackdropImageTags: [String]?
    let SeriesPrimaryImageTag: String?
    let ParentBackdropItemId: String?
    let ParentBackdropImageTags: [String]?
    let ParentLogoItemId: String?
    let ParentLogoImageTag: String?
    /// Emby includes intro and credit markers among chapters.
    let Chapters: [ChapterInfoDto]?
    /// Trickplay is keyed first by media source ID, then thumbnail width. Request it explicitly
    /// when generated previews are needed.
    let Trickplay: [String: [String: TrickplayInfoDto]]?

    // MARK: Music fields (additive, all optional)
    let Album: String?
    let AlbumId: String?
    let AlbumArtist: String?
    let AlbumArtists: [NameGuidPairDto]?
    let Artists: [String]?
    let ArtistItems: [NameGuidPairDto]?
    let Genres: [String]?
    let ChildCount: Int?
    let RecursiveItemCount: Int?
    /// Request RemoteTrailers for online links resolved using the server's metadata provider.
    let RemoteTrailers: [MediaUrlDto]?
    let LocalTrailerCount: Int?
    var canSkipLocalTrailers: Bool { Remux == nil && LocalTrailerCount == 0 }
    let SpecialFeatureCount: Int?
}

struct MediaUrlDto: Decodable {
    let Url: String?
    let Name: String?
}

struct NameGuidPairDto: Decodable {
    let Name: String?
    let Id: String?
}

/// Emby can return a studio ID as a string in listings and an integer on titles. Never pass IDs
/// through Double.
struct NamedReferenceDto: Decodable {
    let Name: String?
    let Id: String?
    let `Type`: String?

    private enum CodingKeys: String, CodingKey { case Name, Id, `Type` }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        Name = try fields.decodeIfPresent(String.self, forKey: .Name)
        self.Type = try? fields.decode(String.self, forKey: .Type)
        Id = (try? fields.decode(String.self, forKey: .Id))
            ?? (try? fields.decode(Int64.self, forKey: .Id)).map(String.init)
    }
}

struct JellyfinStudioPage<Row: Decodable>: Decodable {
    let Items: [Row]
    let TotalRecordCount: Int?
    let StartIndex: Int?
}

/// Type identifies the credit category; Role is the character for actors. PrimaryImageTag indicates
/// a headshot is available.
struct BaseItemPersonDto: Decodable {
    let Id: String?
    let Name: String?
    let Role: String?
    let `Type`: String?
    let PrimaryImageTag: String?
}

struct UserItemDataDto: Decodable {
    let PlaybackPositionTicks: Int64?
    let PlayCount: Int?
    let PlayedPercentage: Double?
    let Played: Bool?
    /// Container progress uses the unplayed child count. PlayedPercentage alone cannot
    /// distinguish a partly watched season from an untouched one.
    let UnplayedItemCount: Int?
    let IsFavorite: Bool?
    let LastPlayedDate: String?
}

/// Each tile contains TileWidth × TileHeight thumbnails of Width × Height pixels. Interval is
/// milliseconds per thumbnail.
struct TrickplayInfoDto: Decodable {
    let Width: Int?
    let Height: Int?
    let TileWidth: Int?
    let TileHeight: Int?
    let ThumbnailCount: Int?
    let Interval: Int?
    let Bandwidth: Int?
}

struct PlaybackInfoResponse: Decodable {
    let MediaSources: [MediaSourceInfo]
    let PlaySessionId: String?
    let ErrorCode: String?

    private enum CodingKeys: String, CodingKey { case MediaSources, PlaySessionId, ErrorCode }
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        ErrorCode = try container.decodeIfPresent(String.self, forKey: .ErrorCode)
        PlaySessionId = try container.decodeIfPresent(String.self, forKey: .PlaySessionId)
        if ErrorCode != nil {
            MediaSources = try container.decodeIfPresent([MediaSourceInfo].self, forKey: .MediaSources) ?? []
        } else {
            MediaSources = try container.decode([MediaSourceInfo].self, forKey: .MediaSources)
        }
    }
}

struct MediaSourceInfo: Decodable {
    let Id: String?
    let ETag: String?
    var TranscodingUrl: String?
    let TranscodingSubProtocol: String?
    let SupportsDirectPlay: Bool?
    let SupportsDirectStream: Bool?
    let SupportsTranscoding: Bool?
    let RequiresOpening: Bool?
    let RequiresClosing: Bool?
    let IsRemote: Bool?
    let `Protocol`: String?
    let VideoType: String?
    let IsInfiniteStream: Bool?
    let Container: String?
    let Name: String?
    /// Server filesystem path. Display only its basename, never the full path.
    let Path: String?
    /// File size in bytes.
    let Size: Int64?
    let Bitrate: Int?
    let RunTimeTicks: Int64?
    let DefaultAudioStreamIndex: Int?
    let MediaStreams: [MediaStreamDto]?
    let TranscodeReasons: [String]?
}

/// The device profile drives the server's choice between direct play and a seekable HLS conversion.
struct PlaybackInfoBody: Encodable {
    let UserId: String
    let MaxStreamingBitrate: Int?
    let AutoOpenLiveStream: Bool
    let MediaSourceId: String?
    let EnableDirectPlay: Bool?
    let EnableDirectStream: Bool?
    let EnableTranscoding: Bool
    let DeviceProfile: JellyfinCapabilityProfile
    var AllowVideoStreamCopy: Bool? = nil
    var AllowAudioStreamCopy: Bool? = nil
}

struct MediaStreamDto: Decodable {
    let Index: Int
    let `Type`: String       // "Audio", "Subtitle", "Video"
    let Codec: String?
    let CodecTag: String?
    let Profile: String?
    let IsInterlaced: Bool?
    let Language: String?
    let DisplayTitle: String?
    let IsDefault: Bool?
    let IsForced: Bool?
    let IsHearingImpaired: Bool?
    let Title: String? // l10n:content — container track title
    /// Text streams can be delivered as text cues. Bitmap subtitles cannot be converted to
    /// WebVTT this way.
    let IsTextSubtitleStream: Bool?
    let IsExternal: Bool?
    let Width: Int?
    let Height: Int?
    let AspectRatio: VideoRatio?
    let BitDepth: Int?
    let BitRate: Int?
    let RealFrameRate: Double?
    let AverageFrameRate: Double?
    let VideoRange: String?
    let VideoRangeType: String?
    let ColorTransfer: String?
    /// Emby's ExtendedVideoType is authoritative even if VideoRange says SDR. Jellyfin uses
    /// VideoRangeType instead.
    let ExtendedVideoType: String?
    let ExtendedVideoSubType: String?
    let ExtendedVideoSubTypeDescription: String?
    let Channels: Int?
    let SampleRate: Int?
    let ChannelLayout: String?
}

struct RemoteSubtitleInfoDto: Decodable {
    let Id: String?
    let Name: String?
    let ProviderName: String?
    let ThreeLetterISOLanguageName: String?
    let Format: String?
    let CommunityRating: Double?
    let DownloadCount: Int?
    let IsForced: Bool?
    let IsHashMatch: Bool?
}

// MARK: - Ticks helpers

enum JellyfinTicks {
    /// Each Jellyfin tick is 100 nanoseconds.
    static let perSecond: Int64 = 10_000_000

    static func seconds(fromTicks ticks: Int64?) -> TimeInterval? {
        guard let ticks else { return nil }
        return TimeInterval(ticks) / TimeInterval(perSecond)
    }

    static func ticks(fromSeconds seconds: TimeInterval) -> Int64 {
        Int64(seconds * TimeInterval(perSecond))
    }
}

/// Emit fractional ISO 8601 seconds in UTC. Response parsing separately accepts .NET's seven-digit
/// fractions.
enum JellyfinDate {
    private static let iso8601: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    static func iso8601(from date: Date) -> String {
        iso8601.string(from: date)
    }
}

// MARK: - Lyrics

struct LyricDto: Decodable {
    let Lyrics: [LyricLineDto]?
}

struct LyricLineDto: Decodable {
    let Text: String?
    let Start: Int64?
}
