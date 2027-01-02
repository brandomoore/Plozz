import Foundation

public struct CommunityInsightsSetting: Sendable {
    public struct Devices: OptionSet, Sendable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }
        public static let tv = Self(rawValue: 1)
        public static let phone = Self(rawValue: 2)
        public static let tablet = Self(rawValue: 4)
        public static let mac = Self(rawValue: 8)
        public static let mobile: Self = [.phone, .tablet]
        public static let all: Self = [.tv, .mobile, .mac]
    }

    public let id: String
    public let devices: Devices
    let choices: [String]
    let choice: String?
    let isChanged: Bool

    public var name: String? {
        if let choice, choices.contains(choice) { return "\(id)=\(choice)" }
        return isChanged ? id : nil
    }

    public static func changed(_ id: String, _ isChanged: Bool, on devices: Devices = .all) -> Self {
        Self(id: id, devices: devices, choices: [], choice: nil, isChanged: isChanged)
    }

    public static func choice(_ id: String, _ choice: String?, of choices: [String], on devices: Devices = .all) -> Self {
        Self(id: id, devices: devices, choices: choices, choice: choice, isChanged: false)
    }

    static func choice<Value: RawRepresentable & CaseIterable>(
        _ id: String, _ value: Value, on devices: Devices = .all
    ) -> Self where Value.RawValue == String {
        choice(id, value.rawValue, of: Value.allCases.map(\.rawValue), on: devices)
    }

    static func seconds<Value: RawRepresentable & CaseIterable>(
        _ id: String, _ value: Value, on devices: Devices = .all
    ) -> Self where Value.RawValue == Int {
        choice(id, "\(value.rawValue)", of: Value.allCases.map { "\($0.rawValue)" }, on: devices)
    }
}

private struct Comparison<Settings> {
    let current: Settings
    let standard: Settings

    func callAsFunction<Value: Equatable>(
        _ id: String, _ value: KeyPath<Settings, Value>, on devices: CommunityInsightsSetting.Devices = .all
    ) -> CommunityInsightsSetting {
        .changed(id, current[keyPath: value] != standard[keyPath: value], on: devices)
    }
}

@MainActor
extension CommunityInsightsSetting {
    static func all(
        defaults: UserDefaults, namespace: String?, watchedLiveTV: Bool, iconName: String?
    ) -> [Self] {
        appearance(defaults, namespace, iconName: iconName) + home(defaults, namespace) + details(defaults, namespace)
            + playback(defaults, namespace) + subtitles(defaults, namespace)
            + liveTV(defaults, namespace, watched: watchedLiveTV) + app(defaults, namespace)
    }

