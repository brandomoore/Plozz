#if canImport(SwiftUI)
import SwiftUI
import CoreModels
import CoreNetworking
import CoreUI

struct HomeEditorPage<HeaderActions: View, Content: View>: View {
    let title: Text
    var showsHeader = false
    @ViewBuilder var headerActions: () -> HeaderActions
    @ViewBuilder var content: () -> Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: pageSpacing) {
                #if os(tvOS)
                if showsHeader { SettingsPageHeader(title, trailing: headerActions) }
                #endif
                content()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            #if os(tvOS)
            .padding(.horizontal, SettingsFormMetrics.pageInset)
            .padding(.top, SettingsFormMetrics.pageTopInset)
            .padding(.bottom, SettingsFormMetrics.pageBottomInset)
            #endif
        }
        .navigationTitle(title)
        #if os(iOS)
        .settingsPageSurface()
        #endif
        #if os(tvOS)
        .scrollClipDisabled()
        .toggleStyle(SettingsSwitchToggleStyle())
        .toolbar(.hidden, for: .tabBar)
        #endif
    }

    private var pageSpacing: CGFloat {
        #if os(tvOS)
        SettingsFormMetrics.navigationRowSpacing
        #else
        12
        #endif
    }
}

extension HomeEditorPage where HeaderActions == EmptyView {
    init(title: Text, showsHeader: Bool = false, @ViewBuilder content: @escaping () -> Content) {
        self.init(title: title, showsHeader: showsHeader, headerActions: { EmptyView() }, content: content)
    }
}

#if os(iOS)
struct HomeEditorSaveAction: ViewModifier {
    var title: Text = Text("Save changes")
    let isEnabled: Bool
    let identifier: String
    var dismissAfterSave = true
    let action: @MainActor () async throws -> Void
    @State private var isSaving = false
    @State private var saveFailed = false
    @SettingsPageDismiss private var dismiss

    func body(content: Content) -> some View {
        content
            .disabled(isSaving)
            .onSubmit(submit)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(action: submit) {
                        if isSaving {
                            ProgressView()
                        } else {
                            Label { title } icon: { Image(systemName: "checkmark") }
                                .labelStyle(.iconOnly)
                        }
                    }
                    .accessibilityLabel(isSaving ? Text("Saving…") : title)
                    .accessibilityIdentifier(identifier)
                    .disabled(!isEnabled || isSaving)
                }
            }
            .task(id: isSaving) {
                guard isSaving else { return }
                defer { isSaving = false }
                do {
                    try Task.checkCancellation()
                    try await action()
                    try Task.checkCancellation()
                    if dismissAfterSave { dismiss() }
                } catch is CancellationError {
                    // Leaving an editor cancels its pending save, not the next page.
                } catch {
                    saveFailed = true
                    PlozzLog.app.error("Could not save settings editor")
                }
            }
            .alert("Couldn't save changes", isPresented: $saveFailed) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("Try again.")
            }
    }

    private func submit() {
        guard isEnabled, !isSaving else { return }
        isSaving = true
    }
}
#endif

struct HomeEditorLink<Destination: View, Label: View>: View {
    @ViewBuilder let destination: () -> Destination
    @ViewBuilder let label: () -> Label
    #if !os(tvOS)
    @State private var isPresented = false
    #endif

    var body: some View {
        #if os(tvOS)
        SettingsPageLink(destination: destination) {
            label().padding(16)
        }
            .buttonStyle(SettingsFocusButtonStyle(size: .navigation))
        #else
        Button { isPresented = true } label: {
            label().padding(14)
                .settingsGroupSurface(cornerRadius: 12)
                .contentShape(Rectangle())
        }
            .buttonStyle(.plain)
            .navigationDestination(isPresented: $isPresented, destination: destination)
        #endif
    }
}

struct HomeEditorRowLabel: View {
    let title: Text
    var subtitle: Text? = nil
    var value: Text? = nil
    var accessory: String? = "chevron.forward"
    var selectionNumber: Int?
    var titleSymbol: String? = nil
    var subtitleProvider: ProviderKind? = nil
    var mediaShareTransport: MediaShareTransportKind? = nil
    @ScaledMetric(relativeTo: .footnote) private var sourceMarkSize: CGFloat = 20

    var body: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    title.font(.body.weight(.medium))
                    if let titleSymbol {
                        Image(systemName: titleSymbol)
                            .font(.footnote)
                            .settingsRowSecondary()
                            .accessibilityHidden(true)
                    }
                    if subtitle != nil, let value {
                        Spacer(minLength: 0)
                        value.settingsRowSecondary()
                    }
                }
                if let subtitle {
                    HStack(spacing: 6) {
                        if let subtitleProvider {
                            ProviderBrandMark(
                                provider: subtitleProvider, size: sourceMarkSize, showsBackground: false,
                                mediaShareTransport: mediaShareTransport
                            )
                            .accessibilityHidden(true)
                        }
                        subtitle.font(SettingsRowMetrics.descriptionFont).settingsRowSecondary()
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if subtitle == nil, let value {
                value.settingsRowSecondary()
            }
            if let accessory {
                Image(systemName: accessory).font(.footnote).settingsRowSecondary().accessibilityHidden(true)
            } else if let selectionNumber {
                Text(selectionNumber, format: .number)
                    .font(.footnote.bold())
                    .frame(minWidth: 28, minHeight: 28)
                    .background(.primary.opacity(0.15), in: Circle())
            }
        }
        .multilineTextAlignment(.leading)
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }
}

