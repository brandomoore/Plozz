import AppShell
import CoreModels
import CoreUI
@testable import FeatureSettings
import SwiftUI

struct ProbeAppearanceFixture: View {
    let page: SettingsSearchPage
    @State private var navigation = SettingsNavigationModel()
    @State private var models = makeModels()
    @Environment(\.colorScheme) private var systemColorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private static let profileID = "FocusHost.AppearanceProbe"

    // Reset the writable stores once per launch, not when SwiftUI rebuilds the fixture.
    private static let defaults: UserDefaults = {
        let defaults = UserDefaults(suiteName: profileID)!
        defaults.removePersistentDomain(forName: profileID)
        let theme = ThemeSettingsStore(defaults: defaults)
        theme.save(.dark)
        theme.saveGradientEnabled(true)
        return defaults
    }()

    private static func makeModels() -> ProfileSettingsModel {
        ProfileSettingsModel(
            namespace: profileID,
            themeModel: ThemeSettingsModel(store: ThemeSettingsStore(defaults: defaults)),
            homeLibraryVisibilityModel: HomeLibraryVisibilityModel(store: HomeLibraryVisibilityStore(defaults: defaults)),
            uiDensityModel: UIDensitySettingsModel(store: UIDensitySettingsStore(defaults: defaults)),
            cardStyleModel: CardStyleSettingsModel(
                store: CardStyleSettingsStore(defaults: defaults),
                focusStore: CardFocusStyleSettingsStore(defaults: defaults),
                captionStore: CardCaptionSettingsStore(defaults: defaults),
                artworkStore: ArtworkSettingsStore(defaults: defaults)
            ),
            watchStatusIndicatorModel: WatchStatusIndicatorSettingsModel(
                store: WatchStatusIndicatorSettingsStore(defaults: defaults)
            ),
            transparencyModel: TransparencyPreferenceModel(store: TransparencyPreferenceStore(defaults: defaults))
        )
    }

    var body: some View {
        let palette = ThemePalette.palette(for: models.themeModel.theme, systemColorScheme: systemColorScheme)
        SettingsPageStack(navigation: navigation.pages, pageWidth: SettingsFormMetrics.pageWidth, onRootBack: nil) {
            // Mount the production destination directly, without a search highlight or a competing Back button.
            AppearanceDetailView(
                librariesScope: ProfileLibrariesScope(
                    accounts: [], activeProfile: .init(id: Self.profileID, name: "Viewer"),
                    discoveredLibraries: .empty, refreshingLibraryAccountIDs: [],
                    unreachableLibraryAccountIDs: [], reloadLibraries: {},
                    homeVisibility: models.homeLibraryVisibilityModel,
                    isAccountIncludedInActiveProfile: { _ in false },
                    onSetAccountIncluded: { _, _ in }, onAddAccount: {},
                    plexHomeUsersFetcher: { _ in [] }, onSelectPlexHomeUser: { _, _ in }
                ),
                settingsNavigation: navigation,
                theme: models.themeModel, nightShift: models.nightShiftModel,
                spoilers: models.spoilerModel, searchPageID: page.rawValue
            )
        } destination: { _ in EmptyView() }
        .safeAreaPadding(.top, 36)
        .ignoresSafeArea(.container, edges: .vertical)
        .environment(\.settingsInWorkspace, true)
        .settingsPageBackground()
        .environment(models.musicPlayerModel)
        .environment(models.uiDensityModel)
        .environment(models.cardStyleModel)
        .environment(models.watchStatusIndicatorModel)
        .environment(models.navigationStyleModel)
        .environment(models.transparencyModel)
        .environment(models.appLanguageModel)
        .environment(\.plozzReduceTransparency, models.transparencyModel.preference.reducesTransparency(
            systemReduceTransparency: reduceTransparency
        ))
        .environment(\.themePalette, palette)
        .environment(\.gradientBackgroundsEnabled, models.themeModel.gradientEnabled)
        .environment(\.colorScheme, palette.isLight ? .light : .dark)
        .environment(\.locale, Locale(identifier: "en_US"))
        .tint(palette.accent)
    }
}
