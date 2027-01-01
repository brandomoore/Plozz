import Foundation
import Observation
import CoreModels

@MainActor
@Observable
public final class ProfileSettingsModel {
    @ObservationIgnored private(set) var namespace: String?
    public private(set) var subtitleBehaviorModel: SubtitleBehaviorModel
    public private(set) var subtitleStyleModel: SubtitleStyleModel
    public private(set) var spoilerModel: SpoilerSettingsModel
    public private(set) var playbackModel: PlaybackSettingsModel
    public private(set) var subtitlePolicyModel: SubtitlePolicyModel
    public private(set) var audioPolicyModel: AudioPolicyModel
    public private(set) var appLanguageModel: AppLanguageSettingsModel
    public private(set) var themeModel: ThemeSettingsModel
    public private(set) var contentRatingModel: ContentRatingSettingsModel
    public var themeMusicModel: ThemeMusicSettingsModel { heroModels.themeMusic }
    public var heroBackgroundModel: HeroBackgroundSettingsModel { heroModels.background }
    public var detailPageModel: DetailPageSettingsModel { heroModels.detailPage }
    public var libraryPresentationModel: LibraryPresentationSettingsModel { heroModels.library }
    private var heroModels: HeroModels
    public private(set) var diagnosticsModel: DiagnosticsSettingsModel
    public private(set) var musicPlayerModel: MusicPlayerSettingsModel
    public private(set) var homeLibraryVisibilityModel: HomeLibraryVisibilityModel
    public private(set) var uiDensityModel: UIDensitySettingsModel
    public private(set) var cardStyleModel: CardStyleSettingsModel
    public private(set) var watchStatusIndicatorModel: WatchStatusIndicatorSettingsModel
    public private(set) var navigationStyleModel: NavigationStyleSettingsModel
    public private(set) var transparencyModel: TransparencyPreferenceModel
    public var heroSettingsModel: HeroSettingsModel { heroModels.home }
    public private(set) var nightShiftModel: NightShiftSettingsModel

    public let usesInjectedModels: Bool
    private let allowsDiscovery: @MainActor () -> Bool
    private let isSeerrConfigured: @MainActor () -> Bool