extension HomeRowChoice {
    var homeEditorTitle: Text { localizedTitle.map(Text.init) ?? Text(verbatim: title) }
    func homeEditorTitle(in visibility: HomeLibraryVisibility) -> Text {
        visibility.homeRowName(for: id).map { Text(verbatim: $0) } ?? homeEditorTitle
    }
    func homeEditorProvider(in accounts: [ResolvedAccount]) -> ProviderKind? {
        library?.providerKind ?? serverRow?.providerKind
            ?? collectionSection.flatMap { section in
                section.sources.count == 1
                    ? section.sources.first.flatMap { source in accounts.first(where: source.matches)?.account.server.provider }
                    : nil
            }
    }

    func homeEditorSource(in accounts: [ResolvedAccount]) -> Text? {
        if library == nil, let collectionSection, collectionSection.sources.count == 1,
           let source = collectionSection.sources.first, let account = accounts.first(where: source.matches) {
            return (source.localizedTitle.map(Text.init) ?? Text(verbatim: source.title))
                + Text(verbatim: " · \(account.account.server.name)")
        }
        return homeEditorSource
    }

    @ViewBuilder var homeEditorProviderMark: some View {
        if let provider = library?.providerKind ?? serverRow?.providerKind {
            ProviderBrandMark(
                provider: provider, size: 32, showsBackground: false,
                mediaShareTransport: library?.transportKind
            )
            .frame(width: 36)
            .accessibilityHidden(true)
        }
    }

    var homeEditorSource: Text? {
        if let library {
            return library.library.displayName + Text(verbatim: " · \(library.serverName)")
        }
        if let serverRow { return Text(verbatim: serverRow.serverName) }
        if let collectionSection {
            return collectionSection.localizedContentTitle.map(Text.init) ?? Text(verbatim: collectionSection.contentTitle)
        }
        if id == .discovery { return Text("Discovery") }
        if id.isUpcoming { return nil }
        return id == .liveTV ? Text("All live sources") : Text("All libraries")
    }
}

struct HomeSectionChoiceLabel: View {
    let choice: HomeRowChoice
    var accessory = "chevron.forward"
    var accounts: [ResolvedAccount] = []
    var visibility: HomeLibraryVisibility = .default

    var body: some View {
        HomeEditorRowLabel(
            title: choice.homeEditorTitle(in: visibility), subtitle: choice.homeEditorSource(in: accounts),
            accessory: accessory,
            subtitleProvider: choice.homeEditorProvider(in: accounts),
            mediaShareTransport: choice.library?.transportKind
        )
    }
}

struct HomeRowNameField: View {
    @Binding var name: String
    let prompt: Text
    let identifier: String
    var autosave: ((String) throws -> Void)?
    @FocusState private var focused: Bool

    var body: some View {
        #if os(tvOS)
        if let autosave {
            HomeEditorAutosavingNameInput(
                "Name", name: name, prompt: prompt, identifier: identifier, axis: .horizontal, save: autosave
            )
        } else { field }
        #else
        field
        #endif
    }

    private var field: some View {
        SettingsInputRow("Name", axis: .horizontal) {
            TextField("Name", text: $name, prompt: prompt)
                .focused($focused)
                .submitLabel(.done)
                .onSubmit { focused = false }
                .accessibilityIdentifier(identifier)
        }
    }
}

struct HomeRowLayoutFields: View {
    @Binding var style: CollectionSection.CardStyle?
    @Binding var titleLogo: LandscapeTitleLogo
    let allowsDefault: Bool
    let showsLogo: Bool
    let isShowcase: Bool
    var showsPreviews = false
    var previewItem: MediaItem?
    var spoilers: SpoilerSettings = .default

    private var displayed: CollectionSection.CardStyle? { isShowcase ? style?.showcaseStyle : style }

