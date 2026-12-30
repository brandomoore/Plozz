import Foundation

public struct MediaShareLibraryConfiguration: Codable, Hashable, Sendable {
    public enum ContentType: String, Codable, Hashable, CaseIterable, Sendable {
        case automatic
        case movies
        case tvShows
        case anime
        case personalVideos
    }

    public var name: String
    public var contentType: ContentType
    public var isAnime: Bool

    public var usesAnimeMetadata: Bool {
        contentType == .anime || isAnime
    }

    public init(
        name: String,
        contentType: ContentType = .automatic,
        isAnime: Bool = false
    ) {
        self.name = name
        self.contentType = contentType
        self.isAnime = isAnime
    }
}