    public init(
        namespace ns: String?,
        allowsDiscovery: @escaping @MainActor () -> Bool = { true },
        isSeerrConfigured: @escaping @MainActor () -> Bool = { false },
        subtitleBehaviorModel: SubtitleBehaviorModel? = nil,
        subtitleStyleModel: SubtitleStyleModel? = nil,
        spoilerModel: SpoilerSettingsModel? = nil,
        playbackModel: PlaybackSettingsModel? = nil,
        subtitlePolicyModel: SubtitlePolicyModel? = nil,
        audioPolicyModel: AudioPolicyModel? = nil,
        appLanguageModel: AppLanguageSettingsModel? = nil,
        themeModel: ThemeSettingsModel? = nil,
        contentRatingModel: ContentRatingSettingsModel? = nil,
        themeMusicModel: ThemeMusicSettingsModel? = nil,
        heroBackgroundModel: HeroBackgroundSettingsModel? = nil,
        detailPageModel: DetailPageSettingsModel? = nil,
        libraryPresentationModel: LibraryPresentationSettingsModel? = nil,
        diagnosticsModel: DiagnosticsSettingsModel? = nil,
        musicPlayerModel: MusicPlayerSettingsModel? = nil,
        homeLibraryVisibilityModel: HomeLibraryVisibilityModel? = nil,
        uiDensityModel: UIDensitySettingsModel? = nil,
        cardStyleModel: CardStyleSettingsModel? = nil,
        watchStatusIndicatorModel: WatchStatusIndicatorSettingsModel? = nil,
        navigationStyleModel: NavigationStyleSettingsModel? = nil,
        transparencyModel: TransparencyPreferenceModel? = nil,
        heroSettingsModel: HeroSettingsModel? = nil,
        nightShiftModel: NightShiftSettingsModel? = nil
    ) {
        let injected = subtitleBehaviorModel != nil || subtitleStyleModel != nil
            || spoilerModel != nil || playbackModel != nil
            || subtitlePolicyModel != nil || audioPolicyModel != nil
            || appLanguageModel != nil
            || themeModel != nil || contentRatingModel != nil || themeMusicModel != nil || heroBackgroundModel != nil
            || detailPageModel != nil || libraryPresentationModel != nil
            || diagnosticsModel != nil
            || musicPlayerModel != nil || homeLibraryVisibilityModel != nil
            || uiDensityModel != nil || cardStyleModel != nil
            || watchStatusIndicatorModel != nil || navigationStyleModel != nil
            || transparencyModel != nil || heroSettingsModel != nil
            || nightShiftModel != nil
        self.usesInjectedModels = injected
        self.namespace = ns
        self.allowsDiscovery = allowsDiscovery
        self.isSeerrConfigured = isSeerrConfigured

        let models = Self.makeModels(
            namespace: ns,
            appLanguageModel: appLanguageModel,
            subtitleBehaviorModel: subtitleBehaviorModel,
            subtitleStyleModel: subtitleStyleModel,
            spoilerModel: spoilerModel,
            playbackModel: playbackModel,
            subtitlePolicyModel: subtitlePolicyModel,
            audioPolicyModel: audioPolicyModel,
            themeModel: themeModel,
            contentRatingModel: contentRatingModel,
            themeMusicModel: themeMusicModel,
            heroBackgroundModel: heroBackgroundModel,
            detailPageModel: detailPageModel,
            libraryPresentationModel: libraryPresentationModel,
            diagnosticsModel: diagnosticsModel,
            musicPlayerModel: musicPlayerModel,
            homeLibraryVisibilityModel: homeLibraryVisibilityModel,
            uiDensityModel: uiDensityModel,
            cardStyleModel: cardStyleModel,
            watchStatusIndicatorModel: watchStatusIndicatorModel,
            navigationStyleModel: navigationStyleModel,
            transparencyModel: transparencyModel,
            heroSettingsModel: heroSettingsModel,
            nightShiftModel: nightShiftModel
        )
        self.subtitleBehaviorModel = models.subtitleBehaviorModel
        self.subtitleStyleModel = models.subtitleStyleModel
        self.spoilerModel = models.spoilerModel
        self.playbackModel = models.playbackModel
        self.subtitlePolicyModel = models.subtitlePolicyModel
        self.audioPolicyModel = models.audioPolicyModel
        self.appLanguageModel = models.appLanguageModel
        self.themeModel = models.themeModel
        self.contentRatingModel = models.contentRatingModel
        models.heroModels.home.setDiscoveryPolicy(allowsDiscovery)
        models.navigationStyleModel.setDiscoveryPolicy(allowsDiscovery)
        models.heroModels.home.setSeerrConnection(isSeerrConfigured)
        models.heroModels.home.setRatingSources { [detail = models.heroModels.detailPage] in detail }
        self.heroModels = models.heroModels
        self.diagnosticsModel = models.diagnosticsModel
        self.musicPlayerModel = models.musicPlayerModel
        self.homeLibraryVisibilityModel = models.homeLibraryVisibilityModel
        self.uiDensityModel = models.uiDensityModel
        self.cardStyleModel = models.cardStyleModel
        self.watchStatusIndicatorModel = models.watchStatusIndicatorModel
        self.navigationStyleModel = models.navigationStyleModel
        self.transparencyModel = models.transparencyModel
        self.nightShiftModel = models.nightShiftModel
    }

