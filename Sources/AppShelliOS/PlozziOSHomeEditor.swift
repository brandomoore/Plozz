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
    var entrance: UUID?
    var isEntering: Bool { entrance != nil }
}

/// Settings pauses Home loading. Render the same editor against its current
/// snapshot without mounting another feed or replacing the active tab's stack.
struct PlozziOSSettingsHomeEditor: View {
    let appModel: PlozziOSAppModel
    let parentalAccess: Bool
    var finish: (() -> Void)?
    @Environment(\.homeContentSnapshot) private var snapshot
    @Environment(\.homeLiveTVSnapshot) private var liveTV
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        if let model = snapshot as? HomeViewModel, model.recommendationScope != nil,
           appModel.allowsHomeContentAccess, !appModel.isOfflineMode,
           !appModel.managementRequiresParentalPIN || parentalAccess {
            let settings = appModel.settings
            let hero = settings.hero.effectiveSettings
            let content = model.state.value ?? model.loadingPresentationContent
            let scope = appModel.navigationLibrariesScopeKey
            let rows = PlozziOSHomeView.homeRows(for: content, appModel: appModel, viewModel: model)
            PlozziOSHomeEditor(
                session: .init(scope: scope, settings: settings,
                               accounts: appModel.accountsProviders.resolvedActiveAccounts, initialRow: nil),
                appModel: appModel, viewModel: model, content: content,
                presentations: model.presentationRows(
                    rows: rows, content: content, visibility: settings.homeVisibility.visibility,
                    liveTV: liveTV, presentation: settings.libraryPresentation.settings
                ),
                heroItem: model.cachedHeroItems(for: hero)?.first
                    ?? PlozziOSHomeView.cachedRowHeroSeed(for: hero, content: content)?.first
            ) { _ in
                if let finish { finish() } else { dismiss() }
            }
            .id(appModel.homeCatalogKey)
            .task(id: scope) {
                if content.libraries.isEmpty, appModel.visibleNavigationLibraries.isEmpty {
                    await appModel.refreshNavigationLibraries()
                }
            }
            .navigationBarBackButtonHidden()
            .navigationBarTitleDisplayMode(.inline)
            .background { SettingsPageBackground() }
        } else {
            ContentUnavailableView("Setting unavailable", systemImage: "house")
        }
    }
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
        sections.restoring(id, at: index)
    }
}