    private static func appearance(_ defaults: UserDefaults, _ namespace: String?, iconName: String?) -> [Self] {
        let theme = ThemeSettingsStore(defaults: defaults, namespace: namespace)
        let navigation = NavigationStyleSettingsStore(defaults: defaults, namespace: namespace)
        let indicators = WatchStatusIndicatorSettingsStore(defaults: defaults, namespace: namespace)
        let captions = CardCaptionSettingsStore(defaults: defaults, namespace: namespace).load()
        let artwork = ArtworkSettingsStore(defaults: defaults, namespace: namespace).load()
        let music = MusicPlayerSettingsStore(defaults: defaults, namespace: namespace)
        let circadian = Comparison(
            current: NightShiftSettingsStore(defaults: defaults, namespace: namespace).load(), standard: .default
        )
        return [
            .choice("theme", theme.load()),
            .choice("plozz-logo", (iconName.flatMap(PlozzLogoChoice.init) ?? .standard).rawValue.lowercased(),
                    of: PlozzLogoChoice.allCases.map { $0.rawValue.lowercased() }, on: [.tv, .mobile]),
            .changed("gradient-backgrounds", !theme.loadGradientEnabled()),
            .choice("liquid-glass", TransparencyPreferenceStore(defaults: defaults, namespace: namespace).load()),
            .choice("display-size", UIDensitySettingsStore(defaults: defaults, namespace: namespace).load()),
            .choice("card-style", CardStyleSettingsStore(defaults: defaults, namespace: namespace).load()),
            .choice("card-focus", CardFocusStyleSettingsStore(defaults: defaults, namespace: namespace).load(), on: .tv),
            .choice("card-labels", captions.selectedPreset?.rawValue ?? "custom",
                    of: CardCaptionPreference.allCases.map(\.rawValue) + ["custom"]),
            .choice("watch-indicators", indicators.load()),
            .changed("watch-indicator-color", indicators.loadColor() != .white),
            .changed("episode-count", !indicators.loadShowsUnwatchedEpisodeCount()),
            .changed("episode-count-style", indicators.loadEpisodeCountStyle() != .default),
            .changed("progress-bars", !indicators.loadShowsProgressBars()),
            .choice("artwork-preset", artwork.selectedPreset?.rawValue ?? "custom",
                    of: ArtworkPreference.allCases.map(\.rawValue) + ["custom"]),
            .changed("plain-text-titles", artwork.usesPlainTextTitles),
            .changed("personal-video-previews", !artwork.generatesVideoPreviews),
            .choice("navigation-layout", navigation.load(), on: .tv),
            .changed("prevent-exit", navigation.loadPreventsAccidentalExit(), on: .tv),
            .changed("discover-in-search", !navigation.loadShowsDiscoverInSearch()),
            .changed("navigation-order",
                     NavigationLibraryLayoutStore(defaults: defaults, namespace: namespace).load() != .default),
            .choice("music-style", music.loadAppearance()),
            .changed("music-track-details", music.loadShowTrackDetails(), on: .tv),
            circadian("circadian", \.isEnabled),
            circadian("circadian-mode-tv", \.scheduleMode, on: .tv),
            circadian("circadian-schedule-mobile", \.scheduleMode, on: [.mobile, .mac]),
            circadian("circadian-warmth", \.warmth),
            circadian("circadian-dimness", \.dimness),
            circadian("circadian-fade", \.fadeMinutes),
        ]
    }

    private static func home(_ defaults: UserDefaults, _ namespace: String?) -> [Self] {
        let current = HeroSettingsStore(defaults: defaults, namespace: namespace).load()
        let hero = Comparison(current: current, standard: .default)
        let background = HeroBackgroundSettingsStore(defaults: defaults, namespace: namespace).load()
        let trailers = Comparison(current: background, standard: .default)
        let music = Comparison(
            current: ThemeMusicSettingsStore(defaults: defaults, namespace: namespace).load(), standard: .default
        )
        let visibility = HomeLibraryVisibilityStore(defaults: defaults, namespace: namespace).load()
        let rows = Comparison(current: visibility, standard: .default)
        let libraries = Comparison(
            current: LibraryPresentationSettingsStore(defaults: defaults, namespace: namespace).load(), standard: .default
        )
        let shelf = Comparison(current: TopShelfSettingsModel(defaults: defaults).settings, standard: .default)
        return [
            .choice("home-layout", current.style == .followsFocus || current.isActive ? current.style.rawValue : "off",
                    of: HeroStyle.allCases.map(\.rawValue) + ["off"], on: .tv),
            .changed("hero-enabled", !current.isActive, on: [.mobile, .mac]),
            hero("hero-content", \.sources),
            hero("hero-items", \.maxItems),
            hero("hero-auto-advance", \.autoAdvance),
            hero("hero-advance-seconds", \.autoAdvanceSeconds),
            hero("hero-logo-size", \.logoSize),
            hero("hero-text-size", \.textSize),
            hero("hero-ratings", \.showsRatings),
            hero("hero-age", \.ratingPreferences.showsHeaderFamilyGuidance),
            hero("hero-rating-count", \.ratingPreferences.ratingLayout),
            hero("hero-provider-labels", \.showsDiscoverySources),
            hero("hero-watchlist-rotation", \.watchlistDiscoveryEnabled),
            hero("hero-hide-watched", \.hideWatched),
            hero("showcase-logo-size", \.showcaseLogoSize, on: .tv),
            hero("showcase-text-size", \.showcaseTextSize, on: .tv),
            hero("showcase-discovery-row", \.showsDiscoverRow, on: .tv),
            .choice("trailer-sources", background.trailerSources),
            .choice("detail-background", background.detailMode),
            trailers("hero-trailers", \.homeTrailerEnabled),
            trailers("hero-trailers-muted", \.homeTrailerMuted),
            trailers("detail-trailer-muted", \.detailTrailerMuted),
            trailers("trailer-volume", \.trailerVolume),
            music("theme-music-volume", \.volume),
            .choice("home-row-preset", visibility.rowCustomization?.defaults.rawValue
                        ?? HomeRowCustomization.Defaults.legacy.rawValue,
                    of: HomeRowCustomization.Defaults.allCases.map(\.rawValue)),
            rows("home-hide-watched-recently-added", \.hideWatchedRecentlyAdded),
            .choice("continue-artwork-layout", visibility.continueWatchingLayout),
            .choice("continue-playback-details", visibility.continueWatchingPlaybackDetails),
            .choice("continue-action", visibility.continueWatchingAction),
            rows("continue-next-up", \.mergeNextUpIntoContinueWatching),
            libraries("library-tab-layout", \.navigation, on: [.tv, .mobile]),
            libraries("library-covers", \.collectionCoverLayouts, on: [.tv, .mobile]),
            libraries("recommended-row-layout", \.recommendedRows, on: [.tv, .mobile]),
            libraries("recommended-logo-size", \.logoSize, on: .tv),
            libraries("recommended-text-size", \.textSize, on: .tv),
            shelf("top-shelf-enabled", \.isEnabled, on: .tv),
            shelf("top-shelf-style", \.usesFullScreen, on: .tv),
            shelf("top-shelf-continue", \.continueWatchingItems, on: .tv),
            shelf("top-shelf-recent", \.recentlyAddedItems, on: .tv),
        ]
    }