    var body: some View {
        if showsPreviews {
            HomeRowLayoutPicker(
                selection: $style, displayed: displayed, isShowcase: isShowcase,
                item: previewItem, spoilers: spoilers
            )
        } else {
            SettingsMenuRow(title: "Layout", value: displayed.map { Text($0.title) } ?? Text("Default")) {
                Picker("Layout", selection: Binding(get: { displayed }, set: { if $0 != displayed { style = $0 } })) {
                    if allowsDefault { Text("Default").tag(CollectionSection.CardStyle?.none) }
                    ForEach(CollectionSection.CardStyle.allCases.filter { $0 != .featured || !isShowcase }, id: \.self) { option in
                        Text(option.title).tag(Optional(option))
                    }
                }
            }
            .accessibilityIdentifier("collection-section-card-style")
        }
        if showsLogo, displayed == .landscape {
            SettingsMenuRow(title: "Logo", value: Text(titleLogo.title)) {
                Picker("Logo", selection: $titleLogo) {
                    ForEach(LandscapeTitleLogo.allCases, id: \.self) { mode in Text(mode.title).tag(mode) }
                }
            }
            .accessibilityIdentifier("collection-section-title-logo")
        }
    }
}

struct UpcomingRowFilters: View {
    @Binding var included: Set<UpcomingHomeCategory>

    var body: some View {
        SettingsSectionGroup("Include") {
            ForEach(UpcomingHomeCategory.allCases, id: \.self) { category in
                Toggle(isOn: Binding(
                    get: { included.contains(category) },
                    set: { enabled in
                        if enabled { included.insert(category) } else { included.remove(category) }
                    }
                )) { Text(category.title) }
                .disabled(included == [category])
                .accessibilityIdentifier("upcoming-include-\(category.rawValue)")
            }
        }
    }
}

struct UpcomingRowEditorPreview: View {
    let title: Text
    let sample: HomeRowLayoutSample?
    let included: Set<UpcomingHomeCategory>
    let appearance: HomeRowAppearance
    let spoilers: SpoilerSettings
    let isShowcase: Bool
    @Environment(\.upcomingRowPreview) private var preview

    var body: some View {
        let releases = sample?.upcoming.map { Array($0.releases(including: included).prefix(8)) } ?? sample?.releases ?? []
        if let preview, !releases.isEmpty {
            preview(title, releases, appearance.style, spoilers, isShowcase)
                #if os(iOS)
                .padding(.horizontal, -MobileSettingsMetrics.pageInset)
                #endif
        } else {
            let selected = appearance.style ?? .poster
            HomeRowLayoutDiagram(title: title, style: isShowcase ? selected.showcaseStyle : selected,
                                 logo: appearance.titleLogo, releaseCards: appearance.style == nil)
        }
    }
}

struct HomeRowFieldsEditor: View {
    let choice: HomeRowChoice
    let visibility: HomeLibraryVisibilityModel
    @State private var name: String
    @State private var appearance: HomeRowAppearance
    @State private var included: Set<UpcomingHomeCategory>
    let isShowcase: Bool
    let sample: HomeRowLayoutSample?
    let spoilers: SpoilerSettings
    @Environment(CardStyleSettingsModel.self) private var cards

    init(choice: HomeRowChoice, visibility: HomeLibraryVisibilityModel, isShowcase: Bool,
         sample: HomeRowLayoutSample?, spoilers: SpoilerSettings) {
        self.choice = choice
        self.visibility = visibility
        _name = State(initialValue: visibility.visibility.homeRowName(for: choice.id) ?? "")
        _appearance = State(initialValue: visibility.visibility.homeRowAppearance(for: choice.id))
        _included = State(initialValue: visibility.visibility.upcomingCategories(for: choice.id))
        self.isShowcase = isShowcase
        self.sample = sample
        self.spoilers = spoilers
    }

    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var fields: some View {
        SettingsSectionGroup {
            HomeRowNameField(name: $name, prompt: choice.homeEditorTitle, identifier: "home-section-name") {
                visibility.setHomeRowName($0, for: choice.id)
                name = $0
            }
            if choice.id != .global(.continueWatching) {
                HomeRowLayoutFields(
                    style: Binding(get: { appearance.style }, set: { value in
                        if let value { appearance.style = value } else { appearance = .init() }
                    }), titleLogo: $appearance.titleLogo, allowsDefault: true,
                    showsLogo: choice.id != .libraries && choice.id != .liveTV, isShowcase: isShowcase
                )
            }
        }
    }

