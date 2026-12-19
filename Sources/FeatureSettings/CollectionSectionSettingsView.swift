#if canImport(SwiftUI)
import CoreModels
import CoreNetworking
import CoreUI
import MDBListService
import SwiftUI

struct CollectionSectionCreationView: View {
    let inventory: HomeSectionCatalogModel
    let visibility: HomeLibraryVisibilityModel
    let libraries: [AggregatedLibrary]
    let accounts: [ResolvedAccount]
    var spoilerSettings: SpoilerSettings = .default
    var source: HomeContentSource?
    var onAdded: ((HomeRowID) -> Void)?
    @State private var sectionID = UUID().uuidString

    var body: some View {
        CollectionSectionSettingsView(
            section: CollectionSection(id: sectionID, sources: source.map { [$0] } ?? []),
            isNew: true, inventory: inventory, visibility: visibility, libraries: libraries,
            accounts: accounts, spoilerSettings: spoilerSettings, onAdded: onAdded
        )
    }
}

struct CollectionSectionSettingsView: View {
    let isNew: Bool
    let original: CollectionSection
    let inventory: HomeSectionCatalogModel
    let visibility: HomeLibraryVisibilityModel
    let libraries: [AggregatedLibrary]
    let accounts: [ResolvedAccount]
    let spoilerSettings: SpoilerSettings
    let onAdded: ((HomeRowID) -> Void)?
    @State private var draft: CollectionSection
    @State private var previewSource: HomeContentSource.ID?
    @State private var upcomingCategories = UpcomingHomeCategory.all
    @State private var upcomingStyle: CollectionSection.CardStyle?
    @State private var preview: LoadState<[MediaItem]> = .idle
    @State private var previewFailure: AppError?
    @State private var previewHasMore = false
    @State private var loadedRequest: PreviewRequest?
    @State private var previewPager: HomeContentPager?
    @State private var pagerRequest: PreviewRequest?
    @State private var retry = 0
    @State private var choosingSource = false
    @State private var saveFailed = false
    @State private var preferencesSaveFailed = false
    #if os(tvOS)
    @State private var exitConfirmation = SettingsPageBackConfirmation()
    @Environment(HeroSettingsModel.self) private var hero: HeroSettingsModel?
    #endif
    @Environment(CardStyleSettingsModel.self) private var cards
    @Environment(\.homeContentSnapshot) private var homeSnapshot
    @Environment(\.mdbListService) private var mdbList
    @Environment(\.locale) private var locale
    @SettingsPageDismiss private var dismiss

    private var usesShowcase: Bool {
        #if os(tvOS)
        hero?.settings.followsFocus == true
        #else
        false
        #endif
    }

    private var presentedCardStyle: CollectionSection.CardStyle {
        usesShowcase ? draft.cardStyle.showcaseStyle : draft.cardStyle
    }

    // Previously saved collection rows keep their query and media-card presentation.
    private var createsUpcomingRow: Bool {
        isNew && draft.sources.count == 1 && draft.sources.first?.home == .upcoming
    }

    private var upcomingAppearance: HomeRowAppearance {
        .init(style: upcomingStyle, titleLogo: draft.titleLogo)
    }

    init(
        section: CollectionSection, isNew: Bool = false,
        inventory: HomeSectionCatalogModel, visibility: HomeLibraryVisibilityModel,
        libraries: [AggregatedLibrary], accounts: [ResolvedAccount],
        spoilerSettings: SpoilerSettings = .default, onAdded: ((HomeRowID) -> Void)? = nil
    ) {
        _draft = State(initialValue: section)
        self.original = section
        self.isNew = isNew
        self.inventory = inventory
        self.visibility = visibility
        self.libraries = libraries
        self.accounts = accounts
        self.spoilerSettings = spoilerSettings
        self.onAdded = onAdded
    }

    private struct PreviewRequest: Hashable {
        let sources: [HomeContentSource]
        let scope: UUID?
        let credentials: [String]
        let disabledLibraries: Set<String>
        let profile: ObjectIdentifier
        let connection: String?
        let allowsDiscovery: Bool
        let retry: Int
        let expandsRecentShelf: Bool
        var query: HomeContentQuery

        func sharesContent(with other: Self) -> Bool {
            sources == other.sources && scope == other.scope && credentials == other.credentials
                && disabledLibraries == other.disabledLibraries && profile == other.profile && retry == other.retry
                && expandsRecentShelf == other.expandsRecentShelf && connection == other.connection
                && allowsDiscovery == other.allowsDiscovery
        }
    }

