#if os(iOS)
import CoreModels
import CoreUI
import FeatureHomeCore
import FeatureSettings
import SwiftUI

struct PlozziOSHomeEditSession {
    let scope: String
    let settings: PlozziOSSettingsModel
    let accounts: [ResolvedAccount]
    let initialRow: HomeRowID?
}

/// The live feed can omit empty rows and can be shuffled. Edits always address
/// the complete manual arrangement, including choices discovered by Add row.
struct PlozziOSHomeEditRows {
    let choices: [HomeRowChoice]
    let sections: OrderedVisibilityList.Sections<HomeRowID>
    let rows: [HomeRowChoice]

    init(
        home: HomeSectionCatalog, inventory: HomeSectionCatalog, visibility: HomeLibraryVisibility,
        removedChoice: HomeRowChoice? = nil
    ) {
        var seen = Set<HomeRowID>()
        var available = (home.availableChoices(in: visibility) + inventory.availableChoices(in: visibility))
            .filter { seen.insert($0.id).inserted }
        // The live feed stops fetching an unselected recommendation. Keep its
        // identity for Undo even if that was its only entry in the catalog.
        if let removedChoice, removedChoice.id.libraryKind == .hubs,
           let key = removedChoice.id.libraryKey, visibility.isEnabled(key), !seen.contains(removedChoice.id) {
            available.append(removedChoice)
        }
        choices = available
        sections = visibility.rowSections(choices: available.filter { !visibility.isMergedHomeRow($0) })
        let byID = Dictionary(uniqueKeysWithValues: available.map { ($0.id, $0) })
        rows = sections.enabled.compactMap { byID[$0] }
    }

    @MainActor
    func save(_ updated: OrderedVisibilityList.Sections<HomeRowID>, to model: HomeLibraryVisibilityModel) {
        guard updated != sections,
              model.visibility.rowSections(choices: choices.filter { !model.visibility.isMergedHomeRow($0) }) == sections
        else { return }
        model.applyRows(updated, choices: choices)
    }

    func restoring(_ id: HomeRowID, at index: Int) -> OrderedVisibilityList.Sections<HomeRowID>? {
        var updated = sections
        guard let hidden = updated.disabled.firstIndex(of: id) else { return nil }
        updated.disabled.remove(at: hidden)
        updated.enabled.insert(id, at: min(index, updated.enabled.count))
        return updated
    }
}

struct PlozziOSHomeEditor: View {
    let session: PlozziOSHomeEditSession
    let appModel: PlozziOSAppModel
    let viewModel: HomeViewModel
    let content: HomeViewModel.Content
    let presentations: [HomePresentationRow]
    let heroItem: MediaItem?
    let done: (HomeRowID?) -> Void

    private enum Sheet: Hashable, Identifiable {
        case options, add(HomeAddRowDestination.Kind), hero, row(HomeRowID)
        var id: Self { self }
    }

    private enum Removal {
        case hero
        case row(HomeRowChoice, index: Int)

        var choice: HomeRowChoice? {
            if case let .row(choice, _) = self { return choice }
            return nil
        }
    }

