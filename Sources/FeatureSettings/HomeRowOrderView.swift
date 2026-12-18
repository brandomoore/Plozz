#if canImport(SwiftUI)
import CoreModels
import CoreUI
import SwiftUI

struct HomeShuffleToggle: View {
    let visibility: HomeLibraryVisibilityModel
    let title: LocalizedStringResource

    var body: some View {
        Toggle(isOn: Binding(
            get: { visibility.visibility.shufflesRowsDaily },
            set: { visibility.setShufflesRowsDaily($0) }
        )) { Text(title) }
        .accessibilityIdentifier("home-row-shuffle-daily")
    }
}

public struct HomeRowOrderView: View {
    private let visibility: HomeLibraryVisibilityModel
    private let inventory: HomeSectionCatalogModel
    private let libraries: [AggregatedLibrary]
    private let accounts: [ResolvedAccount]
    private let pinsOnly: Bool
    @Environment(\.homeContentSnapshot) private var homeSnapshot
    @State private var reloadRevision = 0

    public init(
        visibility: HomeLibraryVisibilityModel, inventory: HomeSectionCatalogModel,
        libraries: [AggregatedLibrary], accounts: [ResolvedAccount], pinsOnly: Bool = false
    ) {
        self.visibility = visibility
        self.inventory = inventory
        self.libraries = libraries
        self.accounts = accounts
        self.pinsOnly = pinsOnly
    }

    public var body: some View {
        HomeEditorPage(title: pinsOnly ? Text("Pinned rows") : Text("Shuffle rows"), showsHeader: true) {
            if !pinsOnly {
                SettingsSectionGroup {
                    HomeShuffleToggle(visibility: visibility, title: "Shuffle daily")
                } footer: {
                    Text("Pinned rows keep their saved positions. Turn off shuffle to restore your order.")
                }
            }
            if visibility.visibility.shufflesRowsDaily {
                HomeRowPins(
                    visibility: visibility, accounts: accounts,
                    catalog: inventory.currentCatalog(libraries: libraries, accounts: accounts, visibility: visibility)
                )
                HomeCatalogStatus(inventory: inventory, accounts: accounts, libraries: libraries) {
                    reloadRevision += 1
                }
            }
        }
        .task(id: visibility.visibility.shufflesRowsDaily ? HomeSectionCatalogModel.loadID(
            libraries: libraries, accounts: accounts, visibility: visibility, revision: reloadRevision
        ) : nil) {
            guard visibility.visibility.shufflesRowsDaily else { return }
            await inventory.load(
                libraries: libraries, accounts: accounts, visibility: visibility,
                recommendationScope: homeSnapshot?.recommendationScope, refreshRecommendations: reloadRevision > 0
            )
        }
    }
}

private struct HomeRowPins: View {
    let visibility: HomeLibraryVisibilityModel
    let accounts: [ResolvedAccount]
    let catalog: HomeSectionCatalog

    var body: some View {
        let settings = visibility.visibility
        let manual = catalog.sections(in: settings).enabled
        let choices = catalog.editableChoices(in: settings)
        let preview = catalog.presentedChoices(in: settings, accounts: accounts, on: settings.presentationDay.tomorrow)
        if !manual.isEmpty {
            SettingsSectionGroup("Pin rows") {
                ForEach(manual, id: \.self) { id in
                    if let choice = choices.first(where: { $0.id == id }) {
                        Toggle(isOn: Binding(
                            get: { visibility.visibility.isRowPinned(id) },
                            set: { visibility.setRowPinned(id, pinned: $0) }
                        )) {
                            HomeSectionChoiceLabel(
                                choice: choice, accessory: settings.isRowPinned(id) ? "pin.fill" : "shuffle",
                                accounts: accounts, visibility: settings
                            )
                        }
                        .accessibilityIdentifier("home-row-pin-\(id.presentationID)")
                    }
                }
            }
        }
        if !preview.isEmpty {
            SettingsSectionGroup("Tomorrow’s order") {
                ForEach(preview) { choice in
                    HomeSectionChoiceLabel(
                        choice: choice, accessory: settings.isRowPinned(choice.id) ? "pin.fill" : "shuffle",
                        accounts: accounts, visibility: settings
                    )
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("home-row-preview-\(choice.id.presentationID)")
                    #if os(tvOS)
                    .focusable()
                    #endif
                }
            }
        }
    }
}
#endif