    private var presented: CollectionSection {
        var result = draft.presented(accounts: accounts, visibility: visibility.visibility)
        if draft.rotatesDaily, let previewSource,
           let source = draft.availableSources(accounts: accounts, visibility: visibility.visibility)
            .first(where: { $0.id == previewSource }) {
            result.sources = [source]
        }
        return result
    }

    private var allowsDiscovery: Bool {
        guard let context = homeSnapshot?.mdbListHome else { return false }
        return context.isCurrent() && context.allowsDiscovery()
    }

    private var request: PreviewRequest {
        let sources = presented.sources
        let hasList = sources.contains { $0.mdbList != nil }
        return PreviewRequest(
            sources: sources, scope: homeSnapshot?.recommendationScope?.id,
            credentials: accounts.flatMap {
                [$0.account.id, $0.credentialRevision.rawValue.uuidString,
                 $0.provider.session.userID, $0.plexHomeUserID ?? ""]
            },
            disabledLibraries: visibility.visibility.disabledKeys,
            profile: ObjectIdentifier(visibility), connection: hasList ? mdbList?.connectionID : nil,
            allowsDiscovery: hasList && allowsDiscovery, retry: retry,
            expandsRecentShelf: !draft.query.isDefault && sources.contains { $0.expandsForSavedQuery(in: accounts) },
            query: draft.query
        )
    }

    var body: some View {
        HomeEditorPage(title: isNew ? Text("Create row") : Text("Edit row"), showsHeader: true) {
            SettingsSectionGroup {
                Button { choosingSource = true } label: {
                    if draft.sources.count == 1 {
                        let choice = HomeRowChoice(collectionSection: draft)
                        HomeEditorRowLabel(
                            title: Text("Sources"), subtitle: sourceDescription(choice),
                            value: draft.sources.first?.mdbList == nil ? nil : Text(verbatim: "MDBList"),
                            subtitleProvider: choice.homeEditorProvider(in: accounts)
                        )
                    } else {
                        SettingsDisclosureLabel { Text("Sources") } value: {
                            if !draft.sources.isEmpty { Text("\(draft.sources.count) selected") }
                        }
                    }
                }
                .settingsActionRow()
                .accessibilityIdentifier("collection-section-source")
                #if os(tvOS)
                .settingsPageEntryFocus()
                #endif
                if draft.sources.count > 1 { sourceDisplay }
                if allowsDiscovery, draft.sources.contains(where: { $0.mdbList != nil }) {
                    listVisibility
                }
                HomeRowNameField(
                    name: $draft.name, prompt: draft.localizedContentTitle.map(Text.init) ?? Text(verbatim: draft.contentTitle),
                    identifier: "collection-section-name", autosave: isNew ? nil : { value in
                        guard var saved = visibility.visibility.collectionSections.first(where: { $0.id == draft.id })
                        else { throw AppError.notFound }
                        saved.name = value
                        guard canSaveSources(saved) else { throw AppError.notFound }
                        try visibility.saveCollectionSection(saved, catalog: currentCatalog)
                        draft.name = value
                    })
                if !createsUpcomingRow {
                    SettingsMenuRow(title: "Sort", value: sortValue) {
                        HomeContentSortOptions(query: $draft.query)
                    }
                    .accessibilityIdentifier("collection-section-sort")
                    SettingsMenuRow(title: "Filter", value: filterValue) {
                        HomeContentFilterOptions(query: $draft.query)
                    }
                    .accessibilityIdentifier("collection-section-filter")
                }
                HomeRowLayoutFields(
                    style: Binding(get: { createsUpcomingRow ? upcomingStyle : draft.cardStyle }, set: { style in
                        upcomingStyle = style
                        if let style { draft.cardStyle = style }
                    }),
                    titleLogo: $draft.titleLogo, allowsDefault: createsUpcomingRow, showsLogo: true,
                    isShowcase: usesShowcase, showsPreviews: !createsUpcomingRow,
                    previewItem: layoutExample, spoilers: spoilerSettings
                )
            }
            if createsUpcomingRow {
                UpcomingRowFilters(included: $upcomingCategories)
                UpcomingRowEditorPreview(
                    title: draft.localizedTitle.map(Text.init) ?? Text(verbatim: draft.title),
                    sample: homeSnapshot?.layoutSample(for: .global(.upcoming), visibility: visibility.visibility),
                    included: upcomingCategories, appearance: upcomingAppearance, spoilers: spoilerSettings, isShowcase: usesShowcase
                )
                .homeRowAddSource()
            } else if !draft.sources.isEmpty {
                previewContent
                .padding(.top, 8)
                .accessibilityIdentifier("collection-section-preview")
            }
            #if os(tvOS)
            if isNew { explicitSaveAction }
            #elseif !os(iOS)
            explicitSaveAction
            #endif
            if !isNew {
                HomeRowRemoveAction {
                    do {
                        try visibility.setHomeSectionVisible(false, id: draft.rowID, catalog: currentCatalog)
                        dismiss()
                    } catch {
                        saveFailed = true
                        PlozzLog.app.error("Could not remove collection section")
                    }
                }
            }
            if saveFailed || preferencesSaveFailed {
                InlineErrorMessage(Text("Couldn't update this row. Try again."))
            }
            #if os(tvOS)
            if !isNew && preferencesSaveFailed {
                Button("Retry", action: saveExistingPreferences)
                    .plozzActionButton(role: .secondary)
            }
            #endif
        }
        #if os(iOS)
        .modifier(HomeEditorSaveAction(
            title: isNew ? Text("Add to Home") : Text("Save changes"),
            isEnabled: canSave,
            identifier: "collection-section-save", dismissAfterSave: onAdded == nil, action: save
        ))
        #elseif os(tvOS)
        .onChange(of: draft.cardStyle) { _, _ in saveExistingPreferences() }
        .onChange(of: draft.titleLogo) { _, _ in saveExistingPreferences() }
        .onChange(of: draft.sources) { _, _ in saveExistingPreferences() }
        .onChange(of: draft.rotatesDaily) { _, _ in saveExistingPreferences() }
        .onChange(of: draft.query) { _, _ in saveExistingPreferences() }
        .settingsPageBackConfirmation(isNew && draft != original ? exitConfirmation : nil)
        .alert("Save this row?", isPresented: $exitConfirmation.isPresented) {
            Button("Add to Home", action: saveAndDismiss)
                .disabled(!canSaveSources(draft))
            Button("Discard", role: .destructive, action: dismiss)
            Button("Keep Editing", role: .cancel) {}
        }
        #endif
        .settingsPageDestination(isPresented: $choosingSource) {
            HomeContentPickerView(
                selections: $draft.sources, inventory: inventory, visibility: visibility,
                libraries: libraries, accounts: accounts, allowsEmpty: isNew
            )
        }
        .onChange(of: draft.sources) { _, sources in
            previewSource = nil
            if sources.count < 2 { draft.rotatesDaily = false }
        }
        .task(id: request) { [request] in
            if !createsUpcomingRow { await loadPreview(request) }
        }
        .environment(\.plozzCardCaptionView, .home)
        .environment(\.plozzCardCaptionSettings, cards.captions)
        .environment(\.plozzArtworkSettings, cards.artwork)
        .environment(\.plozzLandscapeTitleLogo, draft.titleLogo)
    }

