import Foundation

public enum HeroSourceKind: String, CaseIterable, Identifiable, Codable, Sendable {
    case featured
    case continueWatching
    case recentlyAdded
    case randomFromLibrary
    case watchlist
    case collection

    public var id: String { rawValue }

    public var displayName: LocalizedStringResource {
        switch self {
        case .featured:
            return LocalizedStringResource(
                "heroSource.discovery",
                defaultValue: "Discovery",
                comment: "Home content source: recommendations from external catalogs, not necessarily in the user's libraries."
            )
        case .continueWatching:
            return LocalizedStringResource(
                "heroSource.continueWatching",
                defaultValue: "Continue Watching",
                comment: "Home hero content-source option in Settings."
            )
        case .recentlyAdded:
            return LocalizedStringResource(
                "heroSource.recentlyAdded",
                defaultValue: "Recently Added",
                comment: "Home hero content-source option in Settings."
            )
        case .randomFromLibrary:
            return LocalizedStringResource(
                "heroSource.randomFromLibrary",
                defaultValue: "Random from Library",
                comment: "Home hero content-source option in Settings."
            )
        case .watchlist:
            return LocalizedStringResource(
                "heroSource.watchlist",
                defaultValue: "Watchlist",
                comment: "Home hero content-source option in Settings."
            )
        case .collection:
            return LocalizedStringResource("Collections", comment: "Home hero content-source option in Settings.")
        }
    }

    public var detail: LocalizedStringResource {
        switch self {
        case .featured:
            return LocalizedStringResource(
                "Recommendations from external catalogs. Titles may not be in your libraries.",
                comment: "Explanation of the Discovery source in Home settings."
            )
        case .continueWatching:
            return LocalizedStringResource(
                "Pick up where you left off, front and centre.",
                comment: "Explanation shown under the Continue Watching hero source option in Settings."
            )
        case .recentlyAdded:
            return LocalizedStringResource(
                "The newest additions to your libraries, shown large.",
                comment: "Explanation shown under the Recently Added hero source option in Settings."
            )
        case .randomFromLibrary:
            return LocalizedStringResource(
                "A rotating spotlight on titles from your libraries.",
                comment: "Explanation shown under the Random from Library hero source option in Settings."
            )
        case .watchlist:
            return LocalizedStringResource(
                "Titles you've saved to watch later.",
                comment: "Explanation shown under the Watchlist hero source option in Settings."
            )
        case .collection:
            return LocalizedStringResource(
                "Movies and shows from your selected collections, across libraries.",
                comment: "Explanation of the Collections hero source."
            )
        }
    }

    public var symbolName: String {
        switch self {
        case .featured: return "sparkles.tv"
        case .continueWatching: return "play.circle"
        case .recentlyAdded: return "sparkles"
        case .randomFromLibrary: return "shuffle"
        case .watchlist: return "bookmark"
        case .collection: return "rectangle.stack"
        }
    }

    public var isLibrarySourced: Bool {
        self != .featured
    }
}
