import Foundation

public enum SettingsSearchLabel: Sendable {
    case localized(LocalizedStringResource)
    case verbatim(String)

    public func resolved(locale: Locale) -> String {
        switch self {
        case .localized(var resource):
            resource.locale = locale
            return String(localized: resource) // l10n:content - Search tokenization and breadcrumb joining resolve existing resources for the current locale.
        case .verbatim(let value):
            return value
        }
    }
}

public enum SettingsSearchQualityNetwork: String, CaseIterable, Sendable {
    case local, remote, cellular

    public var title: LocalizedStringResource {
        switch self {
        case .local: "Local network"
        case .remote: "Remote Wi-Fi / Ethernet"
        case .cellular: "Cellular"
        }
    }

    public var keyPath: WritableKeyPath<StreamingQualitySettings, StreamingQuality> {
        switch self {
        case .local: \.local
        case .remote: \.remote
        case .cellular: \.cellular
        }
    }
}

public enum SettingsSearchSubtitlePage: String, CaseIterable, Sendable {
    case appearance, outline, background, formatting, dual

    package func availablePage(isLiveTV: Bool) -> Self {
        isLiveTV && self == .dual ? .appearance : self
    }

    public var title: LocalizedStringResource {
        switch self {
        case .appearance: "Appearance"
        case .outline: "Shadow & Outline"
        case .background: "Background"
        case .formatting: "Subtitle file formatting"
        case .dual: "Dual Subtitles"
        }
    }
}

public enum SettingsSearchPage: String, CaseIterable, Sendable {
    case playback, subtitles, subtitleStyle, theme, cards, artwork, circadian
    case allScreens, navigation, searchScreen, home, hero, detail, liveTV, language
    case heroContent, heroRatings, heroTrailers, heroDiscovery, heroLibraries, heroCollections
    case homeRows, homeRowStyle, homeFiltering, homeLabels, continueWatching, libraries, cardLabels
    case externalPlayer, skipMarkers, liveSubtitleStyle, musicPlayer, topShelf
    case downloads, profiles, sync, metadata, diagnostics, trackers, liveTVSources
    case playerTabs, playbackAdvanced, streamingAdvanced, metadataDiagnostics, detailRatingSources
    case liveTVGuide, liveTVVisibility, profileAppearance, profileSettings, accountLibraries, seerr
    case releaseNotes, publicMetaDB
    case trakt, simkl, wetrakr, anilist, myanimelist, lastfm
    case mdbList = "mdblist"

    package static func trackerPages(weTrakr: Bool, music: Bool, publicMetaDB: Bool = true, mdbList: Bool = false) -> [Self] {
        let pages: [Self] = [.trakt, .simkl, .wetrakr, .anilist, .myanimelist, .lastfm, .mdbList, .publicMetaDB]
        return pages.filter {
            ($0 != .wetrakr || weTrakr) && ($0 != .lastfm || music) && ($0 != .publicMetaDB || publicMetaDB)
                && ($0 != .mdbList || mdbList)
        }
    }

    public var trackerAccount: (rowID: String, name: String)? {
        switch self {
        case .publicMetaDB: ("publicmetadb", "PublicMetaDB")
        case .trakt: ("trakt", "Trakt")
        case .simkl: ("simkl", "Simkl")
        case .wetrakr: ("wetrakr", "WeTrakr")
        case .mdbList: ("mdblist", "MDBList")
        case .anilist: ("anilist", "AniList")
        case .myanimelist: ("mal", "MyAnimeList")
        case .lastfm: ("lastfm", "Last.fm")
        default: nil
        }
    }

    public var path: [SettingsSearchLabel] {
        #if os(tvOS)
        path(on: .television)
        #else
        path(on: .mobile)
        #endif
    }

    fileprivate func path(on platform: SettingsSearchEntry.Platform) -> [SettingsSearchLabel] {
        if self == .seerr { return [.verbatim("Seerr")] }
        if let trackerAccount { return SettingsSearchPage.trackers.path + [.verbatim(trackerAccount.name)] }
        return localizedPath(on: platform).map(SettingsSearchLabel.localized)
    }