    private func sourceDescription(_ choice: HomeRowChoice) -> Text? {
        guard let source = draft.sources.first else { return nil }
        if source.mdbList != nil { return Text(verbatim: source.title) }
        if let library = libraries.first(where: { $0.key == source.libraryKey }), source.title != library.library.title {
            let title = source.localizedTitle.map(Text.init) ?? Text(verbatim: source.title)
            return title + Text(verbatim: " · \(library.library.title) · \(library.serverName)")
        }
        return choice.homeEditorSource(in: accounts)
    }

    @ViewBuilder private var sourceDisplay: some View {
        SettingsMenuRow(title: "Display", value: draft.rotatesDaily ? Text("Rotate daily") : Text("Combined")) {
            Picker("Display", selection: $draft.rotatesDaily) {
                Text("Combined").tag(false)
                Text("Rotate daily").tag(true)
            }
        }
        .accessibilityIdentifier("collection-section-display")
        .onChange(of: draft.rotatesDaily) { _, _ in previewSource = nil }
        let eligible = draft.availableSources(accounts: accounts, visibility: visibility.visibility)
        if draft.rotatesDaily, eligible.count > 1,
           let index = eligible.firstIndex(where: { $0.id == presented.sources.first?.id }) {
            Button { previewSource = eligible[(index + 1) % eligible.count].id } label: {
                HomeEditorRowLabel(
                    title: Text("Preview next source"), value: Text("\(index + 1) of \(eligible.count)"),
                    accessory: "arrow.clockwise"
                )
            }
            .settingsActionRow()
            .accessibilityIdentifier("collection-section-next-source")
        }
    }

