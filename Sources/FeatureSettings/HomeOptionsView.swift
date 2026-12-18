#if os(iOS)
import CoreModels
import CoreUI
import SwiftUI

/// Shortcuts from Edit Home use the same catalog and destinations as Settings.
public struct HomeOptionsView: View {
    @Environment(HeroSettingsModel.self) private var hero
    @Environment(CardStyleSettingsModel.self) private var cards
    private let inventory: HomeSectionCatalogModel
    private let visibility: HomeLibraryVisibilityModel
    private let libraries: [AggregatedLibrary]
    private let accounts: [ResolvedAccount]
    private let spoilerSettings: SpoilerSettings

    public init(
        inventory: HomeSectionCatalogModel, visibility: HomeLibraryVisibilityModel,
        libraries: [AggregatedLibrary], accounts: [ResolvedAccount], spoilerSettings: SpoilerSettings
    ) {
        self.inventory = inventory
        self.visibility = visibility
        self.libraries = libraries
        self.accounts = accounts
        self.spoilerSettings = spoilerSettings
    }

    public var body: some View {
        @Bindable var hero = hero
        SettingsPageScroll {
            SettingsSectionGroup("Rows") {
                SettingsPageLink {
                    HomeSectionsSettingsView(
                        libraries: libraries, accounts: accounts, visibility: visibility,
                        inventory: inventory, spoilerSettings: spoilerSettings
                    )
                } label: {
                    SettingsDisclosureLabel { Text("Manage rows") }
                }
                .settingsActionRow()
                .accessibilityIdentifier("home-options-manage")
                HomeShuffleToggle(visibility: visibility, title: "Shuffle rows")
                if visibility.visibility.shufflesRowsDaily {
                    SettingsPageLink {
                        HomeRowOrderView(
                            visibility: visibility, inventory: inventory, libraries: libraries, accounts: accounts,
                            pinsOnly: true
                        )
                    } label: {
                        SettingsDisclosureLabel { Text("Pinned rows") }
                    }
                    .settingsActionRow()
                    .accessibilityIdentifier("home-options-pins")
                }
            } footer: {
                Text("Unpinned rows shuffle daily.")
            }
            SettingsSectionGroup("Appearance") {
                Toggle("Show hero", isOn: $hero.settings.isEnabled)
                    .accessibilityIdentifier("hero-enabled")
                if hero.settings.isEnabled {
                    SettingsPageLink {
                        HomeHeroSettingsView(libraries: libraries, accounts: accounts, visibility: visibility)
                    } label: {
                        SettingsDisclosureLabel { Text("Customize hero") }
                    }
                    .settingsActionRow()
                    .accessibilityIdentifier("home-options-hero")
                }
                SettingsPageLink {
                    CardCaptionCustomizationView(cards: cards, scope: .home, visibility: visibility)
                } label: {
                    SettingsDisclosureLabel { Text("Card labels") }
                }
                .settingsActionRow()
                .accessibilityIdentifier("home-options-labels")
            }
            HomeHideWatchedControls(visibility: visibility)
        }
        .navigationTitle("Home options")
    }
}
#endif