    var body: some View {
        #if os(iOS)
        fields.modifier(HomeEditorSaveAction(
            isEnabled: trimmedName != (visibility.visibility.homeRowName(for: choice.id) ?? "")
                || appearance != visibility.visibility.homeRowAppearance(for: choice.id)
                || (choice.id.isUpcoming && included != visibility.visibility.upcomingCategories(for: choice.id)),
            identifier: "home-section-name-save", action: save
        ))
        #elseif os(tvOS)
        fields.onChange(of: appearance) { _, value in visibility.setHomeRowAppearance(value, for: choice.id) }
            .onChange(of: included) { _, value in visibility.setUpcomingCategories(value, for: choice.id) }
        #else
        fields
        Button("Save changes", action: save)
        #endif
        if choice.id.isUpcoming {
            UpcomingRowFilters(included: $included)
        }
        if choice.id != .global(.continueWatching) {
            let nativeLandscape = choice.id == .libraries || choice.id == .liveTV || choice.id.libraryKind == .nextUp
                || choice.serverRow?.section.kind == .nextUp
            let selected = appearance.style ?? sample?.nativeStyle ?? (nativeLandscape ? .landscape : .poster)
            let style = isShowcase ? selected.showcaseStyle : selected
            let title = trimmedName.isEmpty ? choice.homeEditorTitle : Text(verbatim: trimmedName)
            if choice.id.isUpcoming {
                UpcomingRowEditorPreview(title: title, sample: sample, included: included, appearance: appearance,
                                         spoilers: spoilers, isShowcase: isShowcase)
                    .environment(\.plozzLandscapeTitleLogo, appearance.titleLogo)
                    .environment(\.plozzArtworkSettings, cards.artwork)
                    .environment(\.plozzCardCaptionSettings, cards.captions)
            } else if let items = sample?.items, !items.isEmpty {
                HomeRowPreviewView(title: title, items: items, style: style, spoilers: spoilers, isShowcase: isShowcase)
                    .environment(\.plozzLandscapeTitleLogo, appearance.titleLogo)
                    .environment(\.plozzArtworkSettings, cards.artwork)
                    .environment(\.plozzCardCaptionSettings, cards.captions)
            } else {
                HomeRowLayoutDiagram(title: title, style: style, logo: appearance.titleLogo, releaseCards: false)
            }
        }
    }

    private func save() {
        visibility.setHomeRowName(name, for: choice.id)
        visibility.setHomeRowAppearance(appearance, for: choice.id)
        if choice.id.isUpcoming { visibility.setUpcomingCategories(included, for: choice.id) }
        name = visibility.visibility.homeRowName(for: choice.id) ?? ""
    }
}

struct HomeRowRemoveAction: View {
    let action: () -> Void

    var body: some View {
        SettingsSectionGroup {
            Button(role: .destructive, action: action) {
                Text("Remove from Home")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            #if os(iOS)
            .settingsActionRow()
            .foregroundStyle(.red)
            #else
            .plozzActionButton(role: .secondary)
            #endif
            .accessibilityIdentifier("home-section-remove")
        }
        .padding(.top, 16)
    }
}

struct HomeSectionSettingsView: View {
    let choice: HomeRowChoice
    let inventory: HomeSectionCatalogModel
    let visibility: HomeLibraryVisibilityModel
    let libraries: [AggregatedLibrary]
    let accounts: [ResolvedAccount]
    var spoilerSettings: SpoilerSettings = .default
    @Environment(\.homeContentSnapshot) private var homeSnapshot
    var showsRemoveAction = true
    @Environment(\.themePalette) private var palette
    @Environment(CardStyleSettingsModel.self) private var cards
    @Environment(LibraryPresentationSettingsModel.self) private var libraryPresentation: LibraryPresentationSettingsModel?
    #if os(tvOS)
    @Environment(HeroSettingsModel.self) private var hero
    #endif
    @SettingsPageDismiss private var dismiss
    @State private var failed = false

    var body: some View {
        HomeEditorPage(title: choice.homeEditorTitle(in: visibility.visibility), showsHeader: true) {
            if choice.id != .global(.continueWatching), let source = choice.homeEditorSource {
                HStack(spacing: 12) {
                    choice.homeEditorProviderMark
                    source.font(.subheadline).plozzForeground(.secondary)
                }
            }
            HomeRowFieldsEditor(
                choice: choice, visibility: visibility, isShowcase: previewsShowcase,
                sample: choice.id == .global(.continueWatching) ? nil : homeSnapshot?.layoutSample(for: choice.id, visibility: visibility.visibility),
                spoilers: spoilerSettings
            )
                .id(choice.id)
                .id(ObjectIdentifier(visibility))
            if hasCollectionCovers, let libraryPresentation {
                SettingsSectionGroup {
                    CollectionCoverLayoutPicker(selection: Binding(
                        get: { libraryPresentation.settings.collectionCoverLayout(at: coverAddress) },
                        set: { libraryPresentation.settings.collectionCoverLayouts[coverAddress] = $0 }
                    ))
                }
            }
            if choice.id == .global(.continueWatching) {
                ContinueWatchingArtworkPicker(style: Binding(
                    get: {
                        if visibility.continueWatchingLayout == .portrait { return .portraitPosters }
                        return visibility.continueWatchingShowsSeriesArtwork ? .logoAndArtwork : .thumbnail
                    },
                    set: { option in
                        if option.layout == .landscape {
                            visibility.setContinueWatchingShowsSeriesArtwork(option.showsSeriesArtwork)
                        }
                        visibility.setContinueWatchingLayout(option.layout)
                    }
                ), playbackDetails: visibility.continueWatchingPlaybackDetails,
                   captions: cards.captions, isShowcase: previewsShowcase)
                .settingsSearchAnchor("continue-artwork-layout")
                #if os(tvOS)
                SettingsControlGroup { presentationControls }
                #else
                SettingsSectionGroup { presentationControls }
                #endif
                #if os(tvOS)
                SettingsControlGroup { behaviorControls }
                #else
                SettingsSectionGroup { behaviorControls }
                #endif
            }
            if !previewsShowcase, visibility.visibility.dismissedEmptyHomeRows.contains(choice.id) {
                Button("Show empty message") {
                    visibility.setEmptyHomeRowDismissed(false, id: choice.id)
                }
                .plozzActionButton(role: .secondary)
                .tint(palette.primaryText)
                .accessibilityIdentifier("home-section-restore-empty")
            }
            if showsRemoveAction {
                HomeRowRemoveAction {
                    do {
                        try visibility.setHomeSectionVisible(false, id: choice.id, catalog: inventory.currentCatalog(
                            libraries: libraries, accounts: accounts, visibility: visibility
                        ))
                        dismiss()
                    } catch { failed = true }
                }
            }
            if failed { InlineErrorMessage(Text("Couldn't update this row. Try again.")) }
            if inventory.isLoading { ProgressView("Loading available rows…") }
        }
        .task(id: HomeSectionCatalogModel.loadID(
            libraries: libraries, accounts: accounts, visibility: visibility
        )) {
            await inventory.load(
                libraries: libraries, accounts: accounts, visibility: visibility,
                recommendationScope: homeSnapshot?.recommendationScope
            )
        }
    }