struct PlozziOSHomeEditor: View {
    let session: PlozziOSHomeEditSession
    let appModel: PlozziOSAppModel
    let viewModel: HomeViewModel
    let content: HomeViewModel.Content
    let presentations: [HomePresentationRow]
    let heroItem: MediaItem?
    var rowMotion: Namespace.ID? = nil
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
    @Environment(\.plozziOSUsesVerticalToolbar) private var usesVerticalToolbar
    @Environment(\.plozzMetrics) private var metrics
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(SettingsSearchRequest.self) private var searchRequest: SettingsSearchRequest?
    @State private var inventory = HomeSectionCatalogModel()
    @State private var viewport = PlozziOSHomeEditViewport()
    @State private var sheet: Sheet?
    @State private var removal: Removal?
    @State private var addedRow: HomeRowID?
    @State private var landingRow: HomeRowID?
    @State private var landingFrame: CGRect = .zero
    @State private var landing = HomeRowLanding()
    @State private var pendingRows: [HomeRowID: (scope: UUID, row: HomeCollectionRow)] = [:]
    @State private var impactRow: HomeRowID?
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
        let loadID = session.isEntering ? nil : HomeSectionCatalogModel.loadID(
            libraries: libraries, accounts: accounts, visibility: visibility
        )
        GeometryReader { proxy in
            // Resolve both endpoints before the first matched row is drawn.
            positionedEditor(rows)
                .homeRailViewport(
                    width: proxy.size.width, toolbarInset: usesVerticalToolbar ? proxy.safeAreaInsets.trailing : 0, editing: true
                )
        }
        .onAppear {
            guard let request = searchRequest, !request.revealed else { return }
            switch request.targetID {
            case "home-row-order", "home-row-preset", "home-filtering", "home-hide-watched-recently-added", "hero-hide-watched":
                sheet = .options
            case "home-row-add":
                sheet = .add(.custom)
            default: return
            }
        }
        .task(id: loadID) {
            guard loadID != nil else { return }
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
                let hasExisting = !rows.sections.disabled.isEmpty || session.isEntering || inventory.isLoading
                    || !inventory.libraryFailures.isEmpty || !inventory.serverFailures.isEmpty
                // A horizontal Add button creates a second toolbar on Duo. Its
                // top inset vanishes before the rows can animate back to Home.
                let addLabel = Group {
                    if usesVerticalToolbar {
                        Label("Add row", systemImage: "plus").labelStyle(.iconOnly)
                    } else {
                        HStack(spacing: 6) {
                            Image(systemName: "plus").accessibilityHidden(true)
                            Text("Add row")
                        }
                    }
                }
                .font(.body.weight(.medium))
                Group {
                    if hasExisting || !hero.settings.isEnabled {
                        Menu {
                            Button("Custom row") { sheet = .add(.custom) }
                                .accessibilityIdentifier("home-add-collection")
                            if hasExisting {
                                Button("Existing row") { sheet = .add(.existing) }
                                    .accessibilityIdentifier("home-add-existing")
                            }
                            if !hero.settings.isEnabled {
                                Button("Hero") {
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
            .plozziOSPageActions()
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
        .plozzSheet(item: $sheet, onDismiss: {
            if landingRow != nil && visibleLanding == nil { cancelLanding() }
        }) { destination in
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
            .environment(\.ratingDiscovery, appModel.ratingDiscovery)
            .environment(\.cinemaPreviewSupport, appModel.cinemaPreviewSupport)
            .environment(\.homeRowEditAction, nil)
            .environment(\.homeRowAddOrigins, landing.origins)
            .homeEditorSnapshot(viewModel)
            .tint(palette.primaryText)
        }
    }

    private func positionedEditor(_ rows: PlozziOSHomeEditRows) -> some View {
        let target = revealRow.flatMap { rows.sections.enabled.contains($0) ? $0 : nil }
        return ScrollViewReader { scroll in
            editor(rows, onContentHeightChange: {
                // The lazy stack replaces estimated heights as distant rows mount.
                if let target, target == addedRow { scroll.scrollTo(target, anchor: .center) }
            })
                .onChange(of: visibleLanding) { _, id in
                    guard let id else { return }
                    landing.land(destination: { landingFrame }) { impact(id) }
                }
                .onChange(of: addedRow) { _, id in
                    if id == nil { cancelLanding() }
                }
                .onChange(of: impactRow) { _, id in
                    if id != nil { landing.cancel() }
                }
                .onChange(of: reduceMotion) { _, _ in cancelLanding() }
                .onChange(of: viewModel.recommendationScope?.id) { _, _ in cancelLanding() }
                .onChange(of: scenePhase) { _, phase in if phase != .active { cancelLanding() } }
                .onDisappear(perform: cancelLanding)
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
                .modifier(HomeEditCardSurfaces())
        }
    }

    private func cancelLanding() {
        landing.cancel()
        landingRow = nil
        impactRow = nil
    }

    private func impact(_ id: HomeRowID) {
        guard visibleLanding == id else { return }
        withAnimation(.spring(duration: 0.18, bounce: 0.12)) {
            impactRow = id
        } completion: {
            guard landingRow == id else { return }
            withAnimation(.spring(duration: 0.34, bounce: 0.25)) {
                impactRow = nil
                landingRow = nil
            }
        }
    }

    private func editor(_ arrangement: PlozziOSHomeEditRows, onContentHeightChange: @escaping () -> Void) -> some View {
        let rows = arrangement.rows
        let neighbors = landingRow.flatMap { id -> [HomeRowID: CGFloat]? in
            guard let index = rows.firstIndex(where: { $0.id == id }) else { return nil }
            var offsets: [HomeRowID: CGFloat] = [:]
            if index > 0 { offsets[rows[index - 1].id] = -1 }
            if index + 1 < rows.count { offsets[rows[index + 1].id] = 1 }
            return offsets
        }
        let pending = pendingRows.compactMapValues { sample in
            viewModel.pendingEditorRow(sample.row, scope: sample.scope)
        }
        let byID = Dictionary(presentations.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return HomeEditReorderScroll(
            rows: rows, viewport: viewport, canLift: sheet == nil && visibleLanding == nil,
            onScroll: { addedRow = nil; revealRow = nil }, onContentHeightChange: onContentHeightChange
        ) { offsets, destination in
            addedRow = nil
            let updated = OrderedVisibilityList.moving(
                fromOffsets: offsets, toOffset: destination, in: arrangement.sections
            )
            arrangement.save(updated, to: visibility)
        } header: {
            if hero.settings.isEnabled || !rows.isEmpty {
                Group {
                    if rows.count > 1 { Text("Tap to edit. Hold and drag rows to reorder.") }
                    else { Text("Tap to edit.") }
                }
                .settingsHelperText()
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, PlozziOSPageHeaderLayout.horizontalInset)
                .padding(.top, HomeEditCardLayout.gap)
                .padding(.bottom, HomeEditCardLayout.bottom)
                .modifier(HomeEditorChrome())
            }
            if hero.settings.isEnabled {
                PlozziOSHomeEditCard(title: Text("Hero"), identifier: "hero", moving: false, clipsPreview: false) {
                    sheet = .hero
                } remove: {
                    hero.settings.isEnabled = false
                } preview: { _ in
                    PlozziOSHomeHeroPreview(item: heroItem, spoilers: spoilers)
                } actions: { EmptyView() }
            }
        } card: { choice, lifted in
            let presentation = pending[choice.id] ?? byID[choice.id]
            let emptyMessage = emptyMessage(for: choice.id)
            let title = visibility.visibility.homeRowName(for: choice.id).map { Text(verbatim: $0) }
                ?? presentation?.choice.displayName ?? choice.displayName
            let pinned = visibility.visibility.shufflesRowsDaily && visibility.visibility.isRowPinned(choice.id)
            let rotating = choice.collectionSection?.rotatesDaily == true
            let arriving = landingRow == choice.id && !reduceMotion
            let waiting = arriving && impactRow == nil
            PlozziOSHomeEditCard(
                title: title, identifier: choice.id.presentationID,
                moving: !session.isEntering && !lifted && !arriving && sheet == nil && rows.count > 1,
                pinned: pinned, rotating: rotating, emptyMessage: emptyMessage
            ) {
                sheet = .row(choice.id)
            } remove: {
                apply(.hide, to: choice.id, in: arrangement)
            } preview: { heading in
                PlozziOSHomeRowPreview(
                    title: heading, presentation: presentation,
                    emptyMessage: emptyMessage, appModel: appModel, viewModel: viewModel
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
            .modifier(HomeRowMotion(
                id: choice.id, namespace: !lifted && presentation?.showsHomeMedia == true ? rowMotion : nil,
                featured: presentation?.appearance.style == .featured
            ))
            .onGeometryChange(for: CGRect?.self) { geometry in
                arriving ? geometry.frame(in: .global) : nil
            } action: { frame in
                if let frame, landingRow == choice.id { landingFrame = frame }
            }
            .onScrollVisibilityChange(threshold: 0.25) { visible in
                if visible, revealRow == choice.id { revealRow = nil }
            }
            .opacity(waiting ? 0 : 1)
            .scaleEffect(waiting && !landing.hasSnapshot ? 1.04 : 1)
            .transaction(value: waiting) { transaction in
                if landing.hasSnapshot { transaction.animation = nil }
            }
            .offset(y: (neighbors?[choice.id] ?? 0) * (impactRow == nil ? 0 : 6))
            .zIndex(arriving ? 1 : 0)
        }
        .onChange(of: Set(pendingRows.keys).subtracting(pending.keys)) { _, retired in
            for id in retired { pendingRows[id] = nil }
        }
    }

    private func emptyMessage(for id: HomeRowID) -> Text? {
        // A reorder refreshes Home without invalidating its last live result.
        guard id == .global(.continueWatching), viewModel.hasLiveContinueWatching,
              viewModel.rowFailures[.continueWatching] == nil, content.continueWatching.isEmpty else { return nil }
        return Text("Nothing to resume right now.")
    }

    @ViewBuilder
    private func page(
        _ destination: Sheet, rows: PlozziOSHomeEditRows, libraries: [AggregatedLibrary], accounts: [ResolvedAccount]
    ) -> some View {
        switch destination {
        case .options:
            HomeOptionsView(inventory: inventory, visibility: visibility, libraries: libraries, accounts: accounts)
        case let .add(kind):
            HomeAddRowDestination(
                kind, inventory: inventory, visibility: visibility, libraries: libraries,
                accounts: accounts, spoilerSettings: spoilers
            ) { id in
                cancelLanding()
                if kind == .custom, let origin = landing.origins[nil], let scope = origin.scope,
                   let section = origin.section, section.rowID == id, !origin.items.isEmpty {
                    let row = HomeCollectionRow(definition: section, items: origin.items)
                    if viewModel.pendingEditorRow(row, scope: scope) != nil {
                        pendingRows[id] = (scope, row)
                    }
                }
                if !reduceMotion, kind == .existing || id.isUpcoming || pendingRows[id] != nil {
                    landing.capture(source: kind == .existing ? id : nil, sizeClass: sizeClass, metrics: metrics)
                }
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
