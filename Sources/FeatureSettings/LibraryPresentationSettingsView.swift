#if canImport(SwiftUI)
import CoreModels
import CoreUI
import SwiftUI

public struct LibraryPresentationSettingsView: View {
    public static func supportsEditing(_ library: AggregatedLibrary) -> Bool {
        library.providerKind != .mediaShare
            && [.movie, .series, .mixedLibrary, .video, .collection].contains(library.library.kind)
    }

    @Bindable private var model: LibraryPresentationSettingsModel
    private let cards: CardStyleSettingsModel
    private let visibility: HomeLibraryVisibilityModel
    private let accounts: [ResolvedAccount]
    private let loader: any LibraryPresentationLoading
    @State private var discovery: LibraryPresentationDiscovery?
    @State private var discoveryScope: HomeSectionCatalogModel.RequestID?
    @State private var reloadRevision = 0
    #if os(iOS)
    @State private var selectedLibrary: AggregatedLibrary?
    @State private var choosingLibrary = false
    @State private var query = ""
    @Environment(\.locale) private var locale
    #endif
    @Environment(SettingsSearchRequest.self) private var searchRequest: SettingsSearchRequest?

    private struct DiscoveryRequest: Equatable {
        let scope: HomeSectionCatalogModel.RequestID
        let revision: Int
    }

    public init(
        model: LibraryPresentationSettingsModel, cards: CardStyleSettingsModel, visibility: HomeLibraryVisibilityModel,
        accounts: [ResolvedAccount], loader: any LibraryPresentationLoading, initialLibrary: AggregatedLibrary? = nil
    ) {
        self.model = model
        self.cards = cards
        self.visibility = visibility
        self.accounts = accounts
        self.loader = loader
        #if os(iOS)
        _selectedLibrary = State(initialValue: initialLibrary)
        #endif
    }

    private var requestID: HomeSectionCatalogModel.RequestID {
        HomeSectionCatalogModel.requestID(libraries: [], accounts: accounts, visibility: visibility)
    }

