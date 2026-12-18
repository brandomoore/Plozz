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
        HomeEditorPage(title: Text("Home options")) {
            HomeEditorLink {
                HomeRowOrderView(visibility: visibility, inventory: inventory, libraries: libraries, accounts: accounts)
            } label: {
                HomeEditorRowLabel(
                    title: Text("Row order"),
                    value: visibility.visibility.shufflesRowsDaily ? Text("Shuffle daily") : Text("Manual")
                )
            }
            .accessibilityIdentifier("home-options-order")
            HomeEditorLink {
                HomeSectionsSettingsView(
                    libraries: libraries, accounts: accounts, visibility: visibility,
                    inventory: inventory, spoilerSettings: spoilerSettings
                )
            } label: {
                HomeEditorRowLabel(title: Text("Manage rows"))
            }
            .accessibilityIdentifier("home-options-manage")
            HomeEditorLink {
                HomeHeroSettingsView(libraries: libraries, accounts: accounts, visibility: visibility)
            } label: {
                HomeEditorRowLabel(title: Text("Hero"), value: hero.settings.isEnabled ? Text("On") : Text("Off"))
            }
            .accessibilityIdentifier("home-options-hero")
            HomeEditorLink {
                CardCaptionCustomizationView(cards: cards, scope: .home, visibility: visibility)
            } label: {
                HomeEditorRowLabel(title: Text("Card labels"))
            }
            .accessibilityIdentifier("home-options-labels")
            HomeEditorLink {
                HomeFilteringSettingsView(visibility: visibility)
            } label: {
                HomeEditorRowLabel(title: Text("Filtering"))
            }
            .accessibilityIdentifier("home-options-filtering")
        }
    }
}
#endif