    @ViewBuilder
    private var presentationControls: some View {
        ContinueWatchingPlaybackDetailsControl(visibility: visibility)
            .settingsSearchAnchor("continue-playback-details")
        CardCaptionViewChoices(
            view: .continueWatching,
            settings: Binding(get: { cards.captions }, set: { cards.captions = $0 }),
            title: "Labels"
        )
        .settingsSearchAnchor("continue-labels")
    }

    private var coverAddress: String {
        LibraryPresentationSettings.collectionCoverAddress(for: choice.id)
    }

    private var hasCollectionCovers: Bool {
        if choice.hasCollectionCovers { return true }
        guard let row = choice.serverRow, let libraryID = row.section.libraryID else { return false }
        return libraries.contains {
            $0.accountID == row.accountID && $0.library.id == libraryID && $0.library.kind == .collection
        }
    }

    @ViewBuilder
    private var behaviorControls: some View {
        ContinueWatchingNextUpControl(visibility: visibility)
            .settingsSearchAnchor("continue-next-up")
        ContinueWatchingActionControl(visibility: visibility)
            .settingsSearchAnchor("continue-action")
    }

    private var previewsShowcase: Bool {
        #if os(tvOS)
        hero.settings.followsFocus
        #else
        false
        #endif
    }
}

struct ContinueWatchingActionControl: View {
    let visibility: HomeLibraryVisibilityModel

    var body: some View {
        let selection = visibility.continueWatchingAction
        Group {
            #if os(iOS)
            ViewCustomizationMenu(
                id: "continue-watching-action",
                title: LocalizedStringResource(
                    "Tap action",
                    comment: "Short label for the Continue Watching setting on iPhone and iPad that chooses whether tapping a movie or episode plays it or opens its detail page."
                ),
                value: selection.displayName, detail: selection.detail,
                selection: Binding(
                    get: { visibility.continueWatchingAction },
                    set: { visibility.setContinueWatchingAction($0) }
                )
            ) {
                ForEach(ContinueWatchingAction.allCases, id: \.self) { action in
                    Text(action.displayName).tag(action)
                }
            }
            #else
            VStack(alignment: .leading, spacing: 12) {
                ViewCustomizationRow(
                    id: "continue-watching-action", title: "Center button action",
                    value: selection.displayName, detail: selection.detail
                ) {
                    visibility.setContinueWatchingAction(selection == .play ? .openDetails : .play)
                }
                #if os(tvOS)
                Text("Play/Pause always starts playback.")
                    .settingsHelperText()
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("continue-watching-remote-help")
                #endif
            }
            #endif
        }
    }
}

private struct ContinueWatchingPlaybackDetailsControl: View {
    let visibility: HomeLibraryVisibilityModel