    public var body: some View {
        #if os(iOS)
        if let library = selectedLibrary, visibility.isEnabled(library.key),
           let account = accounts.first(where: { $0.account.id == library.accountID }) {
            LibraryDisplaySettingsView(
                library: library, account: account, model: model, loader: loader,
                chooseLibrary: { query = ""; choosingLibrary = true }
            )
            .id([library.key, account.credentialRevision.rawValue.uuidString,
                 account.provider.session.userID, account.plexHomeUserID ?? ""])
            .plozzSheet(isPresented: $choosingLibrary) {
                NavigationStack {
                    libraryPicker.toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Close", systemImage: "xmark") { choosingLibrary = false }
                        }
                    }
                }
            }
        } else {
            libraryPicker
        }
        #else
        if searchRequest?.targetID == "library-tab-layout" {
            LibraryNavigationSettingsView(model: model)
        } else {
            content
        }
        #endif
    }

    #if os(iOS)
    private var libraryPicker: some View {
        SettingsPageScroll {
            HomeRowSearchField(prompt: "Search libraries or sources", query: $query)
                .settingsSearchAnchor("edit-library")
            libraryChoices
        }
        .navigationTitle("Choose library")
        .task(id: DiscoveryRequest(scope: requestID, revision: reloadRevision)) {
            await discoverLibraries()
        }
    }
    #else
    private var content: some View {
        HomeEditorPage(title: Text("Libraries"), showsHeader: true) {
            HomeEditorLink {
                LibraryNavigationSettingsView(model: model)
            } label: {
                HomeEditorRowLabel(
                    title: Text("Library Navigation"),
                    subtitle: Text("Tab order and visibility apply to all libraries."),
                    titleSymbol: "arrow.up.arrow.down"
                )
            }
            .accessibilityIdentifier("library-navigation-settings")
            #if os(tvOS)
            SettingsFormGroup(title: Text("Page appearance"), hasGroupedContent: true) {
                SettingsConnectedControlGroups {
                    VStack(alignment: .leading, spacing: SettingsFormMetrics.relatedControlSpacing) {
                        Text("Recommended Page").font(.headline)
                        HeroLogoSizeControl(
                            size: $model.settings.logoSize, textSize: $model.settings.textSize,
                            surface: .showcase, showsLibraryPreview: true
                        )
                    }
                    CardCaptionSettingsLink(cards: cards, scope: .libraries, visibility: visibility)
                }
            }
            #else
            SettingsSectionGroup("Page appearance") {
                CardCaptionSettingsLink(cards: cards, scope: .libraries, visibility: visibility)
            }
            #endif
            Text("Libraries")
                .font(.headline)
                .padding(.top)
                .accessibilityAddTraits(.isHeader)
            libraryChoices
        }
        .task(id: DiscoveryRequest(scope: requestID, revision: reloadRevision)) {
            await discoverLibraries()
        }
    }

    #endif

    @ViewBuilder private var libraryChoices: some View {
        if discoveryScope == requestID, let discovery {
            let libraries = discovery.libraries.filter {
                visibility.isEnabled($0.key) && Self.supportsEditing($0)
            }
            #if os(iOS)
            let matches = libraries.filter { library in
                let title = library.library.localizedTitle.map { SettingsSearchLabel.localized($0).resolved(locale: locale) }
                let text = [title ?? library.library.title, library.serverName, library.accountName].joined(separator: " ")
                return query.split(whereSeparator: \.isWhitespace).allSatisfy { text.localizedStandardContains(String($0)) }
            }
            if !matches.isEmpty {
                SettingsSectionGroup {
                    ForEach(matches) { library in
                        Button {
                            selectedLibrary = library
                            choosingLibrary = false
                        } label: {
                            HomeEditorRowLabel(
                                title: library.library.displayName,
                                subtitle: Text(verbatim: library.serverName), subtitleProvider: library.providerKind
                            )
                        }
                        .settingsActionRow()
                    }
                }
            } else if !libraries.isEmpty {
                Text("No matching libraries.").settingsHelperText()
            }
            #else
            ForEach(libraries, id: \.key) { library in
                if let account = accounts.first(where: { $0.account.id == library.accountID }) {
                    HomeEditorLink {
                        LibraryDisplaySettingsView(
                            library: library, account: account, model: model, loader: loader
                        )
                        .id([
                            library.key, account.credentialRevision.rawValue.uuidString,
                            account.provider.session.userID, account.plexHomeUserID ?? ""
                        ])
                    } label: {
                        HomeEditorRowLabel(
                            title: library.library.displayName,
                            subtitle: Text(verbatim: library.serverName),
                            subtitleProvider: library.providerKind
                        )
                    }
                }
            }
            #endif
            if libraries.isEmpty, discovery.failures.isEmpty {
                Text("No libraries available.")
                    .foregroundStyle(.secondary)
            }
            if !discovery.failures.isEmpty {
                InlineErrorMessage(Text("Some libraries couldn't be loaded."))
                Button("Try Again") { reloadRevision += 1 }
            }
        } else {
            ProgressView()
        }
    }

    private func discoverLibraries() async {
        let scope = requestID
        let result = await loader.libraries(accounts: accounts)
        guard !Task.isCancelled else { return }
        discovery = result
        discoveryScope = scope
    }
}

#if os(iOS)
private struct LibraryCoverPreview: View {
    let library: AggregatedLibrary
    let account: ResolvedAccount
    let layout: CollectionCoverLayout
    @State private var sample: LoadState<[MediaItem]> = .loading
    @State private var revision = 0

    var body: some View {
        Group {
            switch sample {
            case .idle, .loading: ProgressView("Loading…")
            case .empty: Text("No collections").settingsHelperText()
            case .loaded(let items): LibraryCoverStrip(items: items, layout: layout)
            case .failed(let error):
                InlineErrorMessage(Text(error.userMessage))
                Button("Retry") { revision += 1 }.plozzInlineActionButton()
            }
        }
        .task(id: revision) {
            sample = .loading
            do {
                let request = PageRequest(limit: CollectionCoverLayout.sampleLimit)
                let page = try await library.library.kind == .collection
                    ? account.provider.items(in: library.library.id, kind: .collection, page: request)
                    : account.provider.collections(in: library.library.id, page: request)
                try Task.checkCancellation()
                let items = try await CollectionCoverArtwork.preparing(Array(page.items.prefix(request.limit)))
                try Task.checkCancellation()
                sample = items.isEmpty ? .empty : .loaded(items)
            } catch {
                guard !Task.isCancelled else { return }
                sample = .failed(error is CancellationError ? .cancelled : (error as? AppError) ?? .invalidResponse)
            }
        }
    }
}

