#if canImport(SwiftUI)
import CoreModels
import SwiftUI

/// The three supported Continue Watching presentations; portrait never uses thumbnails.
public enum ContinueWatchingArtworkStyle: String, CaseIterable, Sendable {
    case logoAndArtwork
    case thumbnail
    case portraitPosters

    public var layout: ContinueWatchingCardLayout {
        self == .portraitPosters ? .portrait : .landscape
    }

    public var showsSeriesArtwork: Bool { self != .thumbnail }

    public var displayName: LocalizedStringResource {
        switch self {
        case .logoAndArtwork:
            return LocalizedStringResource(
                "continueWatchingArtwork.logo",
                defaultValue: "Artwork + logo",
                comment: "Continue Watching card style option in Settings: artwork with the title laid over it as a logo."
            )
        case .thumbnail:
            return LocalizedStringResource(
                "continueWatchingArtwork.thumbnail",
                defaultValue: "Thumbnail",
                comment: "Continue Watching artwork option in Settings: episode thumbnails or movie artwork."
            )
        case .portraitPosters:
            return "Poster"
        }
    }

    public var detail: LocalizedStringResource {
        switch self {
        case .logoAndArtwork:
            return "Landscape artwork with a logo."
        case .thumbnail:
            return "Episode thumbnails and movie artwork."
        case .portraitPosters:
            return "Movie and show posters."
        }
    }

    public func showsCaptions(
        settings: CardCaptionSettings, in view: CardCaptionView = .home, isShowcase: Bool = false
    ) -> Bool {
        settings.showsLabels(
            in: view, isShowcase: isShowcase, hasArtworkTitle: showsSeriesArtwork, isContinueWatching: true
        )
    }
}

public extension HomeLibraryVisibilityModel {
    var continueWatchingArtworkStyle: ContinueWatchingArtworkStyle {
        get { ContinueWatchingPresentation(visibility: visibility).artworkStyle }
        set {
            if newValue.layout == .landscape {
                setContinueWatchingShowsSeriesArtwork(newValue.showsSeriesArtwork)
            }
            setContinueWatchingLayout(newValue.layout)
        }
    }
}

public struct ContinueWatchingPresentation: Equatable, Sendable {
    public var artworkStyle: ContinueWatchingArtworkStyle
    public var isShowcase: Bool

    public init(visibility: HomeLibraryVisibility = .default, isShowcase: Bool = false) {
        artworkStyle = visibility.continueWatchingLayout == .portrait ? .portraitPosters
            : (visibility.continueWatchingShowsSeriesArtwork ? .logoAndArtwork : .thumbnail)
        self.isShowcase = isShowcase
    }

    public func showsCaptions(_ settings: CardCaptionSettings) -> Bool {
        artworkStyle.showsCaptions(settings: settings, isShowcase: isShowcase)
    }
}

private struct ContinueWatchingPresentationKey: EnvironmentKey {
    static let defaultValue = ContinueWatchingPresentation()
}

private struct ContinueWatchingPlaybackDetailsKey: EnvironmentKey {
    static let defaultValue = ContinueWatchingPlaybackDetails.default
}

public extension EnvironmentValues {
    var plozzContinueWatchingPresentation: ContinueWatchingPresentation {
        get { self[ContinueWatchingPresentationKey.self] }
        set { self[ContinueWatchingPresentationKey.self] = newValue }
    }

    var plozzContinueWatchingPlaybackDetails: ContinueWatchingPlaybackDetails {
        get { self[ContinueWatchingPlaybackDetailsKey.self] }
        set { self[ContinueWatchingPlaybackDetailsKey.self] = newValue }
    }
}

public extension ContinueWatchingPlaybackDetails {
    var displayName: LocalizedStringResource {
        switch self {
        case .detailed: "Detailed"
        case .progressOnly: "Progress only"
        }
    }
    var detail: LocalizedStringResource {
        switch self {
        case .detailed: "Play icon, progress, and playback information."
        case .progressOnly: "A progress bar without playback text."
        }
    }
}

public extension ContinueWatchingAction {
    var displayName: LocalizedStringResource {
        switch self {
        case .play: "Play"
        case .openDetails: "Open detail page"
        }
    }

    var detail: LocalizedStringResource {
        switch self {
        case .play: "Selecting a movie or episode on Home starts playback."
        case .openDetails: "Selecting a movie or episode on Home opens its detail page."
        }
    }
}
#endif