    private func localizedPath(on platform: SettingsSearchEntry.Platform) -> [LocalizedStringResource] {
        var home: [LocalizedStringResource] {
            platform == .television ? ["Customize Home"] : ["Edit Home"]
        }
        var rows: [LocalizedStringResource] {
            home
        }
        return switch self {
        case .playback: ["Playback"]
        case .playerTabs: ["Playback", "Player", "Player tabs"]
        case .subtitles: ["Subtitles"]
        case .subtitleStyle: ["Subtitles", "Customize subtitle style"]
        case .theme: ["Appearance", "Theme"]
        case .cards: ["Appearance", "Cards"]
        case .artwork: ["Appearance", "Artwork"]
        case .circadian: ["Appearance", "Circadian Mode"]
        case .allScreens: ["Ratings & spoilers"]
        case .navigation: platform == .television ? ["Screens & Navigation", "App navigation"] : ["App navigation"]
        case .searchScreen: platform == .television ? ["Screens & Navigation", "Search"] : ["App navigation"]
        case .home: home
        case .hero: home + ["Hero"]
        case .heroContent: home + ["Hero", "Hero content sources"]
        case .heroRatings: home + ["Hero", "Ratings"]
        case .heroTrailers: ["Trailers & theme music"]
        case .heroDiscovery: home + ["Hero", "Discovery providers"]
        case .heroLibraries: home + ["Hero", "Random libraries"]
        case .heroCollections: home + ["Hero", "Collections"]
        case .homeRows: rows
        case .homeRowStyle: home + ["Row style"]
        case .homeFiltering: home + (platform == .television ? ["Filtering"] : ["Home options"])
        case .homeLabels: home + (platform == .television ? ["Card labels"] : ["Home options", "Card labels"])
        case .continueWatching: rows + ["Continue Watching"]
        case .libraries: platform == .television ? ["Screens & Navigation", "Libraries"] : ["Sources", "Edit library"]
        case .cardLabels: ["Appearance", "Cards", "Customize labels"]
        case .externalPlayer: ["Playback", "External player"]
        case .skipMarkers: ["Playback", "Intros, credits & more"]
        case .liveSubtitleStyle: ["Subtitles", "Live TV", "Customize subtitle style"]
        case .musicPlayer: ["Screens & Navigation", "Music player"]
        case .topShelf: ["Top Shelf"]
        case .downloads: ["Downloads"]
        case .profiles: ["Profiles"]
        case .sync: ["iCloud Sync"]
        case .metadata: ["Metadata Providers"]
        case .diagnostics: ["Help & Diagnostics"]
        case .trackers: ["Trackers"]
        case .liveTVSources: ["Live TV", "TV Sources"]
        case .playbackAdvanced: ["Playback", "Advanced"]
        case .streamingAdvanced: ["Playback", "Streaming quality", "Advanced"]
        case .metadataDiagnostics: ["Metadata Providers", "Diagnostics"]
        case .detailRatingSources: SettingsSearchPage.detail.localizedPath(on: platform) + ["Rating sources"]
        case .liveTVGuide: ["Live TV", "Guide preferences"]
        case .liveTVVisibility: ["Live TV", "Channel visibility"]
        case .profileAppearance: ["Profiles", "Appearance"]
        case .profileSettings: ["Profiles", "Manage profile"]
        case .accountLibraries: ["Sources"]
        case .seerr, .publicMetaDB, .trakt, .simkl, .wetrakr, .mdbList, .anilist, .myanimelist, .lastfm: []
        case .detail: platform == .television ? ["Screens & Navigation", "Movie & show details"] : ["Movie & show details"]
        case .liveTV: ["Live TV"]
        case .language: ["Language"]
        case .releaseNotes: ["Release Notes"]
        }
    }

    public var symbol: String {
        switch self {
        case .playback, .playerTabs, .externalPlayer, .skipMarkers, .playbackAdvanced, .streamingAdvanced: "play.rectangle"
        case .subtitles, .subtitleStyle, .liveSubtitleStyle: "captions.bubble"
        case .heroTrailers: "film.stack"
        case .theme, .cards, .artwork, .circadian, .cardLabels: "paintpalette"
        case .allScreens, .navigation, .home, .hero, .detail, .heroContent, .heroRatings,
             .heroDiscovery, .heroLibraries, .heroCollections, .homeRows, .homeRowStyle,
             .homeFiltering, .homeLabels, .continueWatching, .libraries, .musicPlayer, .topShelf, .detailRatingSources,
             .accountLibraries:
            "rectangle.3.group"
        case .liveTV, .liveTVSources, .liveTVGuide, .liveTVVisibility: "antenna.radiowaves.left.and.right"
        case .language: "globe"
        case .searchScreen: "magnifyingglass"
        case .downloads: "arrow.down.circle"
        case .profiles, .profileAppearance, .profileSettings: "person.2"
        case .sync: "icloud"
        case .metadata, .metadataDiagnostics: "sparkles.rectangle.stack"
        case .diagnostics: "ladybug"
        case .trackers, .publicMetaDB, .trakt, .simkl, .wetrakr, .mdbList, .anilist, .myanimelist, .lastfm: "link"
        case .seerr: "sparkles.tv"
        case .releaseNotes: "doc.text"
        }
    }

    public var requiresAdultProfile: Bool {
        switch self {
        case .downloads, .profiles, .sync, .metadata, .metadataDiagnostics, .topShelf, .seerr, .searchScreen, .mdbList: true
        default: false
        }
    }

    public var requiresParentalAuthorization: Bool {
        self == .accountLibraries || self == .profileSettings
    }

    public var platform: SettingsSearchEntry.Platform? {
        switch self {
        case .downloads, .streamingAdvanced, .detailRatingSources: .mobile
        case .topShelf, .lastfm: .television
        default: nil
        }
    }
}

public struct SettingsSearchEntry: Identifiable, Hashable, Sendable {
    public enum Platform: Hashable, Sendable { case television, phone, tablet, mobile }

    public let id: String
    public let page: SettingsSearchPage
    public let title: SettingsSearchLabel
    public let keywords: LocalizedStringResource
    public let platform: Platform?
    public let minimumOSVersion: Int
    public let requiresAdultProfile: Bool
    public let anchorID: String
    public let subtitlePage: SettingsSearchSubtitlePage
    public let skipKind: MediaSegment.Kind?
    public let contentCategory: SubtitleContentCategory?
    public let qualityNetwork: SettingsSearchQualityNetwork?
    public let preferredQueries: [LocalizedStringResource]