    public func rebuild(namespace ns: String?) {
        guard !usesInjectedModels else { return }
        let models = Self.makeModels(namespace: ns, nightShiftModel: namespace == ns ? nightShiftModel : nil)
        if namespace == ns { models.navigationStyleModel.retainAvailability(from: navigationStyleModel) }
        namespace = ns
        subtitleBehaviorModel = models.subtitleBehaviorModel
        subtitleStyleModel = models.subtitleStyleModel
        spoilerModel = models.spoilerModel
        playbackModel = models.playbackModel
        subtitlePolicyModel = models.subtitlePolicyModel
        audioPolicyModel = models.audioPolicyModel
        appLanguageModel = models.appLanguageModel
        themeModel = models.themeModel
        contentRatingModel = models.contentRatingModel
        heroModels = models.heroModels
        heroModels.home.setDiscoveryPolicy(allowsDiscovery)
        models.navigationStyleModel.setDiscoveryPolicy(allowsDiscovery)
        heroModels.home.setSeerrConnection(isSeerrConfigured)
        heroModels.home.setRatingSources { [detail = heroModels.detailPage] in detail }
        diagnosticsModel = models.diagnosticsModel
        musicPlayerModel = models.musicPlayerModel
        homeLibraryVisibilityModel = models.homeLibraryVisibilityModel
        uiDensityModel = models.uiDensityModel
        cardStyleModel = models.cardStyleModel
        watchStatusIndicatorModel = models.watchStatusIndicatorModel
        navigationStyleModel = models.navigationStyleModel
        transparencyModel = models.transparencyModel
        nightShiftModel = models.nightShiftModel
    }

    private struct Models {
        var appLanguageModel: AppLanguageSettingsModel
        var subtitleBehaviorModel: SubtitleBehaviorModel
        var subtitleStyleModel: SubtitleStyleModel
        var spoilerModel: SpoilerSettingsModel
        var playbackModel: PlaybackSettingsModel
        var subtitlePolicyModel: SubtitlePolicyModel
        var audioPolicyModel: AudioPolicyModel
        var themeModel: ThemeSettingsModel
        var contentRatingModel: ContentRatingSettingsModel
        var heroModels: HeroModels
        var diagnosticsModel: DiagnosticsSettingsModel
        var musicPlayerModel: MusicPlayerSettingsModel
        var homeLibraryVisibilityModel: HomeLibraryVisibilityModel
        var uiDensityModel: UIDensitySettingsModel
        var cardStyleModel: CardStyleSettingsModel
        var watchStatusIndicatorModel: WatchStatusIndicatorSettingsModel
        var navigationStyleModel: NavigationStyleSettingsModel
        var transparencyModel: TransparencyPreferenceModel
        var nightShiftModel: NightShiftSettingsModel
    }

    private struct HeroModels {
        let home: HeroSettingsModel
        let background: HeroBackgroundSettingsModel
        let themeMusic: ThemeMusicSettingsModel
        let detailPage: DetailPageSettingsModel
        let library: LibraryPresentationSettingsModel
    }