    var body: some View {
        let selection = visibility.continueWatchingPlaybackDetails
        Group {
            #if os(iOS)
            ViewCustomizationMenu(
                id: "continue-watching-playback-details", title: "Playback details",
                value: selection.displayName, detail: selection.detail,
                selection: Binding(
                    get: { visibility.continueWatchingPlaybackDetails },
                    set: { visibility.setContinueWatchingPlaybackDetails($0) }
                )
            ) {
                ForEach(ContinueWatchingPlaybackDetails.allCases, id: \.self) { details in
                    Text(details.displayName).tag(details)
                }
            }
            #else
            ViewCustomizationRow(
                id: "continue-watching-playback-details", title: "Playback details",
                value: selection.displayName, detail: selection.detail
            ) {
                visibility.setContinueWatchingPlaybackDetails(selection == .detailed ? .progressOnly : .detailed)
            }
            #endif
        }
    }
}

package struct HomeAddRowDestination: View {
    package enum Kind: Hashable {
        case custom, existing
    }

    let kind: Kind
    let inventory: HomeSectionCatalogModel
    let visibility: HomeLibraryVisibilityModel
    let libraries: [AggregatedLibrary]
    let accounts: [ResolvedAccount]
    let spoilerSettings: SpoilerSettings
    let onAdded: (HomeRowID) -> Void
    @Environment(CardStyleSettingsModel.self) private var cards

    package init(
        _ kind: Kind, inventory: HomeSectionCatalogModel, visibility: HomeLibraryVisibilityModel,
        libraries: [AggregatedLibrary], accounts: [ResolvedAccount], spoilerSettings: SpoilerSettings,
        onAdded: @escaping (HomeRowID) -> Void
    ) {
        self.kind = kind
        self.inventory = inventory
        self.visibility = visibility
        self.libraries = libraries
        self.accounts = accounts
        self.spoilerSettings = spoilerSettings
        self.onAdded = onAdded
    }

    package var body: some View {
        switch kind {
        case .custom:
            HomeContentPickerView(
                selections: .constant([]), inventory: inventory, visibility: visibility,
                libraries: libraries, accounts: accounts,
                creation: .init(spoilers: spoilerSettings, cards: cards, onAdded: onAdded)
            )
        case .existing:
            HomeExistingRowsView(
                inventory: inventory, visibility: visibility, libraries: libraries, accounts: accounts,
                onAdded: onAdded
            )
        }
    }
}

struct HomeAddSectionView: View {
    let inventory: HomeSectionCatalogModel
    let visibility: HomeLibraryVisibilityModel
    let libraries: [AggregatedLibrary]
    let accounts: [ResolvedAccount]
    @Environment(\.homeContentSnapshot) private var homeSnapshot
    let spoilerSettings: SpoilerSettings
    let onAdded: ((HomeRowID) -> Void)?
    #if os(tvOS)
    @Environment(\.settingsPageContext) private var context
    #endif
    @Environment(CardStyleSettingsModel.self) private var cards
    @SettingsPageDismiss private var dismiss
    @State private var reloadRevision = 0

    init(
        inventory: HomeSectionCatalogModel, visibility: HomeLibraryVisibilityModel,
        libraries: [AggregatedLibrary], accounts: [ResolvedAccount],
        spoilerSettings: SpoilerSettings = .default, onAdded: ((HomeRowID) -> Void)? = nil
    ) {
        self.inventory = inventory
        self.visibility = visibility
        self.libraries = libraries
        self.accounts = accounts
        self.spoilerSettings = spoilerSettings
        self.onAdded = onAdded
    }

    private func finish(_ id: HomeRowID) {
        if let onAdded { return onAdded(id) }
        #if os(tvOS)
        if let context { return context.dismissSubtree() }
        #endif
        dismiss()
    }

    private func destination(_ kind: HomeAddRowDestination.Kind) -> some View {
        HomeAddRowDestination(
            kind, inventory: inventory, visibility: visibility, libraries: libraries,
            accounts: accounts, spoilerSettings: spoilerSettings, onAdded: finish
        )
        .environment(cards)
    }

    var body: some View {
        let catalog = inventory.currentCatalog(libraries: libraries, accounts: accounts, visibility: visibility)
        let choices = catalog.rowsToAdd(in: visibility.visibility)
        HomeEditorPage(title: Text("Add row"), showsHeader: true) {
            SettingsPageLink {
                destination(.custom)
            } label: {
                HomeRowFanLabel(visibility: visibility.visibility)
            }
            #if os(tvOS)
            .buttonStyle(SettingsFocusButtonStyle(size: .navigation))
            #else
            .buttonStyle(.plain)
            #endif
            .accessibilityLabel(Text("Custom row"))
            .accessibilityIdentifier("home-add-collection")
            #if os(tvOS)
            .settingsPageEntryFocus()
            #endif
            if !choices.isEmpty {
                SettingsPageLink {
                    destination(.existing)
                } label: {
                    HomeExistingRowLabel(choices: choices, accounts: accounts, settings: visibility.visibility)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 16)
                        #if os(iOS)
                        .settingsGroupSurface(cornerRadius: MobileSettingsMetrics.groupCornerRadius)
                        #endif
                        .contentShape(Rectangle())
                }
                #if os(tvOS)
                .buttonStyle(SettingsFocusButtonStyle(size: .navigation))
                #else
                .buttonStyle(.plain)
                #endif
                .accessibilityIdentifier("home-add-existing")
            }
            HomeCatalogStatus(inventory: inventory, accounts: accounts, libraries: libraries) {
                reloadRevision += 1
            }
            if choices.isEmpty && visibility.visibility.mergesNextUpRows {
                Text("Next Up is included in Continue Watching.").font(.footnote).plozzForeground(.secondary)
            }
        }
        .task(id: HomeSectionCatalogModel.loadID(
            libraries: libraries, accounts: accounts, visibility: visibility, revision: reloadRevision
        )) {
            await inventory.load(
                libraries: libraries, accounts: accounts, visibility: visibility,
                recommendationScope: homeSnapshot?.recommendationScope, refreshRecommendations: reloadRevision > 0
            )
        }
    }
}

