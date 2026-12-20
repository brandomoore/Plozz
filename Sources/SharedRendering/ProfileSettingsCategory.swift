import CoreModels
import Foundation

/// Profile-owned categories in a shared order, with platform-specific capabilities.
public enum ProfileSettingsCategory: String, CaseIterable, Identifiable, Sendable {
    case playback
    case subtitles
    case trailersAndMusic
    case liveTV
    #if os(iOS) || os(macOS)
    case downloads
    #endif
    case appearance
    #if os(tvOS)
    case customizeHome
    #endif
    #if os(iOS) || os(macOS)
    case editHome
    case navigation
    case detail
    case ratingsAndSpoilers
    #else
    case screensNavigation
    #endif
    case language
    case libraries
    case trackers
    case seerr

    public var id: Self { self }

    package enum Section: CaseIterable, Identifiable {
        case watching, personalization, connections

        package var id: Self { self }

        package var title: LocalizedStringResource {
            switch self {
            case .watching: "Watching"
            case .personalization: "Personalization"
            case .connections: "Connections"
            }
        }

        package func categories(isKids: Bool, showsParentalControls: Bool) -> [ProfileSettingsCategory] {
            ProfileSettingsCategory.allCases.filter { category in
                guard category.section == self else { return false }
                switch category {
                case .libraries: return !showsParentalControls
                case .seerr: return !isKids
                #if os(iOS) || os(macOS)
                case .downloads: return !isKids
                #endif
                default: return true
                }
            }
        }
    }

    private var section: Section {
        switch self {
        case .playback, .subtitles, .trailersAndMusic, .liveTV: .watching
        #if os(iOS) || os(macOS)
        case .downloads: .watching
        #endif
        #if os(iOS) || os(macOS)
        case .editHome, .navigation, .detail, .ratingsAndSpoilers: .personalization
        #else
        case .screensNavigation: .personalization
        #if os(tvOS)
        case .customizeHome: .personalization
        #endif
        #endif
        case .appearance, .language: .personalization
        case .libraries, .trackers, .seerr: .connections
        }
    }

    public var assetIcon: String? { self == .seerr ? "SeerrIcon" : nil }

    public var localizedTitle: LocalizedStringResource? {
        switch self {
        case .playback: "Playback"
        case .subtitles: "Subtitles"
        case .trailersAndMusic: SettingsCopy.trailersAndThemeMusic
        case .liveTV: "Live TV"
        case .libraries: SettingsCopy.sources
        #if os(iOS) || os(macOS)
        case .downloads: "Downloads"
        #endif
        case .appearance: "Appearance"
        #if os(tvOS)
        case .customizeHome: "Customize Home"
        #endif
        #if os(iOS) || os(macOS)
        case .editHome: "Edit Home"
        case .navigation: "App navigation"
        case .detail: "Movie & show details"
        case .ratingsAndSpoilers: "Ratings & spoilers"
        #else
        case .screensNavigation: "Screens & Navigation"
        #endif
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
        #if os(iOS) || os(macOS)
        case .downloads: "arrow.down.circle"
        #endif
        case .appearance: "paintpalette"
        #if os(tvOS)
        case .customizeHome: "house"
        #endif
        #if os(iOS) || os(macOS)
        case .editHome: "house"
        case .navigation: "rectangle.3.group"
        case .detail: "info.circle"
        case .ratingsAndSpoilers: "eye.slash"
        #else
        case .screensNavigation: "rectangle.3.group"
        #endif
        case .trackers: "link"
        case .seerr: "sparkles.tv"
        case .language: "globe"
        }
    }

    public var summary: LocalizedStringResource? {
        switch self {
        case .appearance:
            "Theme, cards, artwork, and display size"
        #if os(iOS) || os(macOS)
        case .editHome: "Rows, hero and layout"
        #if os(macOS)
        case .navigation: "Navigation and screen preferences"
        #else
        case .navigation: "Tabs, library navigation and Search"
        #endif
        case .detail: "Layout, ratings and age recommendations"
        case .libraries: "Servers, libraries and network shares"
        case .trackers: "Trakt, Simkl, MDBList and more"
        #else
        case .screensNavigation:
            "Navigation and screen preferences"
        case .trackers:
            if RuntimeFeatureFlags.buildDefault.isEnabled(.wetrakr) {
                "Trakt, Simkl, WeTrakr, AniList, MyAnimeList, Last.fm"
            } else {
                "Trakt, Simkl, AniList, MyAnimeList, Last.fm"
            }
        #endif
        default:
            nil
        }
    }
}