    private static func details(_ defaults: UserDefaults, _ namespace: String?) -> [Self] {
        let current = DetailPageSettingsStore(defaults: defaults, namespace: namespace).load()
        let detail = Comparison(current: current, standard: .default)
        let spoilers = Comparison(
            current: SpoilerSettingsStore(defaults: defaults, namespace: namespace).load(), standard: .default
        )
        return [
            .choice("detail-seasons", current.seasonPickerStyle, on: [.mobile, .mac]),
            detail("detail-logo-size", \.logoSize),
            detail("detail-text-size", \.textSize),
            detail("detail-ratings", \.showsHeaderRatings),
            detail("detail-age", \.showsHeaderFamilyGuidance),
            detail("detail-rating-count", \.ratingLayout),
            .changed("content-ratings", !ContentRatingSettingsStore(defaults: defaults, namespace: namespace).load()),
            spoilers("spoilers", \.isEnabled),
            spoilers("spoiler-treatment", \.mode),
            spoilers("hide-ratings", \.hideRatingsUntilWatched),
        ]
    }

    private static func playback(_ defaults: UserDefaults, _ namespace: String?) -> [Self] {
        let current = PlaybackSettingsStore(defaults: defaults, namespace: namespace).load()
        let player = Comparison(current: current, standard: .default)
        let qualities = StreamingQuality.allCases.compactMap(\.insightsName) + ["custom"]
        let zoom: KeyPath<PlaybackSettings, VideoZoomPreference> = switch CommunityInsights.device {
        case .tv: \.videoZoom.television
        case .tablet: \.videoZoom.tablet
        default: \.videoZoom.phone
        }
        #if os(tvOS)
        let passesAudioThrough = HDMIAudioPassthrough.load(defaults: defaults) != .off
        #else
        let passesAudioThrough = false
        #endif
        return [
            .choice("skip-intros", current.skipMarkersEnabled ? current.skipIntros : .off),
            .changed("skip-rules", !current.skipModeOverrides.isEmpty || !current.skipMarkerRules.isEmpty
                     || current.skipContentCategories != PlaybackSettings.default.skipContentCategories),
            player("community-markers", \.useCommunityMarkers),
            .seconds("skip-backward", current.skipBackwardInterval),
            .seconds("skip-forward", current.skipForwardInterval),
            .seconds("resume-rewind", current.resumeRewindInterval),
            player("ask-before-resuming", \.askBeforeResuming),
            player("autoplay-next-episode", \.autoPlayNextEpisode),
            player("autoplay-next-playlist", \.autoPlayNextPlaylistItem),
            player("show-up-next-card", \.showUpNextCard),
            player("up-next-lead", \.upNextLeadSeconds),
            player("cinema-previews", \.cinemaPreviews.source),
            player("seek-without-pausing", \.seekWithoutPausing),
            player("jump-without-showing-controls", \.jumpWithoutShowingControls, on: .tv),
            player("show-controls-on-tap", \.showsControlsOnTap, on: .tv),
            .choice("auto-hide-controls", current.controlsAutoHide),
            .changed("auto-hide-delay", PlaybackControlsDelay.seconds(after: .initialPresentation, in: defaults)
                     != PlaybackControlsInactivity.defaultGrace),
            player("player-tab-chapters", \.chaptersInPlayer),
            player("player-tab-cast", \.castInPlayer),
            player("player-tab-episodes", \.episodesInPlayer),
            player("player-tab-playlist", \.playlistInPlayer),
            player("continue-watching-in-player", \.continueWatchingInPlayer),
            .choice("external-player", current.externalPlayer.player == .builtIn ? "builtIn" : "other",
                    of: ["builtIn", "other"], on: [.mobile, .mac]),
            .choice("player-orientation", current.orientation, on: .phone),
            player("background-audio", \.backgroundAudio, on: .mobile),
            player("automatic-pip", \.automaticPictureInPicture, on: .mobile),
            player("volume-brightness", \.volumeBrightnessGestures, on: .mobile),
            player("default-video-zoom", zoom, on: [.tv, .mobile]),
            player("fade-hdr", \.fadeOnDynamicRangeChange, on: .tv),
            player("fade-frame-rate", \.fadeOnFrameRateChange, on: .tv),
            player("disc-playback", \.discPlayback, on: [.tv, .mobile]),
            player("version-selection", \.versionSelectionMode),
            player("version-display", \.useServerVersionFormatting),
            player("remember-series-version", \.rememberVersionPerSeries),
            player("remember-audio", \.rememberAudioTrackPerSeries),
            .changed("audio-separate",
                     !AudioPolicyStore(defaults: defaults, namespace: namespace).overrides().isEmpty),
            player("identify-songs", \.identifySongs),
            .changed("lossless-audio", LosslessAudioSettingsStore(defaults: defaults).load()
                     != LosslessAudioSettingsStore.defaultEnabled),
            .changed("hdmi-audio-passthrough", passesAudioThrough, on: .tv),
            .choice("video-upscaling", current.videoUpscaling),
            .choice("dolby-vision-profile7", current.dolbyVisionProfile7),
            .changed("hdr10-plus-conversion", defaults.bool(forKey: HDR10PlusConversion.storageKey)),
            .choice("read-ahead", PlaybackReadAheadStore(defaults: defaults).load()),
            .choice("quality-local", current.streaming.local.insightsName, of: qualities, on: [.mobile, .mac]),
            .choice("quality-remote", current.streaming.remote.insightsName, of: qualities, on: [.mobile, .mac]),
            .choice("quality-cellular", current.streaming.cellular.insightsName, of: qualities, on: .mobile),
            player("quality-codec", \.streaming.codec, on: [.mobile, .mac]),
            player("quality-force", \.streaming.forceTranscoding, on: [.mobile, .mac]),
            player("tracker-only-watch-history", \.trackerOnlyWatchHistory),
            player("cross-server-watch-sync", \.syncWatchAcrossServers),
        ]
    }

