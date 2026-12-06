// Older Xcodes still build the text-based intents for the original deployment targets.
#if canImport(MediaIntents, _version: 3610.6.1)
import AppIntents
import AppRuntime
import CoreModels
import Foundation

@available(iOS 27.3, tvOS 27.3, *)
private func representation(_ entry: SiriVideoCatalog.Entry) -> DisplayRepresentation {
    let subtitle = [entry.item.productionYear.map(String.init), entry.serverName].compactMap { $0 }.joined(separator: " · ")
    return .init(title: mediaValue(entry.item.title), subtitle: mediaValue(subtitle))
}

private func mediaValue(_ value: String) -> LocalizedStringResource {
    LocalizedStringResource("siri.media.providerValue", defaultValue: "\(value)",
                            comment: "Verbatim media title, person name, or server metadata from the viewer's library. Keep the placeholder as is.")
}

// The video schema requires artwork and credits types, even when the app doesn't
// export them. Never donate provider artwork URLs, private biographies, or trailer URLs.
@available(iOS 27.3, tvOS 27.3, *)
@AppEnum(schema: .video.imageType)
enum PlozzVideoImageType: String {
    case standardPoster, widePoster, hero, headshot, logo
    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .standardPoster: "Poster", .widePoster: "Wide Poster", .hero: "Backdrop", .headshot: "Headshot", .logo: "Logo"
    ]
}

@available(iOS 27.3, tvOS 27.3, *)
@AppEntity(schema: .video.image)
struct PlozzVideoImage {
    let id: String
    var url: URL
    var type: PlozzVideoImageType
    var width: Int?
    var height: Int?
    var displayRepresentation: DisplayRepresentation { "Artwork" }
    static let defaultQuery = PlozzVideoImageQuery()
    struct PlozzVideoImageQuery: EntityQuery {
        func entities(for identifiers: [String]) async throws -> [PlozzVideoImage] { [] }
    }
}

@available(iOS 27.3, tvOS 27.3, *)
@AppEnum(schema: .video.personRole)
enum PlozzVideoPersonRole: String {
    case actor, director, producer, writer, creator, executiveProducer, other
    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .actor: "Actor", .director: "Director", .producer: "Producer", .writer: "Writer",
        .creator: "Creator", .executiveProducer: "Executive Producer", .other: "Other"
    ]
}

@available(iOS 27.3, tvOS 27.3, *)
@AppEntity(schema: .video.person)
struct PlozzVideoPerson {
    let id: String
    var name: String
    var roles: [PlozzVideoPersonRole]
    var image: PlozzVideoImage?
    var url: URL?
    var description: String?
    var characterNames: [String]
    var displayRepresentation: DisplayRepresentation { .init(title: mediaValue(name)) }
    static let defaultQuery = PlozzVideoPersonQuery()
    struct PlozzVideoPersonQuery: EntityQuery {
        func entities(for identifiers: [String]) async throws -> [PlozzVideoPerson] { [] }
    }
}

@available(iOS 27.3, tvOS 27.3, *)
@AppEntity(schema: .video.movie)
struct PlozzMovieEntity {
    let id: String
    var title: String
    var genres: [String]
    var releaseDate: Date?
    var duration: Duration?
    var description: String?
    var images: [PlozzVideoImage]
    var castAndCrew: [PlozzVideoPerson]
    var trailers: [URL]
    private let label: DisplayRepresentation
    var displayRepresentation: DisplayRepresentation { label }
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    static let defaultQuery = PlozzMovieQuery()

    init(_ entry: SiriVideoCatalog.Entry) {
        id = entry.id
        label = representation(entry)
        title = entry.item.title
        genres = entry.item.genres
        releaseDate = entry.item.releaseDate
        images = []
        castAndCrew = []
        trailers = []
        description = nil
        duration = entry.item.runtime.flatMap { $0.isFinite && $0 > 0 && $0 < Double(Int.max) ? .seconds($0) : nil }
    }
}

@available(iOS 27.3, tvOS 27.3, *)
@AppEntity(schema: .video.tvShow)
struct PlozzShowEntity {
    let id: String
    var title: String
    var genres: [String]
    var premiereDate: Date?
    var finaleDate: Date?
    var seasonCount: Int?
    var description: String?
    var images: [PlozzVideoImage]
    var castAndCrew: [PlozzVideoPerson]
    var trailers: [URL]
    private let label: DisplayRepresentation
    var displayRepresentation: DisplayRepresentation { label }
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    static let defaultQuery = PlozzShowQuery()