    public init(
        _ id: String, page: SettingsSearchPage, title: LocalizedStringResource,
        keywords: LocalizedStringResource, platform: Platform? = nil, minimumOSVersion: Int = 0,
        requiresAdultProfile: Bool = false, anchorID: String? = nil,
        subtitlePage: SettingsSearchSubtitlePage = .appearance, skipKind: MediaSegment.Kind? = nil,
        contentCategory: SubtitleContentCategory? = nil, qualityNetwork: SettingsSearchQualityNetwork? = nil,
        preferredQueries: [LocalizedStringResource] = []
    ) {
        self.init(
            id, page: page, title: .localized(title), keywords: keywords, platform: platform,
            minimumOSVersion: minimumOSVersion, requiresAdultProfile: requiresAdultProfile,
            anchorID: anchorID, subtitlePage: subtitlePage, skipKind: skipKind,
            contentCategory: contentCategory, qualityNetwork: qualityNetwork, preferredQueries: preferredQueries
        )
    }

    public init(
        _ id: String, page: SettingsSearchPage, title: SettingsSearchLabel,
        keywords: LocalizedStringResource, platform: Platform? = nil, minimumOSVersion: Int = 0,
        requiresAdultProfile: Bool = false, anchorID: String? = nil,
        subtitlePage: SettingsSearchSubtitlePage = .appearance, skipKind: MediaSegment.Kind? = nil,
        contentCategory: SubtitleContentCategory? = nil, qualityNetwork: SettingsSearchQualityNetwork? = nil,
        preferredQueries: [LocalizedStringResource] = []
    ) {
        self.id = id
        self.page = page
        self.title = title
        self.keywords = keywords
        self.platform = platform ?? page.platform
        self.minimumOSVersion = minimumOSVersion
        self.requiresAdultProfile = requiresAdultProfile || page.requiresAdultProfile
        self.anchorID = anchorID ?? id
        self.subtitlePage = subtitlePage
        self.skipKind = skipKind
        self.contentCategory = contentCategory
        self.qualityNetwork = qualityNetwork
        self.preferredQueries = preferredQueries
    }

    public func isAvailable(
        on platform: Platform, osVersion: Int = ProcessInfo.processInfo.operatingSystemVersion.majorVersion,
        isKids: Bool = false, featureFlags: RuntimeFeatureFlags = .buildDefault,
        releaseChannel: AppReleaseChannel = .current
    ) -> Bool {
        osVersion >= minimumOSVersion && !(isKids && requiresAdultProfile)
            && (id != "offline-mode" || featureFlags.isEnabled(.offlineMode))
            && (id != "schedules-direct" || featureFlags.isEnabled(.schedulesDirect))
            && (page != .musicPlayer || platform == .television || releaseChannel.isBeta)
            && (self.platform == nil || self.platform == platform
                || (self.platform == .mobile && platform != .television))
    }

    public static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
    public func hash(into hasher: inout Hasher) { hasher.combine(id) }

    public var path: [SettingsSearchLabel] {
        destinationPath(on: platform ?? .television)
    }

    public func destinationPath(on platform: Platform) -> [SettingsSearchLabel] {
        if platform != .television {
            if page == .theme { return [.localized("Appearance")] }
            if page == .musicPlayer { return [.localized("Appearance"), .localized("Music player")] }
            if id == "home-row-order" || id == "home-row-preset" || id == "home-filtering" {
                return SettingsSearchPage.homeFiltering.path(on: platform)
            }
        }
        return destinationPage(on: platform).path(on: platform)
            + (subtitlePage == .appearance ? [] : [.localized(subtitlePage.title)])
            + (skipKind.map { [.localized($0.settingsTitle)] } ?? [])
            + (qualityNetwork.map { [.localized($0.title)] } ?? [])
    }

    public func destinationPage(on platform: Platform) -> SettingsSearchPage {
        if platform != .television {
            if id == "library-tab-layout" { return .navigation }
            if id == "home-labels" { return .homeLabels }
        }
        return page
    }

    public var cardCaptionView: CardCaptionView? {
        guard anchorID.hasPrefix("card-label-view-") else { return nil }
        return CardCaptionView(rawValue: String(anchorID.dropFirst("card-label-view-".count)))
    }
}

/// Settings searches stay on device. Neither queries nor results belong in logs.
public struct SettingsSearchIndex {
    private struct Document {
        let entry: SettingsSearchEntry
        let title: String
        let labelWords: [String]
        let words: [String]
        let aliases: String
        let preferredQueries: Set<String>
    }
    private let documents: [Document]
    private let locale: Locale

    public init(entries: [SettingsSearchEntry], locale: Locale) {
        self.locale = locale
        documents = entries.map { entry in
            func resolve(_ resource: LocalizedStringResource) -> String {
                SettingsSearchLabel.localized(resource).resolved(locale: locale)
            }
            let title = Self.normalize(entry.title.resolved(locale: locale), locale: locale)
            let marker = entry.skipKind.map { resolve($0.settingsTitle) } ?? ""
            let aliases = Self.normalize(resolve(entry.keywords), locale: locale)
            let preferredQueries = entry.preferredQueries.map {
                Self.tokens(Self.normalize(resolve($0), locale: locale), locale: locale)
                    .filter { !Self.queryFillers.contains($0) }.joined(separator: " ")
            }
            let path = (
                entry.destinationPath(on: .phone) + entry.destinationPath(on: .television)
                    + (entry.contentCategory.map { [.localized($0.displayName)] } ?? [])
            ).map { $0.resolved(locale: locale) }.joined(separator: " ")
            return Document(
                entry: entry, title: title,
                labelWords: Self.tokens(title + " " + marker, locale: locale),
                words: Self.tokens(
                    ([title, aliases, path] + preferredQueries).joined(separator: " "), locale: locale
                ),
                aliases: aliases,
                preferredQueries: Set(preferredQueries)
            )
        }
    }