public struct HomeHeroSettingsView: View {
    let libraries: [AggregatedLibrary]
    let accounts: [ResolvedAccount]
    let visibility: HomeLibraryVisibilityModel
    let initialPage: HeroSettingsPage?
    @Environment(HeroSettingsModel.self) private var hero
    #if os(tvOS)
    @State private var navigation = SettingsDetailNavigation()
    #endif

    public init(
        libraries: [AggregatedLibrary], accounts: [ResolvedAccount], visibility: HomeLibraryVisibilityModel,
        initialPage: HeroSettingsPage? = nil
    ) {
        self.libraries = libraries
        self.accounts = accounts
        self.visibility = visibility
        self.initialPage = initialPage
    }

    private var resolvedPage: HeroSettingsPage? {
        guard let initialPage else { return nil }
        #if os(tvOS)
        guard hero.settings.spotlightEnabled else { return nil }
        #else
        guard hero.settings.isEnabled else { return nil }
        #endif
        switch initialPage {
        case .libraries where !hero.effectiveSettings.isEnabled(.randomFromLibrary): return .titles
        case .collections where !hero.effectiveSettings.isEnabled(.collection): return .titles
        case .discovery where !hero.effectiveSettings.isEnabled(.featured): return .titles
        default: return initialPage
        }
    }

    private var availableLibraries: [AggregatedLibrary] {
        let accountIDs = Set(accounts.map(\.account.id))
        return libraries.filter {
            accountIDs.contains($0.accountID) && !$0.library.isMusic && visibility.isEnabled($0.key)
        }
    }

    public var body: some View {
        if let resolvedPage {
            HeroSettingsScreen(page: resolvedPage, libraries: availableLibraries, accounts: accounts)
        } else {
        #if os(tvOS)
        SettingsDetailPages(navigation: navigation) {
            page
        } detail: {
            HeroSettingsDestination(libraries: availableLibraries, accounts: accounts)
        }
        #else
        page
        #endif
        }
    }

    @ViewBuilder private var page: some View {
        HomeEditorPage(title: pageTitle, showsHeader: true) {
            HeroSettingsControls(libraries: availableLibraries, accounts: accounts)
        }
    }

    private var pageTitle: Text {
        Text("Hero")
    }
}

#if os(tvOS)
struct HomeRowStyleSettingsView: View {
    let libraries: [AggregatedLibrary]
    let accounts: [ResolvedAccount]
    @Environment(HeroSettingsModel.self) private var hero
    @State private var navigation = SettingsDetailNavigation()

    var body: some View {
        @Bindable var hero = hero
        SettingsDetailPages(navigation: navigation) {
            HomeEditorPage(title: Text("Row style"), showsHeader: true) {
                HomeRowStylePicker(
                    immersive: $hero.settings.immersiveRows,
                    logoSize: hero.settings.showcaseLogoSize,
                    textSize: hero.settings.showcaseTextSize
                )
                if hero.settings.immersiveRows {
                    SettingsControlGroup {
                        HeroLogoSizeControl(
                            size: $hero.settings.showcaseLogoSize,
                            textSize: $hero.settings.showcaseTextSize, surface: .showcase
                        )
                    }
                    HeroRatingControls(isShowcase: true)
                    if hero.settings.style == .followsFocus {
                        if hero.allowsDiscovery {
                            SettingsControlGroup {
                                Toggle("Discovery row", isOn: $hero.settings.showsDiscoverRow)
                                    .settingsSearchAnchor(
                                        "showcase-discovery-row",
                                        fallbackFor: hero.settings.showsDiscoverRow ? [] : SettingsSearchCatalog.targets(on: .heroDiscovery)
                                    )
                                if hero.settings.showsDiscoverRow {
                                    HeroSettingsLink(page: .discovery, libraries: libraries, accounts: accounts)
                                }
                            }
                        } else {
                            Text("Discovery is unavailable in Kids profiles.").settingsHelperText()
                        }
                    }
                }
            }
        } detail: {
            HeroSettingsDestination(libraries: libraries, accounts: accounts)
        }
    }
}
#endif

struct HomeCatalogStatus: View {
    let inventory: HomeSectionCatalogModel
    let accounts: [ResolvedAccount]
    let libraries: [AggregatedLibrary]
    let retry: () -> Void