    @Environment(\.themePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var inventory = HomeSectionCatalogModel()
    @State private var viewport = PlozziOSHomeEditViewport()
    @State private var sheet: Sheet?
    @State private var removal: Removal?
    @State private var addedRow: HomeRowID?
    @State private var landingRow: HomeRowID?
    @State private var landingFrame: CGRect = .zero
    @State private var revealRow: HomeRowID?
    @State private var didPosition = false

    private var visibility: HomeLibraryVisibilityModel { session.settings.homeVisibility }
    private var hero: HeroSettingsModel { session.settings.hero }
    private var spoilers: SpoilerSettings { session.settings.spoilers.settings }
    private var visibleLanding: HomeRowID? {
        !reduceMotion && !landingFrame.isEmpty && revealRow == nil ? landingRow : nil
    }

    var body: some View {
        let accounts = session.accounts
        let accountIDs = Set(accounts.map(\.account.id))
        let libraries = (content.libraries.isEmpty ? appModel.visibleNavigationLibraries : content.libraries)
            .filter { accountIDs.contains($0.accountID) && visibility.isEnabled($0.key) && !$0.library.isMusic }
        let home = HomeSectionCatalog(
            libraries: libraries, serverRows: content.serverRows.map(\.definition).filter { accountIDs.contains($0.accountID) },
            recommendations: Dictionary(content.librarySections.map { ($0.library.key, $0.sections) },
                                        uniquingKeysWith: { first, _ in first })
        )
        let rows = PlozziOSHomeEditRows(
            home: home,
            inventory: inventory.currentCatalog(libraries: libraries, accounts: accounts, visibility: visibility),
            visibility: visibility.visibility, removedChoice: removal?.choice
        )
        positionedEditor(rows)
        .task(id: HomeSectionCatalogModel.loadID(libraries: libraries, accounts: accounts, visibility: visibility)) {
            await inventory.load(
                libraries: libraries, accounts: accounts, visibility: visibility,
                recommendationScope: viewModel.recommendationScope
            )
        }
        .onChange(of: hero.settings.isEnabled) { _, enabled in
            if !enabled { removal = .hero }
            else if case .hero = removal { removal = nil }
        }
        .onChange(of: visibility.rowDefaultsRevision) { _, _ in removal = nil }
        .toolbar(.hidden, for: .tabBar)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                let hasExisting = !rows.sections.disabled.isEmpty || inventory.isLoading
                    || !inventory.libraryFailures.isEmpty || !inventory.serverFailures.isEmpty
                let addLabel = HStack(spacing: 6) {
                    Image(systemName: "plus").accessibilityHidden(true)
                    Text("Add row")
                }
                .font(.body.weight(.medium))
                Group {
                    if hasExisting || !hero.settings.isEnabled {
                        Menu {
                            Button("Custom row", systemImage: "rectangle.split.3x1") { sheet = .add(.custom) }
                                .accessibilityIdentifier("home-add-collection")
                            if hasExisting {
                                Button("Existing row", systemImage: "list.bullet") { sheet = .add(.existing) }
                                    .accessibilityIdentifier("home-add-existing")
                            }
                            if !hero.settings.isEnabled {
                                Button("Hero", systemImage: "plus") {
                                    withAnimation(reduceMotion ? nil : .spring(duration: 0.48, bounce: 0.1)) {
                                        hero.settings.isEnabled = true
                                    }
                                }
                                .accessibilityIdentifier("home-add-hero")
                            }
                        } label: { addLabel }
                        .menuOrder(.fixed)
                    } else {
                        Button { sheet = .add(.custom) } label: { addLabel }
                    }
                }
                .accessibilityIdentifier("home-edit-add")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button("Home options", systemImage: "slider.horizontal.3") { sheet = .options }
                    .accessibilityIdentifier("home-edit-options")
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Done", systemImage: "checkmark") {
                    done(addedRow ?? viewport.anchor)
                }
                .accessibilityIdentifier("home-edit-done")
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let removal {
                HStack {
                    Text(removalTitle(removal)).font(.subheadline)
                    Spacer()
                    Button("Undo") { undo(removal, rows: rows) }
                        .plozzInlineActionButton()
                        .accessibilityIdentifier("home-edit-undo")
                }
                .padding(.horizontal, MobileSettingsMetrics.pageInset)
                .padding(.vertical, PlozzTheme.Spacing.small)
                .background(palette.backgroundBase)
            }
        }
        .tint(palette.primaryText)
        .plozzSheet(item: $sheet) { destination in
            NavigationStack {
                page(destination, rows: rows, libraries: libraries, accounts: accounts)
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Close", systemImage: "xmark") { sheet = nil }
                                .accessibilityIdentifier("home-edit-close")
                        }
                    }
            }
            .environment(session.settings.cardStyle)
            .environment(session.settings.libraryPresentation)
            .environment(session.settings.themeMusic)
            .environment(session.settings.heroBackground)
            .environment(hero)
            .environment(\.cinemaPreviewSupport, appModel.cinemaPreviewSupport)
            .environment(\.homeRowEditAction, nil)
            .homeEditorSnapshot(viewModel)
            .tint(palette.primaryText)
        }
    }

    private func positionedEditor(_ rows: PlozziOSHomeEditRows) -> some View {
        let target = revealRow.flatMap { rows.sections.enabled.contains($0) ? $0 : nil }
        return ScrollViewReader { scroll in
            editor(rows)
                .overlay {
                    if let landingRow = visibleLanding {
                        GeometryReader { viewport in
                            let origin = viewport.frame(in: .global).origin
                            HomeRowLanding(frame: landingFrame.offsetBy(dx: -origin.x, dy: -origin.y)) {
                                guard self.landingRow == landingRow else { return }
                                self.landingRow = nil
                            }
                            .id(landingRow)
                        }
                        .allowsHitTesting(false)
                    }
                }
                .onChange(of: addedRow) { _, id in
                    if id == nil { landingRow = nil }
                }
                .onChange(of: reduceMotion) { _, _ in landingRow = nil }
                .onAppear {
                    guard !didPosition else { return }
                    didPosition = true
                    revealRow = session.initialRow
                }
                .onChange(of: rows.rows) { old, _ in
                    let hidden = visibility.visibility.rowCustomization?.hidden ?? []
                    if let index = old.firstIndex(where: { hidden.contains($0.id) }) {
                        removal = .row(old[index], index: index)
                    }
                    if let id = removal?.choice?.id, !hidden.contains(id) { removal = nil }
                    if let addedRow, hidden.contains(addedRow) { self.addedRow = nil }
                }
                .onChange(of: target) { _, id in
                    guard let id else { return }
                    scroll.scrollTo(id, anchor: id == addedRow ? .center : .top)
                    if id != addedRow { revealRow = nil }
                }
                .onScrollGeometryChange(for: CGFloat.self) { $0.contentSize.height } action: { _, _ in
                    // List replaces estimated heights as distant rows mount.
                    if let target, target == addedRow { scroll.scrollTo(target, anchor: .center) }
                }
        }
    }

    private func editor(_ arrangement: PlozziOSHomeEditRows) -> some View {
        let rows = arrangement.rows
        let byID = Dictionary(presentations.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return List {
            if hero.settings.isEnabled || !rows.isEmpty {
                Group {
                    if rows.count > 1 { Text("Tap to edit. Hold and drag rows to reorder.") }
                    else { Text("Tap to edit.") }
                }
                .settingsHelperText()
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .listRowInsets(EdgeInsets(
                    top: HomeEditCardLayout.gap, leading: PlozziOSPageHeaderLayout.horizontalInset,
                    bottom: HomeEditCardLayout.bottom, trailing: PlozziOSPageHeaderLayout.horizontalInset
                ))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }
            if hero.settings.isEnabled {
                PlozziOSHomeEditCard(title: Text("Hero"), identifier: "hero", moving: false) {
                    sheet = .hero
                } remove: {
                    hero.settings.isEnabled = false
                } preview: { _ in
                    PlozziOSHomeHeroPreview(item: heroItem, spoilers: spoilers)
                } actions: { EmptyView() }
                .moveDisabled(true)
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }
            ForEach(rows) { choice in
                let presentation = byID[choice.id]
                let emptyMessage = emptyMessage(for: choice.id, presentation: presentation)
                let title = visibility.visibility.homeRowName(for: choice.id).map { Text(verbatim: $0) }
                    ?? presentation?.choice.displayName ?? choice.displayName
                let pinned = visibility.visibility.shufflesRowsDaily && visibility.visibility.isRowPinned(choice.id)
                let rotating = choice.collectionSection?.rotatesDaily == true
                let arriving = landingRow == choice.id
                PlozziOSHomeEditCard(
                    title: title, identifier: choice.id.presentationID, moving: sheet == nil && rows.count > 1,
                    pinned: pinned, rotating: rotating, arriving: visibleLanding == choice.id, emptyMessage: emptyMessage
                ) {
                    sheet = .row(choice.id)
                } remove: {
                    apply(.hide, to: choice.id, in: arrangement)
                } preview: { heading in
                    PlozziOSHomeRowPreview(
                        title: heading, presentation: presentation, emptyMessage: emptyMessage,
                        appModel: appModel, viewModel: viewModel
                    )
                } actions: {
                    if choice.id != rows.first?.id {
                        Button("Move up") { apply(.moveUp, to: choice.id, in: arrangement) }
                    }
                    if choice.id != rows.last?.id {
                        Button("Move down") { apply(.moveDown, to: choice.id, in: arrangement) }
                    }
                    if visibility.visibility.shufflesRowsDaily {
                        Button {
                            visibility.setRowPinned(choice.id, pinned: !pinned)
                        } label: {
                            if pinned { Text("Unpin") } else { Text("Pin") }
                        }
                    }
                }
                .moveDisabled(rows.count < 2)
                .modifier(PlozziOSHomeRowAnchor(id: choice.id, viewport: viewport))
                .onGeometryChange(for: CGRect?.self) { geometry in
                    arriving ? geometry.frame(in: .global) : nil
                } action: { frame in
                    if let frame, landingRow == choice.id { landingFrame = frame }
                }
                .onScrollVisibilityChange(threshold: 0.25) { visible in
                    if visible, revealRow == choice.id { revealRow = nil }
                }
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }
            .onMove { offsets, destination in
                addedRow = nil
                let updated = OrderedVisibilityList.moving(
                    fromOffsets: offsets, toOffset: destination, in: arrangement.sections
                )
                arrangement.save(updated, to: visibility)
            }
        }
        .listStyle(.plain)
        .listRowSpacing(0)
        .contentMargins(.horizontal, 0, for: .scrollContent)
        .scrollContentBackground(.hidden)
        .onScrollGeometryChange(for: Bool.self) {
            $0.contentOffset.y + $0.contentInsets.top <= PlozziOSPageHeaderLayout.actionDiameter
        } action: { _, atTop in viewport.isAtTop = atTop }
        .onScrollPhaseChange { _, phase in
            if phase == .interacting { addedRow = nil; revealRow = nil }
        }
    }

    private func emptyMessage(for id: HomeRowID, presentation: HomePresentationRow?) -> Text? {
        // Home omits a successfully empty Continue Watching row, but keeps loading and failure rows.
        guard id == .global(.continueWatching), presentation == nil,
              !viewModel.isRefreshingContinueWatching, viewModel.hasLiveContinueWatching,
              viewModel.rowFailures[.continueWatching] == nil, content.continueWatching.isEmpty else { return nil }
        return Text("No titles yet. This row is hidden on Home.")
    }

    @ViewBuilder
    private func page(
        _ destination: Sheet, rows: PlozziOSHomeEditRows, libraries: [AggregatedLibrary], accounts: [ResolvedAccount]
    ) -> some View {
        switch destination {
        case .options:
            HomeOptionsView(inventory: inventory, visibility: visibility, libraries: libraries,
                            accounts: accounts, spoilerSettings: spoilers)
        case let .add(kind):
            HomeAddRowDestination(
                kind, inventory: inventory, visibility: visibility, libraries: libraries,
                accounts: accounts, spoilerSettings: spoilers
            ) { id in
                landingFrame = .zero
                landingRow = reduceMotion ? nil : id
                addedRow = id
                revealRow = id
                sheet = nil
            }
        case .hero:
            HomeHeroSettingsView(libraries: libraries, accounts: accounts, visibility: visibility)
        case let .row(id):
            if let choice = rows.choices.first(where: { $0.id == id }) {
                HomeRowSettingsView(choice: choice, libraries: libraries, accounts: accounts, visibility: visibility,
                                    spoilerSettings: spoilers, inventory: inventory)
            } else {
                ContentUnavailableView("Setting unavailable", systemImage: "magnifyingglass")
            }
        }
    }

    private func apply(_ action: OrderedVisibilityList.Action, to id: HomeRowID, in rows: PlozziOSHomeEditRows) {
        guard let edit = OrderedVisibilityList.applying(action, to: id, in: rows.sections) else { return }
        withAnimation(reduceMotion ? nil : .default) { rows.save(edit.sections, to: visibility) }
        if action != .hide { revealRow = id }
    }

    private func removalTitle(_ removal: Removal) -> LocalizedStringResource {
        switch removal {
        case .hero: "Hero removed"
        case .row: "Row removed"
        }
    }

    private func undo(_ removal: Removal, rows: PlozziOSHomeEditRows) {
        switch removal {
        case .hero:
            hero.settings.isEnabled = true
        case let .row(choice, index):
            if let restored = rows.restoring(choice.id, at: index) {
                rows.save(restored, to: visibility)
                revealRow = choice.id
            }
        }
        self.removal = nil
    }
}
#endif