    public func results(for query: String) -> [SettingsSearchEntry] {
        let normalized = Self.normalize(String(query.prefix(256)), locale: locale)
        let words = Self.tokens(normalized, locale: locale).filter {
            !Self.queryFillers.contains($0)
        }
        guard !words.isEmpty else { return [] }
        let meaningfulQuery = words.joined(separator: " ")
        return documents.compactMap { document -> (SettingsSearchEntry, Int)? in
            let matches = words.map { word in
                document.words.map { Self.match(word, to: $0) }.max() ?? 0
            }
            guard matches.allSatisfy({ $0 > 0 }) else { return nil }
            var score = matches.reduce(0, +)
            if document.preferredQueries.contains(meaningfulQuery) { score += 1_100 }
            else if document.title == meaningfulQuery { score += 1_000 }
            else if document.title.hasPrefix(meaningfulQuery) { score += 800 }
            else if document.title.contains(meaningfulQuery) { score += 600 }
            else if document.aliases.contains(meaningfulQuery) { score += 400 }
            score += words.map { word in document.labelWords.map { Self.match(word, to: $0) }.max() ?? 0 }
                .reduce(0, +)
            if document.entry.page == .liveSubtitleStyle { score -= 1 }
            return (document.entry, score)
        }
        .sorted { lhs, rhs in
            lhs.1 == rhs.1 ? lhs.0.id < rhs.0.id : lhs.1 > rhs.1
        }
        .map(\.0)
    }

    private static let queryFillers: Set<String> = [
        "a", "an", "the", "i", "my", "me", "to", "for", "of", "is", "it",
        "how", "do", "does", "can", "could", "please", "want", "would", "like",
        "make", "setting", "settings"
    ]

    private static func normalize(_ text: String, locale: Locale) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: locale)
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }.joined(separator: " ")
    }

    private static func tokens(_ text: String, locale: Locale) -> [String] {
        normalize(text, locale: locale).split(separator: " ").map(String.init)
    }

    private static func match(_ query: String, to word: String) -> Int {
        if query == word { return 100 }
        if word.hasPrefix(query) { return 80 }
        guard query.count >= 4 else { return 0 }
        let limit = query.count >= 7 ? 2 : 1
        guard abs(query.count - word.count) <= limit else { return 0 }
        let source = Array(query), target = Array(word)
        var previous = Array(0...target.count)
        for (i, character) in source.enumerated() {
            var current = [i + 1]
            for (j, candidate) in target.enumerated() {
                current.append(min(
                    current[j] + 1, previous[j + 1] + 1,
                    previous[j] + (character == candidate ? 0 : 1)
                ))
            }
            if (current.min() ?? limit + 1) > limit { return 0 }
            previous = current
        }
        return (previous.last ?? limit + 1) <= limit ? 40 : 0
    }
}

public enum SettingsSearchCatalog {
    public static func circadianScheduleFallbacks(
        isEnabled: Bool, mode: NightShiftScheduleMode
    ) -> [String] {
        guard isEnabled else { return targets(on: .circadian) }
        return (mode == .solar ? [] : ["circadian-region"])
            + (mode == .manual ? [] : ["circadian-on", "circadian-off"])
            + (mode == .alwaysOn ? ["circadian-fade"] : [])
    }

    public static let entries: [SettingsSearchEntry] = baseEntries + baseEntries.filter {
        $0.page == .subtitleStyle && $0.subtitlePage != .dual && $0.id != "file-ass-override"
    }.map { entry in
        SettingsSearchEntry(
            "live-\(entry.id)", page: .liveSubtitleStyle, title: entry.title, keywords: entry.keywords,
            platform: entry.platform, minimumOSVersion: entry.minimumOSVersion,
            anchorID: entry.anchorID, subtitlePage: entry.subtitlePage
        )
    }

    public static var carouselHeroTargets: [String] {
        entries.filter {
            [.hero, .heroContent, .heroRatings, .heroDiscovery,
             .heroLibraries, .heroCollections].contains($0.page)
                && !$0.id.hasPrefix("showcase-") && $0.id != "home-layout"
        }.map(\.id)
    }

    public static func targets(on page: SettingsSearchPage) -> [String] {
        entries.filter { $0.page == page }.map(\.id)
    }

