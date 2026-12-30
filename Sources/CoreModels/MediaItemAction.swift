import Foundation

public extension LocalizedStringResource {
    static var watchlistUpdateFailed: Self {
        LocalizedStringResource(
            "watchlist.feedback.failed",
            defaultValue: "Couldn't update Watchlist",
            comment: "Transient message shown when saving a title to, or removing it from, the Watchlist did not succeed."
        )
    }
}

public enum MediaItemAction: String, CaseIterable, Sendable, Identifiable {
    case markWatched
    case markUnwatched
    case markWatchedUpToHere
    /// The Go to Show action persists as goToSeason, so renaming the case would break saved
    /// values.
    case goToSeason
    case goToMovie
    case goToEpisode
    case browseFiles
    case addToWatchlist
    case removeFromWatchlist
    case refreshMetadata
    case startDownload
    case pauseDownload
    case resumeDownload
    case removeDownload
    case removeFromContinueWatching
    case dropShow
    case undropShow

    public var id: String { rawValue }

    public var title: LocalizedStringResource {
        switch self {
        case .markWatched:
            return LocalizedStringResource(
                "mediaAction.markWatched",
                defaultValue: "Mark as Watched",
                comment: "Context-menu action marking an item as already watched."
            )
        case .markUnwatched:
            return LocalizedStringResource(
                "mediaAction.markUnwatched",
                defaultValue: "Mark as Unwatched",
                comment: "Context-menu action clearing an item's watched state."
            )
        case .markWatchedUpToHere:
            return LocalizedStringResource(
                "mediaAction.markWatchedUpToHere",
                defaultValue: "Mark Watched Up to Here",
                comment: "Context-menu action marking this episode and all earlier ones as watched."
            )
        case .goToSeason:
            return LocalizedStringResource(
                "mediaAction.goToSeason",
                defaultValue: "Go to Show",
                comment: "Context-menu action navigating to the show this episode belongs to."
            )
        case .goToMovie:
            return LocalizedStringResource(
                "mediaAction.goToMovie",
                defaultValue: "Go to Movie",
                comment: "Context-menu action navigating to the movie's detail page."
            )
        case .goToEpisode:
            return LocalizedStringResource(
                "mediaAction.goToEpisode",
                defaultValue: "Go to Episode",
                comment: "Context-menu action opening the episode's detail page."
            )
        case .browseFiles:
            return LocalizedStringResource(
                "Browse Files",
                comment: "Action opening the original files belonging to a media title."
            )
        case .addToWatchlist:
            return LocalizedStringResource(
                "mediaAction.addToWatchlist",
                defaultValue: "Add to Watchlist",
                comment: "Context-menu action adding an item to the user's watchlist."
            )
        case .removeFromWatchlist:
            return LocalizedStringResource(
                "mediaAction.removeFromWatchlist",
                defaultValue: "Remove from Watchlist",
                comment: "Context-menu action removing an item from the user's watchlist."
            )
        case .refreshMetadata:
            return LocalizedStringResource(
                "mediaAction.refreshMetadata",
                defaultValue: "Refresh Metadata",
                comment: "Context-menu action asking the server to re-scan this item's metadata."
            )
        case .removeFromContinueWatching:
            return LocalizedStringResource(
                "mediaAction.removeFromContinueWatching",
                defaultValue: "Remove from Continue Watching",
                comment: "Context-menu action taking a title off the Continue Watching row without marking it watched."
            )
        case .dropShow:
            return LocalizedStringResource(
                "mediaAction.dropShow",
                defaultValue: "Drop Show",
                comment: "Context-menu action for a show the viewer has stopped watching. It leaves Continue Watching and Upcoming but stays in the library."
            )
        case .undropShow:
            return LocalizedStringResource(
                "mediaAction.undropShow",
                defaultValue: "Undrop Show",
                comment: "Context-menu action that brings a dropped show back to Continue Watching and Upcoming."
            )
        case .startDownload:
            return LocalizedStringResource(
                "mediaAction.startDownload",
                defaultValue: "Download",
                comment: "Context-menu action starting an offline download."
            )
        case .pauseDownload:
            return LocalizedStringResource(
                "mediaAction.pauseDownload",
                defaultValue: "Pause Download",
                comment: "Context-menu action pausing an in-progress download."
            )
        case .resumeDownload:
            return LocalizedStringResource(
                "mediaAction.resumeDownload",
                defaultValue: "Resume Download",
                comment: "Context-menu action resuming a paused download."
            )
        case .removeDownload:
            return LocalizedStringResource(
                "mediaAction.removeDownload",
                defaultValue: "Remove Download",
                comment: "Context-menu action deleting a downloaded file from the device."
            )
        }
    }