    private static func subtitles(_ defaults: UserDefaults, _ namespace: String?) -> [Self] {
        let current = SubtitleBehaviorStore(defaults: defaults, namespace: namespace).load()
        let behavior = Comparison(current: current, standard: .default)
        let preferences = SubtitleStyleStore(defaults: defaults, namespace: namespace).load()
        let isCustom = !preferences.base.followsSystemStyle
        let base = isCustom ? preferences.base : .default
        let style = Comparison(current: base, standard: .default)
        let size = base.fontScale == 1 ? "standard" : base.fontScale < 1 ? "smaller" : "larger"
        return [
            .choice("subtitle-default", current.subtitleMode),
            .changed("subtitle-separate",
                     !SubtitlePolicyStore(defaults: defaults, namespace: namespace).overrides().isEmpty),
            behavior("subtitle-sdh", \.hearingImpairedPreference),
            behavior("subtitle-forced-search", \.forcedSearchPreference),
            behavior("subtitle-download", \.autoDownloadSubtitles),
            .changed("subtitle-remember", !PlaybackSettingsStore(defaults: defaults, namespace: namespace)
                .load().rememberSubtitleTrackPerSeries),
            .changed("live-subtitle-style", preferences.liveTV != nil),
            .changed("style-system", isCustom),
            .choice("subtitle-font", isCustom ? base.fontFamily.rawValue : nil,
                    of: SubtitleFontFamily.allCases.map(\.rawValue)),
            .choice("subtitle-size", isCustom ? size : nil, of: ["smaller", "standard", "larger"]),
            style("subtitle-color", \.textColor),
            style("style-weight", \.fontWeight),
            style("subtitle-position", \.verticalPosition),
            style("subtitle-reference", \.positionReference),
            style("style-horizontal", \.horizontalOffset),
            style("style-opacity", \.opacity),
            style("style-hdr", \.hdrLuminanceScale, on: [.tv, .mobile]),
            style("edge-style", \.edge),
            style("outline-enabled", \.border),
            style("window-enabled", \.background),
            style("line-background-color", \.glyphBackground),
            style("file-position", \.usesSourcePosition),
            style("file-colors", \.usesSourceColors),
            style("file-ass-override", \.overridesASSStyling),
            style("dual-placement", \.secondary),
        ]
    }

