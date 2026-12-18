import CoreModels
import Foundation

/// Profile-owned categories in a shared order, with platform-specific capabilities.
public enum ProfileSettingsCategory: String, CaseIterable, Identifiable, Sendable {
    case playback
    case subtitles
    case trailersAndMusic
    case liveTV
    case libraries
    #if os(iOS)
    case downloads
    #endif
    case appearance
    #if os(tvOS)
    case customizeHome
    #endif
    case screensNavigation
    case trackers
    case seerr
    case language

    public var id: Self { self }

    public var assetIcon: String? { self == .seerr ? "SeerrIcon" : nil }

    public var localizedTitle: LocalizedStringResource? {
        switch self {
        case .playback: "Playback"
        case .subtitles: "Subtitles"
        case .trailersAndMusic: SettingsCopy.trailersAndThemeMusic
        case .liveTV: "Live TV"
        case .libraries: SettingsCopy.sources
        #if os(iOS)
        case .downloads: "Downloads"
        #endif
        case .appearance: "Appearance"
        #if os(tvOS)
        case .customizeHome: "Customize Home"
        #endif
        case .screensNavigation: "Screens & Navigation"
        case .trackers: "Trackers"
        case .seerr: nil
        case .language: "Language"
        }
    }

    public var symbol: String {
        switch self {
        case .playback: "play.rectangle"
        case .subtitles: "captions.bubble"
        case .trailersAndMusic: SettingsSearchPage.heroTrailers.symbol
        case .liveTV: "antenna.radiowaves.left.and.right"
        case .libraries: "externaldrive.connected.to.line.below"
        #if os(iOS)
        case .downloads: "arrow.down.circle"
        #endif
        case .appearance: "paintpalette"
        #if os(tvOS)
        case .customizeHome: "house"
        #endif
        case .screensNavigation: "rectangle.3.group"
        case .trackers: "link"
        case .seerr: "sparkles.tv"
        case .language: "globe"
        }
    }

    public var summary: LocalizedStringResource? {
        switch self {
        case .appearance:
            "Theme, cards, artwork, and display size"
        case .screensNavigation:
            "Navigation and screen preferences"
        case .trackers:
            if RuntimeFeatureFlags.buildDefault.isEnabled(.wetrakr) {
                "Trakt, Simkl, WeTrakr, AniList, MyAnimeList, Last.fm"
            } else {
                "Trakt, Simkl, AniList, MyAnimeList, Last.fm"
            }
        default:
            nil
        }
    }
}