    public var systemImage: String {
        switch self {
        case .markWatched: return "checkmark.circle"
        case .markUnwatched: return "arrow.uturn.backward.circle"
        case .markWatchedUpToHere: return "checkmark.circle.fill"
        case .goToSeason: return "play.rectangle.on.rectangle"
        case .goToMovie: return "film"
        case .goToEpisode: return "play.rectangle"
        case .browseFiles: return "folder"
        case .addToWatchlist: return "bookmark"
        case .removeFromWatchlist: return "bookmark.slash"
        case .refreshMetadata: return "arrow.clockwise"
        case .startDownload: return "arrow.down.circle"
        case .pauseDownload: return "pause.circle"
        case .resumeDownload: return "arrow.clockwise.circle"
        case .removeDownload: return "trash"
        case .removeFromContinueWatching: return "minus.circle"
        case .dropShow: return "xmark.circle"
        case .undropShow: return "arrow.counterclockwise.circle"
        }
    }

    public var accessibilityState: LocalizedStringResource? {
        switch self {
        case .addToWatchlist:
            return LocalizedStringResource(
                "mediaAction.watchlist.notSelected",
                defaultValue: "Not in Watchlist",
                comment: "Accessibility value for a title not saved to Watchlist."
            )
        case .removeFromWatchlist:
            return LocalizedStringResource(
                "mediaAction.watchlist.selected",
                defaultValue: "In Watchlist",
                comment: "Accessibility value for a title saved to Watchlist."
            )
        case .undropShow:
            return LocalizedStringResource(
                "mediaAction.dropShow.selected",
                defaultValue: "Dropped",
                comment: "Accessibility value for a show the viewer has dropped."
            )
        default:
            return nil
        }
    }

    public var isNavigation: Bool {
        switch self {
        case .goToSeason, .goToMovie, .goToEpisode, .browseFiles: return true
        case .markWatched, .markUnwatched, .markWatchedUpToHere,
             .addToWatchlist, .removeFromWatchlist, .refreshMetadata,
             .startDownload, .pauseDownload, .resumeDownload, .removeDownload,
             .removeFromContinueWatching, .dropShow, .undropShow:
            return false
        }
    }

    public var navigatesToSelf: Bool {
        switch self {
        case .goToEpisode, .goToMovie: return true
        case .goToSeason, .browseFiles, .markWatched, .markUnwatched, .markWatchedUpToHere,
             .addToWatchlist, .removeFromWatchlist, .refreshMetadata,
             .startDownload, .pauseDownload, .resumeDownload, .removeDownload,
             .removeFromContinueWatching, .dropShow, .undropShow:
            return false
        }
    }

    public var isSetApartInMenu: Bool {
        self == .removeFromContinueWatching || self == .dropShow || self == .undropShow
    }

    public var isDestructive: Bool { self == .removeDownload }

    public var isDownload: Bool {
        switch self {
        case .startDownload, .pauseDownload, .resumeDownload, .removeDownload:
            return true
        default:
            return false
        }
    }

    public var isPrimaryDetailAction: Bool {
        switch self {
        case .markWatched, .markUnwatched,
             .addToWatchlist, .removeFromWatchlist:
            return true
        case .markWatchedUpToHere, .goToSeason, .goToMovie, .goToEpisode, .browseFiles,
             .refreshMetadata, .startDownload, .pauseDownload,
             .resumeDownload, .removeDownload, .removeFromContinueWatching,
             .dropShow, .undropShow:
            return false
        }
    }
}