    private static func makeModels(
        namespace ns: String?,
        appLanguageModel: AppLanguageSettingsModel? = nil,
        subtitleBehaviorModel: SubtitleBehaviorModel? = nil,
        subtitleStyleModel: SubtitleStyleModel? = nil,
        spoilerModel: SpoilerSettingsModel? = nil,
        playbackModel: PlaybackSettingsModel? = nil,
        subtitlePolicyModel: SubtitlePolicyModel? = nil,
        audioPolicyModel: AudioPolicyModel? = nil,
        themeModel: ThemeSettingsModel? = nil,
        contentRatingModel: ContentRatingSettingsModel? = nil,
        themeMusicModel: ThemeMusicSettingsModel? = nil,
        heroBackgroundModel: HeroBackgroundSettingsModel? = nil,
        detailPageModel: DetailPageSettingsModel? = nil,
        libraryPresentationModel: LibraryPresentationSettingsModel? = nil,
        diagnosticsModel: DiagnosticsSettingsModel? = nil,
        musicPlayerModel: MusicPlayerSettingsModel? = nil,
        homeLibraryVisibilityModel: HomeLibraryVisibilityModel? = nil,
        uiDensityModel: UIDensitySettingsModel? = nil,
        cardStyleModel: CardStyleSettingsModel? = nil,
        watchStatusIndicatorModel: WatchStatusIndicatorSettingsModel? = nil,
        navigationStyleModel: NavigationStyleSettingsModel? = nil,
        transparencyModel: TransparencyPreferenceModel? = nil,
        heroSettingsModel: HeroSettingsModel? = nil,
        nightShiftModel: NightShiftSettingsModel? = nil
    ) -> Models {
        Models(
            appLanguageModel: appLanguageModel ?? AppLanguageSettingsModel(store: AppLanguageSettingsStore(namespace: ns)),
            subtitleBehaviorModel: subtitleBehaviorModel ?? SubtitleBehaviorModel(store: SubtitleBehaviorStore(namespace: ns)),
            subtitleStyleModel: subtitleStyleModel ?? SubtitleStyleModel(store: SubtitleStyleStore(namespace: ns)),
            spoilerModel: spoilerModel ?? SpoilerSettingsModel(store: SpoilerSettingsStore(namespace: ns)),
            playbackModel: playbackModel ?? PlaybackSettingsModel(store: PlaybackSettingsStore(namespace: ns)),
            subtitlePolicyModel: subtitlePolicyModel ?? SubtitlePolicyModel(store: SubtitlePolicyStore(namespace: ns)),
            audioPolicyModel: audioPolicyModel ?? AudioPolicyModel(store: AudioPolicyStore(namespace: ns)),
            themeModel: themeModel ?? ThemeSettingsModel(store: ThemeSettingsStore(namespace: ns)),
            contentRatingModel: contentRatingModel ?? ContentRatingSettingsModel(
                store: ContentRatingSettingsStore(namespace: ns)
            ),
            heroModels: HeroModels(
                home: heroSettingsModel ?? HeroSettingsModel(store: HeroSettingsStore(namespace: ns)),
                background: heroBackgroundModel ?? HeroBackgroundSettingsModel(
                    store: HeroBackgroundSettingsStore(namespace: ns)
                ),
                themeMusic: themeMusicModel ?? ThemeMusicSettingsModel(store: ThemeMusicSettingsStore(namespace: ns)),
                detailPage: detailPageModel ?? DetailPageSettingsModel(store: DetailPageSettingsStore(namespace: ns)),
                library: libraryPresentationModel ?? LibraryPresentationSettingsModel(
                    store: LibraryPresentationSettingsStore(namespace: ns)
                )
            ),
            diagnosticsModel: diagnosticsModel ?? DiagnosticsSettingsModel(store: DiagnosticsSettingsStore(namespace: ns)),
            musicPlayerModel: musicPlayerModel ?? MusicPlayerSettingsModel(store: MusicPlayerSettingsStore(namespace: ns)),
            homeLibraryVisibilityModel: homeLibraryVisibilityModel ?? HomeLibraryVisibilityModel(store: HomeLibraryVisibilityStore(namespace: ns)),
            uiDensityModel: uiDensityModel ?? UIDensitySettingsModel(store: UIDensitySettingsStore(namespace: ns)),
            cardStyleModel: cardStyleModel ?? CardStyleSettingsModel(
                store: CardStyleSettingsStore(namespace: ns),
                focusStore: CardFocusStyleSettingsStore(namespace: ns),
                captionStore: CardCaptionSettingsStore(namespace: ns),
                artworkStore: ArtworkSettingsStore(namespace: ns)
            ),
            watchStatusIndicatorModel: watchStatusIndicatorModel ?? WatchStatusIndicatorSettingsModel(store: WatchStatusIndicatorSettingsStore(namespace: ns)),
            navigationStyleModel: navigationStyleModel ?? NavigationStyleSettingsModel(
                store: NavigationStyleSettingsStore(namespace: ns),
                layoutStore: NavigationLibraryLayoutStore(namespace: ns),
                librariesSnapshotStore: NavigationLibrariesSnapshotStore(namespace: ns)
            ),
            transparencyModel: transparencyModel ?? TransparencyPreferenceModel(store: TransparencyPreferenceStore(namespace: ns)),
            nightShiftModel: nightShiftModel ?? NightShiftSettingsModel(store: NightShiftSettingsStore(namespace: ns))
        )
    }
}