    private var listVisibility: some View {
        let all = Binding(get: { draft.sources.contains(where: \.includesUnavailableTitles) }, set: { value in
            for index in draft.sources.indices where draft.sources[index].mdbList != nil {
                draft.sources[index].includesUnavailableTitles = value
            }
        })
        return SettingsMenuRow(title: "Show", value: all.wrappedValue ? Text("All titles") : Text("In my libraries")) {
            Picker("Show", selection: all) {
                Text("In my libraries").tag(false)
                Text("All titles").tag(true)
            }
        }
        .accessibilityIdentifier("collection-section-mdblist-visibility")
    }

    private var currentCatalog: HomeSectionCatalog {
        inventory.currentCatalog(libraries: libraries, accounts: accounts, visibility: visibility)
    }

    private var sortValue: Text {
        guard let sort = draft.query.sort else { return Text(draft.query.sortTitle) }
        return Text(LocalizedStringResource(
            "home.custom-row.sort-summary", defaultValue: "\(sort.field.displayName) · \(sort.direction.displayName)",
            comment: "Compact summary of the selected sort field and direction. Both placeholders are already localized."
        ))
    }

    private var filterValue: Text {
        draft.query.activeFilterCount == 0 ? Text("All") : Text(verbatim: draft.query.filterSummary(in: locale))
    }

    private var explicitSaveAction: some View {
        Button(action: saveAndDismiss) {
            Group {
                if isNew { Text("Add to Home") }
                else { Text("Save changes") }
            }
            .plozzPageActionLabel()
        }
        .plozzPageActionButton()
        .disabled(!canSaveSources(draft))
        .accessibilityIdentifier("collection-section-save")
    }

    private func saveAndDismiss() {
        do {
            try save()
            if onAdded == nil { dismiss() }
        } catch {
            saveFailed = true
            PlozzLog.app.error("Could not save collection section")
        }
    }

    #if os(tvOS)
    private func saveExistingPreferences() {
        guard !isNew else { return }
        do {
            guard var saved = visibility.visibility.collectionSections.first(where: { $0.id == draft.id })
            else { throw AppError.notFound }
            saved.cardStyle = draft.cardStyle
            saved.titleLogo = draft.titleLogo
            saved.sources = draft.sources
            saved.rotatesDaily = draft.rotatesDaily
            saved.query = draft.query
            guard canSaveSources(saved) else { throw AppError.notFound }
            try visibility.saveCollectionSection(saved, catalog: currentCatalog)
            preferencesSaveFailed = false
        } catch {
            preferencesSaveFailed = true
            PlozzLog.app.error("Could not autosave collection preferences")
        }
    }
    #endif

    private var canSave: Bool {
        var normalizedDraft = draft
        normalizedDraft.name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        var saved = visibility.visibility.collectionSections.first { $0.id == draft.id } ?? original
        saved.name = saved.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return canSaveSources(draft) && (isNew || normalizedDraft != saved)
    }

    private func save() throws {
        guard canSaveSources(draft) else { throw AppError.notFound }
        if createsUpcomingRow {
            let id = try visibility.addUpcomingRow(
                name: draft.name, categories: upcomingCategories, appearance: upcomingAppearance, catalog: currentCatalog
            )
            onAdded?(id)
        } else {
            try visibility.saveCollectionSection(draft, catalog: currentCatalog)
            onAdded?(draft.rowID)
        }
    }

    private func canSaveSources(_ section: CollectionSection) -> Bool {
        !section.sources.isEmpty && section.sources.allSatisfy(\.isValid)
            && !section.availableSources(accounts: accounts, visibility: visibility.visibility).isEmpty
    }

    private var currentPreview: LoadState<[MediaItem]> {
        draft.sources.isEmpty ? .empty : loadedRequest == request ? preview : .loading
    }

    // Catalog-only entries can have IDs but no artwork. Keep the actual rail in list order.
    private var layoutExample: MediaItem? {
        guard let items = currentPreview.value else { return nil }
        return items.first { !$0.artworkReferences(for: .poster).isEmpty }
            ?? items.first { !$0.artworkReferences(for: .homeHero).isEmpty }
            ?? items.first
    }