    private static func liveTV(_ defaults: UserDefaults, _ namespace: String?, watched: Bool) -> [Self] {
        guard watched else { return [] }
        let current = LiveTVViewSettingsStore(defaults: defaults, namespace: namespace).load()
        let live = Comparison(current: current, standard: LiveTVViewSettings())
        return [
            .choice("live-auto-preview", current.hasChosenAutoPreview ? current.previewStyle.rawValue : nil,
                    of: LiveTVPreviewStyle.allCases.map(\.rawValue), on: .tv),
            live("live-start", \.startsWithCategories, on: [.tv, .mobile]),
            live("channel-order", \.sortByName),
            live("live-clean-channel-names", \.cleanChannelNames),
            live("live-keep-watching", \.keepWatchingWhileBrowsing, on: .tv),
            live("live-preview-after", \.previewAfterWatching, on: .tv),
            live("live-recent", \.showsRecentChannels, on: [.tv, .mobile]),
            live("live-guide-update", \.guideUpdateInterval),
            live("live-favorites-only", \.favoritesOnly, on: [.tv, .mobile]),
            live("live-guide-only", \.guideOnly, on: [.tv, .mobile]),
            live("live-network", \.wifiOnly, on: .mobile),
            .changed("live-buffer", LivePlaybackBufferStore(defaults: defaults).load() != .default),
            .changed("local-live-rewind", !PlaybackSettingsStore(defaults: defaults, namespace: namespace)
                .load().localLiveRewind, on: [.tv, .mobile]),
        ]
    }

    private static func app(_ defaults: UserDefaults, _ namespace: String?) -> [Self] {
        let metadata = Comparison(
            current: MetadataProviderSettingsStore(defaults: defaults, namespace: namespace).load(), standard: .default
        )
        let caches = Comparison(current: CacheBudgetSettingsStore(defaults: defaults).load(), standard: .default)
        return [
            .changed("icloud-sync", defaults.object(forKey: SyncSetupFeatureFlag.storageKey) as? Bool == false),
            metadata("metadata-order-mode", \.orderMode),
            caches("artwork-cache-budget", \.artworkCacheBytes),
            caches("lookup-cache-budget", \.metadataCacheBytes),
            .changed("release-notes-startup", !ReleaseNotesStore(defaults: defaults).loadShowsOnStartup()),
        ]
    }
}

private extension StreamingQuality {
    var insightsName: String? {
        switch self {
        case .original: "original"
        case .hd1080High: "hd1080High"
        case .hd1080: "hd1080"
        case .hd720High: "hd720High"
        case .hd720: "hd720"
        case .sd480: "sd480"
        case .low: "low"
        case .custom: "custom"
        case .invalid: nil
        }
    }
}

private extension DetailPageSettings {
    var ratingLayout: [String] {
        ["\(headerRatingLimit.rawValue)"] + ratingSourceOrder.map(\.rawValue) + ["enabled"]
            + enabledRatingSources.map(\.rawValue).sorted()
    }
}