    init(_ entry: SiriVideoCatalog.Entry) {
        id = entry.id
        label = representation(entry)
        title = entry.item.title
        genres = entry.item.genres
        premiereDate = entry.item.releaseDate
        seasonCount = entry.item.catalogSeasonCount
        finaleDate = nil
        description = nil
        images = []
        castAndCrew = []
        trailers = []
    }
}

@available(iOS 27.3, tvOS 27.3, *)
struct PlozzMovieQuery: EntityStringQuery {
    @MainActor func entities(matching string: String) async throws -> [PlozzMovieEntity] {
        try await SiriVideoCatalog.shared.matches(string, kind: .movie).map(PlozzMovieEntity.init)
    }

    @MainActor func entities(for identifiers: [String]) async throws -> [PlozzMovieEntity] {
        try await SiriVideoCatalog.shared.resolve(identifiers, kind: .movie).map(PlozzMovieEntity.init)
    }
}

@available(iOS 27.3, tvOS 27.3, *)
struct PlozzShowQuery: EntityStringQuery {
    @MainActor func entities(matching string: String) async throws -> [PlozzShowEntity] {
        try await SiriVideoCatalog.shared.matches(string, kind: .series).map(PlozzShowEntity.init)
    }

    @MainActor func entities(for identifiers: [String]) async throws -> [PlozzShowEntity] {
        try await SiriVideoCatalog.shared.resolve(identifiers, kind: .series).map(PlozzShowEntity.init)
    }
}

@available(iOS 27.3, tvOS 27.3, *)
@UnionValue
enum PlozzVideoSelection {
    case movie(PlozzMovieEntity)
    case tvShow(PlozzShowEntity)

    @MainActor func perform(_ action: MediaDeepLink.VideoAction) async throws {
        switch self {
        case .movie(let film): try await SiriVideoCatalog.shared.perform(action, id: film.id, kind: .movie)
        case .tvShow(let show): try await SiriVideoCatalog.shared.perform(action, id: show.id, kind: .series)
        }
    }
}

@available(iOS 27.3, tvOS 27.3, *)
@AppIntent(schema: .video.playContent)
struct PlayPlozzSelection {
    var content: PlozzVideoSelection
    static let supportedModes: IntentModes = .foreground
    func perform() async throws -> some IntentResult {
        try await content.perform(.play)
        return .result()
    }
}

@available(iOS 27.3, tvOS 27.3, *)
@AppIntent(schema: .video.playTrailer)
struct PlayPlozzSelectionTrailer {
    var content: PlozzVideoSelection
    static let supportedModes: IntentModes = .foreground
    func perform() async throws -> some IntentResult {
        try await content.perform(.trailer)
        return .result()
    }
}

@available(iOS 27.3, tvOS 27.3, *)
@AppIntent(schema: .video.addToWatchList)
struct SavePlozzSelection {
    var content: PlozzVideoSelection
    static let supportedModes: IntentModes = .foreground
    func perform() async throws -> some IntentResult {
        try await requestConfirmation(dialog: "Add this title to your Plozz watchlist?")
        try await content.perform(.addToWatchlist)
        return .result()
    }
}

@available(iOS 27.3, tvOS 27.3, *)
@AppIntent(schema: .video.removeFromWatchList)
struct UnsavePlozzSelection {
    var content: PlozzVideoSelection
    static let supportedModes: IntentModes = .foreground
    func perform() async throws -> some IntentResult {
        try await requestConfirmation(dialog: "Remove this title from your Plozz watchlist?")
        try await content.perform(.removeFromWatchlist)
        return .result()
    }
}

#if os(iOS)
@available(iOS 27.3, *)
@AppIntent(.tool)
struct ReviewMissingSeasons: AppIntent {
    static let title: LocalizedStringResource = "Review Missing Seasons"
    static let description = IntentDescription("Open a show's missing seasons in Plozz to choose which ones to request.")
    static let supportedModes: IntentModes = .foreground
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "TV Show", description: "The name of the show whose missing seasons you want to review.")
    var show: String

    @MainActor
    func perform() async throws -> some IntentResult {
        try VideoActionInbox.shared.submit(show, action: .reviewMissingSeasons)
        return .result()
    }
}
#endif
#endif