    @ViewBuilder
    private var previewContent: some View {
        if let previewFailure, loadedRequest == request {
            InlineErrorMessage(Text(previewFailure.userMessage))
            Button("Retry") { retry += 1 }.plozzActionButton(role: .secondary)
        }
        switch currentPreview {
        case .idle, .loading:
            ProgressView("Loading…")
        case .empty:
            Text("No titles in this row.").plozzForeground(.secondary)
        case let .failed(error):
            InlineErrorMessage(Text(error.userMessage))
            Button("Retry") { retry += 1 }.plozzActionButton(role: .secondary)
        case let .loaded(items):
            HomeRowPreviewView(
                title: presented.localizedTitle.map(Text.init) ?? Text(verbatim: presented.title),
                items: items, style: presentedCardStyle, spoilers: spoilerSettings,
                hasMore: previewHasMore, isShowcase: usesShowcase
            )
            .homeRowAddSource(section: presented, items: Array(items.prefix(8)))
            #if !os(tvOS)
            .padding(.horizontal, -24)
            #endif
            .accessibilityIdentifier("collection-section-preview-cards")
        }
    }

    private func loadPreview(_ requested: PreviewRequest) async {
        guard !Task.isCancelled, request == requested else { return }
        // Returning from Manage Sources restarts the view task, not the preview query.
        if loadedRequest == requested, preview.value != nil, previewFailure == nil { return }
        loadedRequest = requested
        preview = .loading
        previewFailure = nil
        guard !requested.sources.isEmpty else { preview = .empty; return }
        do {
            let accounts = accounts
            let settings = visibility.visibility
            let homeSnapshot = homeSnapshot
            let sources = requested.sources.filter { $0.isAvailable(accounts: accounts, visibility: settings) }
            guard !sources.isEmpty else { throw AppError.notFound }
            let session = HomeContentPageLoader.Session(
                accounts: accounts, visibility: settings,
                recommendationScope: homeSnapshot?.recommendationScope, refreshRecommendations: retry > 0,
                expandsRecentlyAdded: !requested.query.isDefault, mdbListHome: homeSnapshot?.mdbListHome,
                homeSnapshot: { kind in
                    guard let homeSnapshot else { throw AppError.notFound }
                    return try await homeSnapshot.contentSnapshot(for: kind, visibility: settings)
                }
            )
            let pager = HomeContentPager(sources: sources, serverInfo: accounts.sourceServerInfo()) { source, start, limit in
                let provider = accounts.first(where: source.matches)?.provider.kind
                let captured = await HTTPResponseDiagnostics.capture {
                    try await PerformanceDiagnostics.$provider.withValue(provider) {
                        try await HTTPResponseDiagnostics.$route.withValue(.homeContentPage) {
                            try await session.load(source, start: start, limit: limit)
                        }
                    }
                }
                if case let .failure(error) = captured.result, !captured.isCancelled {
                    LibraryDiagnosticJournal.shared.recordHomeContent(
                        source: source, provider: provider, start: start, limit: limit,
                        snapshotAvailable: homeSnapshot != nil,
                        failure: .init(
                            section: .browse, error: (error as? AppError) ?? .unknown(""),
                            responses: captured.responses, paging: captured.paging,
                            transport: captured.transport, http: captured.http
                        )
                    )
                }
                return try captured.result.get()
            }
            let activePager: HomeContentPager
            if pagerRequest?.sharesContent(with: requested) == true, let previewPager {
                activePager = previewPager
            } else {
                previewPager = pager
                pagerRequest = requested
                activePager = pager
            }
            guard homeSnapshot?.recommendationScope?.isActive != false else { throw CancellationError() }
            let page = try await activePager.load(
                limit: 20, query: requested.query,
                watchlistDates: requested.sources.count == 1 && requested.sources.first?.home == .watchlist
            )
            try Task.checkCancellation()
            guard homeSnapshot?.recommendationScope?.isActive != false else { throw CancellationError() }
            guard request == requested else { return }
            let items = Array(page.items.prefix(20))
            previewHasMore = page.hasMore || page.items.count > items.count
            previewFailure = sources.compactMap { page.failures[$0.id] }.first
            if previewFailure != nil { PlozzLog.app.error("Some custom row preview sources could not be loaded") }
            if items.isEmpty, let failure = previewFailure {
                preview = .failed(failure)
                previewFailure = nil
            } else {
                preview = items.isEmpty ? .empty : .loaded(items)
            }
        } catch {
            guard !Task.isCancelled, request == requested else { return }
            // A provider can cancel without SwiftUI replacing this task.
            let failure = error is CancellationError ? AppError.cancelled : (error as? AppError) ?? .invalidResponse
            preview = .failed(failure)
            if failure != .cancelled { PlozzLog.app.error("Could not load collection section preview") }
        }
    }
}
#endif