private struct LibraryCoverStrip: View {
    let items: [MediaItem]
    let layout: CollectionCoverLayout
    @Environment(\.plozzMetrics) private var metrics
    @State private var width: CGFloat = 0

    var body: some View {
        let landscape = layout.style(for: items) == .landscape
        let style: PosterCardView.Style = landscape ? .landscape : .poster
        let spacing = PlozziOSMediaRailLayout.visibleGap(metrics: metrics)
        let size = metrics.artworkSize(for: style)
        let count = MediaRailLayout.wholeCards(available: width, preferredSlot: size.width, spacing: spacing)
        let slot = MediaRailLayout.slotWidth(available: width, count: count, spacing: spacing)
        let height = slot * size.height / size.width
        // Measure the viewport, never the wider strip containing the partial last card.
        Color.clear
            .frame(height: height)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .overlay(alignment: .leading) {
                HStack(spacing: spacing) {
                    ForEach(items.prefix(count + 1), id: \.stablePresentationID) { item in
                        PosterCardView(item: item, style: style, enablesAsyncArtworkFallback: false) {}
                            .artworkOnly(cornerRadius: MobileSettingsMetrics.previewContentCornerRadius,
                                         playbackTextSize: 0, playbackInset: 0, showsPlaybackIndicators: false)
                            .frame(width: size.width, height: size.height)
                            .scaleEffect(slot / size.width)
                            .frame(width: slot, height: height)
                    }
                }
                .fixedSize()
            }
            .clipped()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

public struct LibraryTabControls: View {
    let model: LibraryPresentationSettingsModel
    let cards: CardStyleSettingsModel
    let visibility: HomeLibraryVisibilityModel
    @State private var isLifting = false
    @State private var selected: LibraryContentMode?

    public init(model: LibraryPresentationSettingsModel, cards: CardStyleSettingsModel, visibility: HomeLibraryVisibilityModel) {
        self.model = model
        self.cards = cards
        self.visibility = visibility
    }

    public var body: some View {
        let available = LibraryContentMode.allCases.map(\.rawValue)
        let sections = model.settings.navigation.sections(available: available)
        let tabs = sections.enabled.compactMap(LibraryContentMode.init(rawValue:))
        SettingsSectionGroup("Library tabs") {
            if sections.enabled != available {
                Button("Reset") { model.settings.navigation = .init() }
                    .plozzInlineActionButton()
                    .accessibilityLabel("Reset library tabs")
            }
        } content: {
            PlozzContentTabs(
                options: tabs, id: \.self,
                selection: selected.flatMap { tabs.contains($0) ? $0 : nil } ?? tabs.first,
                horizontalInset: MobileSettingsMetrics.previewGridInset, title: { Text($0.displayName) },
                tabIdentifier: { "library-tab-preview-\($0.rawValue)" }
            ) { selected = $0 }
            .onChange(of: tabs) { _, _ in selected = nil }
            .settingsRowInsets(horizontal: 0, vertical: MobileSettingsMetrics.controlVerticalInset)
            LiftableReorderList(
                sections: sections, disabledSectionTitle: "Hidden", disabledPlaceholder: "No hidden tabs",
                isLifting: $isLifting,
                requiredEnabled: sections.enabled.count == 1 ? Set(sections.enabled) : [],
                row: { key in
                    .init(title: LibraryContentMode(rawValue: key).map { Text($0.displayName) } ?? Text(verbatim: key))
                },
                onChange: { model.settings.navigation.apply($0, available: available) }
            )
            .mobileVisibilityButtons()
            .settingsRowInsets(horizontal: 0, vertical: 0)
            CardCaptionSettingsLink(cards: cards, scope: .libraries, visibility: visibility)
        } footer: {
            Text("Each library shows only the tabs it supports.")
        }
        .settingsSearchAnchor("library-tab-layout")
    }
}
#endif

struct LibraryNavigationSettingsView: View {
    @Bindable var model: LibraryPresentationSettingsModel
    @State private var isLifting = false

    var body: some View {
        HomeEditorPage(title: Text("Library Navigation"), showsHeader: true) {
            let available = LibraryContentMode.allCases.map(\.rawValue)
            let sections = model.settings.navigation.sections(available: available)
            LiftableReorderList(
                sections: sections, disabledSectionTitle: "Hidden", disabledPlaceholder: "No hidden tabs",
                isLifting: $isLifting,
                requiredEnabled: sections.enabled.count == 1 ? Set(sections.enabled) : [],
                row: { id in
                    .init(
                        title: LibraryContentMode(rawValue: id).map { Text($0.displayName) } ?? Text(verbatim: id),
                        symbolName: "rectangle.on.rectangle"
                    )
                },
                onChange: { model.settings.navigation.apply($0, available: available) }
            )
            .settingsSearchAnchor("library-tab-layout")
            Text("Each library shows only the tabs it supports. Browse stays available if all its other tabs are hidden.")
                .settingsHelperText()
            Button("Reset Navigation") { model.settings.navigation = .init() }
                .disabled(isLifting)
        }
    }
}

struct LibraryDisplaySettingsView: View {
    let library: AggregatedLibrary
    let account: ResolvedAccount
    let model: LibraryPresentationSettingsModel
    let loader: any LibraryPresentationLoading
    var chooseLibrary: (() -> Void)? = nil
    @State private var state: LoadState<[LibrarySection]> = .idle
    @State private var diagnostic: LibraryLoadDiagnostic?
    @State private var reloadRevision = 0
    @State private var isLifting = false

    var showsRecommendedRows: Bool {
        [.movie, .series, .mixedLibrary, .video].contains(library.library.kind)
    }

    var showsCollectionCovers: Bool {
        library.library.kind == .collection
            || ([.movie, .series].contains(library.library.kind)
                && (account.provider as? any CapabilityReporting)?.capabilities.contains(.libraryCollections) == true)
    }

    var collectionCoverSelection: Binding<CollectionCoverLayout> {
        let address = LibraryPresentationSettings.collectionCoverAddress(
            accountID: library.accountID, libraryID: library.library.id
        )
        return Binding(
            get: { model.settings.collectionCoverLayout(at: address) },
            set: { model.settings.collectionCoverLayouts[address] = $0 }
        )
    }

    private var choices: [LibrarySection] {
        var rows = state.value ?? []
        if !rows.contains(where: { $0.id == "continueWatching" }) {
            rows.insert(.init(
                id: "continueWatching", title: "Continue Watching", localizedTitle: "Continue Watching"
            ), at: 0)
        }
        if !rows.contains(where: { $0.id == "recentlyAdded" }) {
            rows.append(.init(id: "recentlyAdded", title: "Recently Added", localizedTitle: "Recently Added"))
        }
        return rows
    }

    var body: some View {
        HomeEditorPage(title: chooseLibrary == nil ? library.library.displayName : Text("Edit library"), showsHeader: true) {
            #if os(iOS)
            if let chooseLibrary {
                SettingsSectionGroup("Library") {
                    Button(action: chooseLibrary) {
                        HomeEditorRowLabel(
                            title: library.library.displayName,
                            subtitle: Text(verbatim: library.serverName), subtitleProvider: library.providerKind
                        )
                    }
                    .settingsActionRow()
                    .settingsSearchAnchor("edit-library")
                    .accessibilityIdentifier("edit-library-choose")
                }
            }
            #endif
            if showsCollectionCovers {
                SettingsSectionGroup {
                    CollectionCoverLayoutPicker(selection: collectionCoverSelection, title: "Collection covers").settingsSearchAnchor("library-covers")
                    #if os(iOS)
                    LibraryCoverPreview(library: library, account: account, layout: collectionCoverSelection.wrappedValue)
                        .settingsPreviewRow()
                    #endif
                }
                #if !os(iOS)
                .accessibilityIdentifier("library-collection-covers")
                #endif
            }
            if showsRecommendedRows {
                #if !os(iOS)
                Text("Recommended Page Rows").font(.headline)
                #endif
                switch state {
                case .idle, .loading:
                    ProgressView()
                case .loaded, .empty:
                    rowEditor
                case .failed(let error):
                    InlineErrorMessage(Text(error.userMessage))
                    retry
                }
                if let error = diagnostic?.failures.first?.error, state.value != nil {
                    InlineErrorMessage(Text(error.userMessage))
                    retry
                }
            }
        }
        .task(id: reloadRevision) {
            guard showsRecommendedRows else { return }
            if state.value == nil { state = .loading }
            let result = await loader.recommendations(library: library, account: account)
            guard !Task.isCancelled else { return }
            state = result.state
            diagnostic = result.diagnostic
        }
    }

    private var retry: some View {
        ContentFailureActions(report: diagnostic.map(PlaybackDiagnosticReport.library)) {
            reloadRevision += 1
        }
        .disabled(isLifting)
    }

    private var rowAddress: String {
        LibraryPresentationSettings.rowAddress(accountID: library.accountID, libraryID: library.library.id)
    }

    private var rowEditor: some View {
        let available = choices.map(\.id)
        let address = rowAddress
        let layout = model.settings.recommendedRows[address] ?? .init()
        let sections = layout.sections(available: available)
        return VStack(alignment: .leading, spacing: 20) {
            let list = LiftableReorderList(
                sections: sections,
                disabledSectionTitle: "Hidden", disabledPlaceholder: "No hidden rows",
                isLifting: $isLifting,
                row: { id in
                    .init(
                        title: choices.first(where: { $0.id == id })?.displayName ?? Text(verbatim: id),
                        symbolName: chooseLibrary == nil ? "rectangle.grid.1x2" : nil
                    )
                },
                onChange: { sections in
                    var updated = model.settings.recommendedRows[address] ?? .init()
                    updated.apply(sections, available: available)
                    model.settings.recommendedRows[address] = updated
                }
            )
            #if os(iOS)
            SettingsSectionGroup("Recommended rows") {
                if model.settings.recommendedRows[address] != nil {
                    Button("Reset") { model.settings.recommendedRows.removeValue(forKey: address) }
                        .plozzInlineActionButton()
                        .accessibilityLabel("Reset recommended rows")
                }
            } content: {
                list.mobileVisibilityButtons().settingsRowInsets(horizontal: 0, vertical: 0)
            } footer: {
                Text("Changes apply only to this library's Recommended page, not Home.")
            }
            .settingsSearchAnchor("recommended-row-layout")
            #else
            list.settingsSearchAnchor("recommended-row-layout")
            #endif
            ForEach(choices.filter { CollectionCoverLayout.isCollectionGroup($0.items) }) { row in
                let coverAddress = LibraryPresentationSettings.collectionCoverAddress(
                    accountID: library.accountID, libraryID: library.library.id, rowID: row.id
                )
                SettingsSectionGroup {
                    row.displayName.font(.headline)
                    CollectionCoverLayoutPicker(selection: Binding(
                        get: { model.settings.collectionCoverLayout(at: coverAddress) },
                        set: { model.settings.collectionCoverLayouts[coverAddress] = $0 }
                    )).settingsSearchAnchor("recommended-row-covers")
                    #if os(iOS)
                    LibraryCoverStrip(items: row.items, layout: model.settings.collectionCoverLayout(at: coverAddress))
                        .settingsPreviewRow()
                    #endif
                }
                .disabled(isLifting)
            }
            #if !os(iOS)
            Text("Changes apply only to this library's Recommended page, not Home.")
                .settingsHelperText()
            Button("Reset Rows") { model.settings.recommendedRows.removeValue(forKey: address) }
                .disabled(isLifting)
            #endif
        }
    }
}
#endif