    private static let baseEntries: [SettingsSearchEntry] = [
        .init("disc-playback", page: .playback, title: "Disc playback",
              keywords: "blu-ray bdmv menu play video default"),
        .init("ask-before-resuming", page: .playback, title: "Ask to resume or start over",
              keywords: "continue watching restart beginning prompt confirmation resume playback"),
        .init("resume-rewind", page: .playback, title: "Rewind on resume",
              keywords: "resume rewind go back a few seconds recap where I left off"),
        .init("skip-backward", page: .playback, title: "Jump back",
              keywords: "rewind jump back seconds interval backward skip steps"),
        .init("skip-forward", page: .playback, title: "Jump forward",
              keywords: "fast forward jump ahead seconds interval forward skip steps"),
        .init("jump-without-showing-controls", page: .playback, title: "Jump without showing controls",
              keywords: "left right remote skip interval hide overlay transport", platform: .television),
        .init("auto-hide-controls", page: .playback, title: "Auto-hide controls",
              keywords: "hide player controls fade keep visible while playing paused",
              preferredQueries: ["hide player controls"]),
        .init("auto-hide-delay", page: .playback, title: "Auto-hide delay",
              keywords: "auto-hide controls after player controls idle delay timeout seconds fade timer play resume pause"),
        .init("show-controls-on-tap", page: .playback, title: "Show and hide controls by tapping the remote",
              keywords: "show controls on tap touch surface touchpad transport overlay click", platform: .television),
        .init("version-selection", page: .playback, title: "Version selection",
              keywords: "choose select version edition video file quality ask automatically multiple versions"),
        .init("version-display", page: .playback, title: "Version display",
              keywords: "server formatting filename file name standard badges versions"),
        .init("remember-series-version", page: .playback, title: "Remember series version choices",
              keywords: "remember edition file choice episodes"),
        .init("autoplay-next-episode", page: .playback, title: "Autoplay next episode",
              keywords: "automatically start play next episode binge stop after each episode continuous playback"),
        .init("autoplay-next-playlist", page: .playback, title: "Autoplay next playlist item",
              keywords: "automatically start play next video playlist continuous playback"),
        .init("player-tab-chapters", page: .playerTabs, title: "Chapters",
              keywords: "player tabs show hide chapters scenes navigation"),
        .init("player-tab-cast", page: .playerTabs, title: .localized(PlayerOptionalTab.cast.title),
              keywords: "player tabs show hide cast actors people"),
        .init("player-tab-episodes", page: .playerTabs, title: "Episodes",
              keywords: "player tabs show hide episodes season series navigation"),
        .init("player-tab-playlist", page: .playerTabs, title: "Playlist",
              keywords: "player tabs show hide playlist queue navigation"),
        .init("continue-watching-in-player", page: .playerTabs, title: .localized(PlayerOptionalTab.continueWatching.title),
              keywords: "player tabs show hide continue watching switch title resume another movie show"),
        .init("show-up-next-card", page: .playback, title: "Show Up Next card",
              keywords: "next video episode playlist popup end credits"),
        .init("audio-language", page: .playback, title: "Preferred audio language",
              keywords: "spoken language original dubbed dubbing voices movies anime"),
        .init("remember-audio", page: .playback, title: "Remember audio per series",
              keywords: "remember sound track language episodes commentary mix surround stereo"),
        .init("lossless-audio", page: .playback, title: "Prefer lossless audio",
              keywords: "sound surround compressed HDMI ARC receiver audio compatibility"),
        .init("hdmi-audio-passthrough", page: .playback, title: "HDMI audio passthrough",
              keywords: "experimental test speakers surround pass through bitstream receiver lossless AC-3 E-AC-3 DTS DTS-HD TrueHD",
              platform: .television),
        .init("identify-songs", page: .playback, title: "Identify songs",
              keywords: "shazam music song soundtrack what song is playing apple music"),
        .init("read-ahead", page: .playback, title: "Video buffer",
              keywords: "buffering streaming cache ahead slow network stuttering loading memory"),
        .init("video-upscaling", page: .playback, title: "Video upscaling",
              keywords: "picture resolution SDR automatic standard animation anime4k super resolution metalfx"),
        .init("dolby-vision-profile7", page: .playback, title: "Dolby Vision Profile 7",
              keywords: "picture P7 FEL curves MEL Standard HDR10 UHD Blu-ray"),
        .init("hdr10-plus-conversion", page: .playback, title: "Convert HDR10+ to Dolby Vision",
              keywords: "picture HDR10 plus dynamic range conversion"),
        .init("live-buffer", page: .playback, title: "Live TV buffer",
              keywords: "live channel buffering cache ahead slow network memory"),
        .init("local-live-rewind", page: .playback, title: "Local live rewind",
              keywords: "iptv channel pause rewind timeshift dvr temporary storage"),
        .init("skip-intros", page: .playback, title: "Skip intros, credits & more",
              keywords: "opening ending credits recap automatically skip intro markers"),
        .init("cinema-previews", page: .heroTrailers, title: CinemaPreviewSettings.title,
              keywords: "cinema trailers intros pre-roll pre-rolls server before movies episodes watched libraries order", requiresAdultProfile: true),
        .init("seek-without-pausing", page: .playback, title: "Seek without pausing",
              keywords: "scrub swipe accidentally jump timeline pause seeking"),
        .init("background-audio", page: .playback, title: "Background Audio",
              keywords: "keep sound playing locked screen other apps background playback", platform: .mobile),
        .init("player-orientation", page: .playback, title: "Player orientation",
              keywords: "rotate rotation landscape lock portrait screen orientation", platform: .phone),
        .init("volume-brightness", page: .playback, title: "Volume and brightness gestures",
              keywords: "swipe sound louder quieter dim bright screen gestures gesture control", platform: .mobile),
        .init("automatic-pip", page: .playback, title: "Automatic Picture in Picture",
              keywords: "start pip automatically floating window small video leave app home swipe background", platform: .mobile),
        .init("display-fades", page: .playback, title: "Fade on display changes",
              keywords: "black screen HDR dynamic range frame rate transition", platform: .television),
        .init("subtitle-default", page: .subtitles, title: "Show subtitles",
              keywords: "captions turn on off forced foreign dialogue movies anime"),
        .init("subtitle-language", page: .subtitles, title: "Subtitle language",
              keywords: "captions translation preferred language"),
        .init("subtitle-sdh", page: .subtitles, title: "SDH subtitles",
              keywords: "deaf hearing impaired closed captions sound descriptions accessibility"),
        .init("subtitle-remember", page: .subtitles, title: "Remember subtitles per series",
              keywords: "remember captions language track episodes"),
        .init("live-subtitle-style", page: .subtitles, title: "Use a separate style for Live TV",
              keywords: "live television channel captions appearance different"),
        .init("subtitle-size", page: .subtitleStyle, title: "Subtitle size",
              keywords: "make subtitles bigger larger smaller captions text size hard to read"),
        .init("subtitle-font", page: .subtitleStyle, title: "Subtitle font",
              keywords: "captions typeface lettering font family"),
        .init("subtitle-color", page: .subtitleStyle, title: "Subtitle color",
              keywords: "captions text colour yellow white"),
        .init("subtitle-reference", page: .subtitleStyle, title: "Position",
              keywords: "subtitles captions bottom of screen bottom of video picture black bars letterbox",
              preferredQueries: SubtitleStyle.PositionReference.allCases.map(\.displayName)),
        .init("subtitle-position", page: .subtitleStyle, title: "Vertical offset",
              keywords: "captions move up down vertical placement position on screen bottom top"),
        .init("subtitle-avoid-controls", page: .subtitleStyle, title: SubtitleStyle.controlAvoidanceTitle,
              keywords: "subtitles captions automatic movement move position playback controls progress bar play button overlap"),
        .init("theme", page: .theme, title: "Theme",
              keywords: "dark light mode appearance background colors colours"),
        .init("plozz-logo", page: .theme, title: "Plozz logo",
              keywords: "app icon home screen mascot classic branding"),
        .init("gradient-backgrounds", page: .theme, title: "Gradient Backgrounds",
              keywords: "background colors colours flat gradient"),
        .init("liquid-glass", page: .theme, title: "Liquid Glass",
              keywords: "transparency transparent opaque glass readable reduce effects"),
        .init("card-labels", page: .cards, title: "Labels",
              keywords: "show hide card titles names captions under posters show poster titles"),
        .init("watch-indicators", page: .cards, title: "Watch indicators",
              keywords: "watched unwatched checkmark badge status finished"),
        .init("episode-count", page: .cards, title: "Show unwatched episode count",
              keywords: "remaining episodes number badge count"),
        .init("progress-bars", page: .cards, title: "Show progress bars",
              keywords: "watched playback progress bar line card poster"),
        .init("card-style", page: .cards, title: "Style",
              keywords: "cards posters corners rounded square shape appearance"),
        .init("display-size", page: .cards, title: "Display Size",
              keywords: "make cards posters bigger larger smaller grid columns spacing scale"),
        .init("card-focus", page: .cards, title: "Focus",
              keywords: "selected card highlight zoom lift outline remote", platform: .television),
        .init("circadian", page: .circadian, title: "Circadian Mode",
              keywords: "night shift warm screen blue light evening night mode"),
        .init("content-ratings", page: .allScreens, title: "Show content ratings",
              keywords: "age classification badges parental PG movie rating"),
        .init("spoilers", page: .allScreens, title: "Protect unwatched episodes",
              keywords: "hide spoilers blur thumbnails unwatched episodes plot"),
        .init("hide-ratings", page: .allScreens, title: "Hide ratings until watched",
              keywords: "spoiler review scores blur hide ratings"),
        .init("navigation-layout", page: .navigation, title: "App navigation",
              keywords: "navigation tabs sidebar top bar rail menu layout", platform: .television),
        .init("navigation-order", page: .navigation, title: "Hide or Reorder Navigation",
              keywords: "move rearrange tabs libraries navigation menu order hide"),
        .init("discover-in-search", page: .searchScreen, title: "Show Discover in Search",
              keywords: "discover trending popular upcoming browse search hide"),
        .init("hero-enabled", page: .hero, title: "Show hero",
              keywords: "home hero carousel spotlight banner featured showcase enable disable turn on off hide",
              preferredQueries: ["hero", "home banner", "spotlight"]),
        .init("detail-background", page: .heroTrailers, title: "Autoplay on detail pages",
              keywords: "movie show details hero trailer theme music behind artwork detail background"),
        .init("detail-size", page: .detail, title: "Logo & text size",
              keywords: "movie show details title logo synopsis description bigger larger smaller"),
        .init("detail-ratings", page: .detail, title: "Show ratings",
              keywords: "movie show ratings review scores reviews stars external"),
        .init("detail-age", page: .detail, title: "Show Common Sense age",
              keywords: "movie show family guidance recommended age children appropriate"),
        .init("detail-seasons", page: .detail, title: "Season picker",
              keywords: "tv shows series seasons episodes tabs buttons dropdown menu adaptive layout", platform: .mobile),
        .init("live-start", page: .liveTV, title: "Live TV opens to",
              keywords: "start live channel guide categories default screen", platform: .mobile),
        .init("channel-order", page: .liveTV, title: "Channel order",
              keywords: "sort channels alphabetically name number order"),
        .init("channel-filter-style", page: .liveTV, title: "Filter channels by",
              keywords: "smart guides favourite favorite filters provider groups categories playlist group-title", platform: .television),
        .init("live-tv-my-channels", page: .liveTV, title: "My Channels",
              keywords: "live tv lineup countries languages categories channels", platform: .television,
              preferredQueries: ["my channels", "set up my channels"]),
        .init("guide-display", page: .liveTV, title: "Show channels as",
              keywords: "channel list grid guide epg no guide layout view display", platform: .television),
        .init("combine-duplicates", page: .liveTV, title: "Combine duplicate channels",
              keywords: "duplicate channels merge dedupe providers playlists combine backup quality", platform: .television),
        .init("live-auto-preview", page: .liveTV, title: "Live previews",
              keywords: "auto preview behind guide top right corner off browsing channels", platform: .television),
        .init("live-stream-format", page: .liveTV, title: "Live stream format",
              keywords: "live television IPTV Xtream HLS MPEG TS stream format", platform: .television),
        .init("guide-density", page: .liveTV, title: "Guide density",
              keywords: "dense compact smaller text two lines programme program titles", platform: .television),
        .init("guide-wallpaper", page: .liveTV, title: "Guide wallpaper",
              keywords: "background backdrop picture color colour rotate aurora idle nothing playing", platform: .television),
        .init("schedules-direct", page: .liveTV, title: .verbatim("Schedules Direct"),
              keywords: "live television guide data EPG XMLTV lineup sync", platform: .television),
        .init("live-clean-channel-names", page: .liveTV, title: "Clean channel names",
              keywords: "iptv names cleanup decorations spacing region quality labels", platform: .mobile),
        .init("guide-preferences", page: .liveTV, title: "Guide preferences",
              keywords: "channel preview recently watched guide", platform: .mobile),
        .init("channel-visibility", page: .liveTV, title: "Channel visibility",
              keywords: "hide channels hidden", platform: .mobile),
        .init("language", page: .language, title: "Language",
              keywords: "app interface translation language change menus")
    ] + homeEntries + additionalEntries + familyEntries