    var body: some View {
        if inventory.isLoading { ProgressView("Loading available rows…") }
        if !inventory.serverFailures.isEmpty || !inventory.libraryFailures.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(accounts.filter { inventory.serverFailures[$0.account.id] != nil }, id: \.account.id) { source in
                    if let error = inventory.serverFailures[source.account.id], error != .cancelled {
                        InlineErrorMessage(message(server: source.account.server.name, error: error))
                            .accessibilityIdentifier("home-server-failure-\(source.account.id)")
                    }
                }
                ForEach(libraries.filter { inventory.libraryFailures[$0.key] != nil }) { library in
                    InlineErrorMessage(Text("Couldn't load rows from \(library.library.title)."))
                }
                Button("Retry", action: retry)
                    .plozzActionButton(role: .secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .settingsGroupSurface(cornerRadius: 12)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("home-section-discovery-issues")
        }
    }

    private func message(server: String, error: AppError) -> Text {
        if error == .serverUnreachable { return Text("\(server) is offline.") }
        if case .profilePINRequired = error { return Text(error.userMessage) }
        if error.requiresSignIn { return Text("Sign in to \(server) again.") }
        return Text("Couldn't load rows from \(server).")
    }
}

struct HomeRowPresetPicker: View {
    let visibility: HomeLibraryVisibilityModel
    var inline = false
    @State private var resetDefaults: HomeRowCustomization.Defaults?

    private var current: HomeRowCustomization.Defaults {
        switch visibility.visibility.rowCustomization?.defaults {
        case .matchServer: .matchServer
        case .combined: .combined
        default: .custom
        }
    }

    var body: some View {
        control.confirmationDialog(
            "Replace your row arrangement?",
            isPresented: Binding(
                get: { resetDefaults != nil },
                set: { if !$0 { resetDefaults = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let preset = resetDefaults {
                Button {
                    visibility.useRowDefaults(preset)
                    resetDefaults = nil
                } label: {
                    if preset == .matchServer { Text("Match server") }
                    else { Text("Combined rows") }
                }
            }
            Button("Cancel", role: .cancel) { resetDefaults = nil }
        } message: {
            if resetDefaults == .matchServer { Text("Follow your servers' Home rows.") }
            else { Text("Start with rows across all libraries.") }
        }
    }

    @ViewBuilder private var control: some View {
        if inline {
            SettingsMenuRow(title: "Row preset", value: currentTitle) {
                selectionPicker.labelsHidden()
            }
            .accessibilityIdentifier("home-row-preset")
        } else {
            standaloneControl
        }
    }

    private var standaloneControl: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                presetLabel
                #if os(iOS)
                Spacer(minLength: 12)
                #endif
                picker
                    #if os(iOS)
                    .fixedSize()
                    #endif
            }
                #if !os(iOS)
                .fixedSize(horizontal: true, vertical: false)
                #endif
            VStack(alignment: .leading, spacing: 4) {
                presetLabel
                picker.fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(minHeight: 44)
    }

    private var presetTitle: Text {
        #if os(tvOS)
        Text("Row preset")
        #else
        Text("Preset")
        #endif
    }

    private var presetLabel: some View {
        presetTitle
            #if os(iOS)
            .font(.subheadline.weight(.semibold))
            .settingsRowSecondary()
            .fixedSize()
            #endif
    }

    @ViewBuilder private var picker: some View {
        Menu {
            selectionPicker.pickerStyle(.inline).labelsHidden()
        } label: {
            HStack(spacing: 8) {
                currentTitle.fixedSize(horizontal: false, vertical: true)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption2.weight(.semibold))
                    .accessibilityHidden(true)
            }
            #if os(iOS)
                .font(.subheadline.weight(.semibold))
                .padding(.vertical, 6)
            #endif
        }
        #if os(tvOS)
        .menuStyle(.button)
        .plozzActionButton(role: .secondary)
        #else
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
        .frame(minHeight: 44)
        #endif
        .accessibilityLabel(presetTitle)
        .accessibilityValue(currentTitle)
        .accessibilityIdentifier("home-row-preset")
        .settingsSearchAnchor("home-row-preset")
    }

    private var currentTitle: Text {
        switch current {
        case .matchServer: Text("Match server")
        case .combined: Text("Combined rows")
        default: Text("Custom")
        }
    }

    private var selectionPicker: some View {
        Picker("Preset", selection: Binding(
            get: { current },
            set: { proposed in
                if proposed != current, proposed != .custom { resetDefaults = proposed }
            }
        )) {
            if current == .custom {
                Text("Custom").tag(HomeRowCustomization.Defaults.custom).disabled(true)
            }
            Text("Match server").tag(HomeRowCustomization.Defaults.matchServer)
            Text("Combined rows").tag(HomeRowCustomization.Defaults.combined)
        }
    }
}
#endif
