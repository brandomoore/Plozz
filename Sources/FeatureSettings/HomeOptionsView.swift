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
                    .settingsSearchAnchor("home-row-preset")
                HomeShuffleToggle(visibility: visibility, title: "Shuffle rows")
                    .settingsSearchAnchor("home-row-order")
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
                if !visibility.visibility.isGlobalRowEnabled(.continueWatching),
                   let choice = HomeRowChoice.shared.first(where: { $0.id == .global(.continueWatching) }) {
                    SettingsPageLink {
                        HomeSectionSettingsView(
                            choice: choice, inventory: inventory, visibility: visibility,
                            libraries: libraries, accounts: accounts, showsRemoveAction: false
                        )
                    } label: {
                        SettingsDisclosureLabel { Text("Continue Watching settings") }
                    }
                    .settingsActionRow()
                    .accessibilityIdentifier("home-hidden-continue-watching-settings")
                }
            }
            SettingsSectionGroup("Appearance") {
                Toggle("Show hero", isOn: $hero.settings.isEnabled)
                    .settingsSearchAnchor("hero-enabled")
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
                .settingsSearchAnchor("home-labels")
                .accessibilityIdentifier("home-options-labels")
            }
            HomeHideWatchedControls(visibility: visibility)
                .settingsSearchAnchor("home-filtering")
            let issues = visibility.sectionDiagnostics.issues(accounts: accounts, visibility: visibility.visibility)
            if !issues.isEmpty {
                SettingsSectionGroup("Row status") {
                    ForEach(issues, id: \.id) { issue in
                        HomeSectionStatusView(issue: issue) {
                            Task { await visibility.sectionDiagnostics.retry(accounts: accounts, visibility: visibility.visibility) }
                        }
                        .disabled(visibility.sectionDiagnostics.isLoading)
                    }
                }
            }
        }
        .navigationTitle("Home options")
    }
}
#endif