    private static let familyEntries: [SettingsSearchEntry] =
        SettingsSearchQualityNetwork.allCases.flatMap { network in
            [
                SettingsSearchEntry(
                    "quality-custom-height-\(network.rawValue)", page: .streamingAdvanced,
                    title: "Maximum resolution", keywords: "custom streaming quality resolution limit height",
                    anchorID: "quality-custom-height", qualityNetwork: network
                ),
                SettingsSearchEntry(
                    "quality-custom-bitrate-\(network.rawValue)", page: .streamingAdvanced,
                    title: "Total bitrate (Kbps)", keywords: "custom streaming quality bitrate bandwidth data limit",
                    anchorID: "quality-custom-bitrate", qualityNetwork: network
                )
            ]
        } + CardCaptionView.customizableCases.map { view in
            SettingsSearchEntry(
                "card-label-view-\(view.rawValue)",
                page: [.home, .homeLibraries, .continueWatching].contains(view) ? .homeLabels : .cardLabels,
                title: view.displayName, keywords: "card labels captions titles names text under posters show hide"
            )
        } + ArtworkArea.allCases.map { area in
            SettingsSearchEntry(
                "artwork-view-\(area.rawValue)", page: .artwork, title: area.displayName,
                keywords: "artwork posters background backdrop logo local server library online metadata providers",
                platform: [.topShelf, .music, .recommendedHero].contains(area)
                    ? .television : area == .downloads ? .mobile : nil
            )
        } + SubtitleContentCategory.allCases.filter { $0 != .other }.flatMap { category in
            [
                SettingsSearchEntry(
                    "audio-language-\(category.rawValue)", page: .playback, title: category.displayName,
                    keywords: "preferred audio language spoken voices dub dubbing original",
                    contentCategory: category
                ),
                SettingsSearchEntry(
                    "subtitle-default-\(category.rawValue)", page: .subtitles, title: category.displayName,
                    keywords: "subtitle captions show forced foreign language separate",
                    contentCategory: category
                )
            ]
        } + skipCategories.map { category in
            SettingsSearchEntry(
                "skip-content-\(category.rawValue)", page: .skipMarkers, title: category.displayName,
                keywords: "enable skip intros credits markers movies shows anime",
                contentCategory: category
            )
        } + MediaSegment.Kind.skippable.flatMap { kind in
            skipCategories.flatMap { category in
                [
                    SettingsSearchEntry(
                        "skip-rule-\(kind.rawValue)-\(category.rawValue)", page: .skipMarkers,
                        title: category.displayName, keywords: "skip behavior automatically instant manual disabled default",
                        skipKind: kind, contentCategory: category
                    ),
                    SettingsSearchEntry(
                        "skip-rule-\(kind.rawValue)-\(category.rawValue)-delay", page: .skipMarkers,
                        title: "Skip after", keywords: "skip delay seconds countdown wait duration",
                        skipKind: kind, contentCategory: category
                    )
                ]
            }
        }

