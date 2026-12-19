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

    public init(
        inventory: HomeSectionCatalogModel, visibility: HomeLibraryVisibilityModel,
        libraries: [AggregatedLibrary], accounts: [ResolvedAccount]
    ) {
        self.inventory = inventory
        self.visibility = visibility
        self.libraries = libraries
        self.accounts = accounts
    }

    public var body: some View {
        @Bindable var hero = hero
        SettingsPageScroll {
            SettingsSectionGroup("Rows") {
                HomeRowPresetPicker(visibility: visibility, inline: true)
                    .id(ObjectIdentifier(visibility))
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