    private static var skipCategories: [SubtitleContentCategory] {
        #if os(macOS)
        SubtitleContentCategory.allCases
        #else
        SubtitleContentCategory.allCases.filter { $0 != .other }
        #endif
    }

    private static let homeEntries: [SettingsSearchEntry] = [
        .init("home-layout", page: .homeRowStyle, title: "Row style",
              keywords: "home layout classic showcase rows shelves", platform: .television),
        .init("home-row-style", page: .home, title: "Row style",
              keywords: "home layout classic showcase rows shelves", platform: .television),
        .init("hero-logo-size", page: .hero, title: "Logo size",
              keywords: "hero banner title logo bigger smaller"),
        .init("hero-text-size", page: .hero, title: "Text size",
              keywords: "hero synopsis description font bigger smaller"),
        .init("hero-items", page: .hero, title: "Items to show",
              keywords: "hero carousel banner number count limit"),
        .init("hero-auto-advance", page: .hero, title: "Advance automatically",
              keywords: "hero carousel banner rotate rotation timer slideshow"),
        .init("hero-advance-seconds", page: .hero, title: "Seconds per item",
              keywords: "hero carousel banner rotation timer delay interval speed duration"),
        .init("hero-ratings", page: .heroRatings, title: "Show ratings",
              keywords: "hero review scores stars ratings"),
        .init("hero-age", page: .heroRatings, title: "Show Common Sense age",
              keywords: "hero family guidance children recommended age"),
        .init("hero-rating-count", page: .heroRatings, title: "Rating sources",
              keywords: "hero review scores providers IMDb TMDB anime"),
        .init("trailer-sources", page: .heroTrailers, title: "Trailer sources",
              keywords: "trailers music youtube server only off disable manual button sources"),
        .init("hero-trailers", page: .heroTrailers, title: "Autoplay in Home hero",
              keywords: "hero background video preview motion autoplay on home trailer"),
        .init("hero-trailers-muted", page: .heroTrailers, title: "Start muted",
              keywords: "hero trailer sound audio silent background"),
        .init("hero-content", page: .hero, title: "Hero content sources",
              keywords: "hero banner carousel choose featured titles movies shows"),
        .init("hero-watchlist-rotation", page: .heroContent, title: "Prefer less recently shown Watchlist items",
              keywords: "hero watchlist fresh unseen rotation shuffle variety"),
        .init("hero-provider-labels", page: .heroDiscovery, title: "Show provider labels",
              keywords: "discovery recommendations provider name badges", requiresAdultProfile: true),
        .init("hero-all-libraries", page: .heroLibraries, title: "All libraries on Home",
              keywords: "hero random libraries select include movies shows"),
        .init("hero-choose-libraries", page: .heroContent, title: "Choose libraries",
              keywords: "hero random library sources choose include exclude"),
        .init("hero-choose-collections", page: .heroContent, title: "Choose collections",
              keywords: "hero collections playlists selected titles"),
        .init("showcase-logo-size", page: .homeRowStyle, title: "Logo size",
              keywords: "showcase spotlight title logo bigger smaller", platform: .television),
        .init("showcase-text-size", page: .homeRowStyle, title: "Text size",
              keywords: "showcase spotlight synopsis description font bigger smaller", platform: .television),
        .init("showcase-ratings", page: .homeRowStyle, title: "Show ratings",
              keywords: "showcase row review scores stars ratings", platform: .television),
        .init("showcase-age", page: .homeRowStyle, title: "Show Common Sense age",
              keywords: "showcase row family guidance children recommended age", platform: .television),
        .init("showcase-rating-count", page: .homeRowStyle, title: "Rating sources",
              keywords: "showcase row review scores providers IMDb TMDB anime", platform: .television),
        .init("showcase-discovery-row", page: .homeRowStyle, title: "Discovery row",
              keywords: "showcase discover recommendations suggestions", platform: .television,
              requiresAdultProfile: true),
        .init("home-rows", page: .home, title: "Rows",
              keywords: "home shelves hubs sections rearrange order hide show customization",
              preferredQueries: ["customize home", "edit home"]),
        .init("home-row-add", page: .homeRows, title: "Add row",
              keywords: "home shelves hubs sections collections create restore hidden rows"),
        .init("home-row-order", page: .homeRows, title: "Shuffle rows",
              keywords: "home daily random manual row order pin unpin pinned rows", preferredQueries: ["row order"]),
        .init("home-labels", page: .home, title: "Card labels",
              keywords: "home cards captions titles names posters thumbnails"),
        .init("home-filtering", page: .home, title: "Filtering",
              keywords: "home hide watched completed finished"),
        .init("home-hide-watched-recently-added", page: .homeFiltering, title: "Recently Added",
              keywords: "hide watched recently added home rows"),
        .init("hero-hide-watched", page: .homeFiltering, title: "Hero & discovery",
              keywords: "hide watched completed finished hero discovery"),
        .init("home-row-preset", page: .homeRows, title: "Row preset",
              keywords: "home rows shelves hubs sections reset standard customize"),
        .init("home-row-arrangement", page: .homeRows, title: "Home rows",
              keywords: "add remove reorder rearrange move hide show home shelves hubs sections collections"),
        .init("continue-artwork-layout", page: .continueWatching, title: "Artwork choices",
              keywords: "continue watching thumbnail poster landscape portrait series artwork logo"),
        .init("continue-playback-details", page: .continueWatching, title: "Playback details",
              keywords: "continue watching duration remaining time progress"),
        .init("continue-labels", page: .continueWatching, title: "Labels",
              keywords: "continue watching title captions episode name number"),
        .init("continue-next-up", page: .continueWatching, title: "Include Next Up",
              keywords: "merge combine continue watching next up next episode"),
        .init("continue-action", page: .continueWatching, title: "When selecting an item",
              keywords: "continue watching tap click center button play details resume")
    ] + HeroSourceKind.allCases.map { source in
        .init("hero-source-\(source.rawValue)", page: .heroContent, title: source.displayName,
              keywords: "hero banner carousel featured content source include exclude enable disable",
              requiresAdultProfile: source == .featured)
    } + HeroDiscoverySource.allCases.map { source in
        .init("hero-discovery-\(source.rawValue)", page: .heroDiscovery, title: .verbatim(source.displayName),
              keywords: "discovery suggestions recommendations provider enable disable",
              requiresAdultProfile: true)
    }

    public static func entry(id: String) -> SettingsSearchEntry? {
        entries.first { $0.id == id }
    }

    public static func entries(
        on platform: SettingsSearchEntry.Platform,
        osVersion: Int = ProcessInfo.processInfo.operatingSystemVersion.majorVersion, isKids: Bool = false,
        featureFlags: RuntimeFeatureFlags = .buildDefault, releaseChannel: AppReleaseChannel = .current
    ) -> [SettingsSearchEntry] {
        entries.filter {
            $0.isAvailable(on: platform, osVersion: osVersion, isKids: isKids,
                           featureFlags: featureFlags, releaseChannel: releaseChannel)
        }
    }
}
