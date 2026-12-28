import CoreUI
import CoreModels
import FeatureLiveTVCore
import SwiftUI

struct PrototypeBrowseToolbar: View {
    @Bindable var model: LiveTVPrototypeModel
    @Binding var active: Bool
    let focusRequest: Int
    let compact: Bool
    var isSearching = false
    let search: () -> Void
    let filters: () -> Void
    var multiviews: (() -> Void)?
    @FocusState private var focused: Control?
    @Environment(\.themePalette) private var palette

    private enum Control: Hashable { case search, filters }

    var body: some View {
        HStack(spacing: PrototypeLayout.gap) {
            HStack(spacing: PrototypeLayout.smallGap) {
                Button(action: search) {
                    Label(isSearching ? "Back to guide" : "Search", systemImage: isSearching ? "chevron.backward" : "magnifyingglass")
                        .labelStyle(PrototypeToolbarLabelStyle(compact: compact))
                        .padding(.horizontal, compact ? 12 : Self.labelPadding)
                        .frame(minWidth: Self.controlHeight, minHeight: Self.controlHeight)
                }
                .focused($focused, equals: .search)
                .buttonStyle(PrototypeButtonStyle(padded: false, surface: .control))
                .accessibilityValue(model.query)
                .accessibilityIdentifier("live-tv-search")
                #if os(iOS)
                // Touch picks a category in one step; the rest of the filters
                // stay one item away rather than fronting every choice.
                Menu {
                    Picker("Category", selection: $model.category) {
                        Text("All categories").tag(String?.none)
                        ForEach(model.categories, id: \.self) { category in
                            Text(category).tag(Optional(category))
                        }
                    }
                    .pickerStyle(.inline)
                    Divider()
                    Button("More filters", systemImage: "line.3.horizontal.decrease", action: filters)
                } label: {
                    categoryLabel
                }
                .menuOrder(.fixed)
                .buttonStyle(PrototypeButtonStyle(selected: hasActiveFilters, padded: false, surface: .control))
                .accessibilityIdentifier("live-tv-category")
                #else
                Button(action: filters) { categoryLabel }
                    .focused($focused, equals: .filters)
                    .buttonStyle(PrototypeButtonStyle(selected: hasActiveFilters, padded: false, surface: .control))
                    .accessibilityIdentifier("live-tv-category")
                #endif
            }
            .padding(Self.controlInset)
            .background { PrototypeControlSurface() }
            if let multiviews {
                #if os(iOS)
                Button(action: multiviews) {
                    Label("Multiviews", systemImage: "rectangle.split.2x2")
                        .padding(.horizontal, Self.labelPadding)
                        .frame(minHeight: Self.controlHeight)
                }
                .buttonStyle(PrototypeButtonStyle(padded: false, surface: .control))
                .padding(Self.controlInset)
                .background { PrototypeControlSurface() }
                .accessibilityIdentifier("live-tv-multiview-favorites")
                #else
                Button("Multiviews", systemImage: "rectangle.split.2x2", action: multiviews)
                    .buttonStyle(PrototypeButtonStyle(surface: .control))
                    .accessibilityIdentifier("live-tv-multiview-favorites")
                #endif
            }
            #if os(iOS)
            if compact { Spacer(minLength: 0) }
            #endif
            if !compact {
                Spacer(minLength: 0)
                Text(model.now, format: .dateTime.hour().minute())
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(palette.secondaryText)
            }
        }
        #if os(iOS)
        .font(.footnote.weight(.medium))
        #else
        .font(.subheadline.weight(.medium))
        #endif
        .lineLimit(1)
        .buttonStyle(PrototypeButtonStyle(padded: false, surface: .control))
        .focusEffectDisabled()
        #if os(tvOS)
        .focusSection()
        #endif
        .onChange(of: focused) { _, target in
            if target != nil { active = true }
        }
        .onChange(of: focusRequest) { _, _ in focused = .search }
    }

    private var categoryLabel: some View {
        HStack(spacing: 8) {
            if let category = model.category { Text(category) }
            else { Text("Categories") }
            Image(systemName: "chevron.down").font(.caption2)
        }
        .padding(.horizontal, compact ? 12 : Self.labelPadding)
        .frame(minHeight: Self.controlHeight)
        #if os(tvOS)
        .frame(maxWidth: compact ? .infinity : 280)
        #endif
    }

    // Touch controls are a size down from the TV's: the guide wants the room.
    #if os(iOS)
    static let controlHeight: CGFloat = 32
    private static let labelPadding: CGFloat = 12
    private static let controlInset: CGFloat = 3
    #else
    static let controlHeight = PrototypeLayout.controlHeight
    private static let labelPadding: CGFloat = 20
    private static let controlInset = PrototypeLayout.controlInset
    #endif

    private var hasActiveFilters: Bool {
        model.category != nil || model.guideOnly || model.source != nil
            || model.language != nil || model.country != nil || model.favoritesOnly
    }
}

struct PrototypeBrowseSourceMenu: View {
    let configuration: LiveTVSourcesConfiguration
    var serverChoices: [LiveTVServerChoice] = []
    let selectedSourceID: String?
    let includesLibraryChannels: Bool
    let selectSource: (String?) -> Void
    let addSource: () -> Void
    @Environment(\.horizontalSizeClass) private var sizeClass
    #if os(tvOS)
    @ScaledMetric(relativeTo: .subheadline) private var iconSize: CGFloat = 28
    #endif

    var singleSourceID: String? {
        guard !includesLibraryChannels else { return nil }
        let ids = configuration.playlists.filter(\.isEnabled).map(\.id)
            + configuration.servers.filter(\.isEnabled).map(\.id)
        return ids.count == 1 ? ids.first : nil
    }

    private var displayedSourceID: String? { singleSourceID ?? selectedSourceID }

    var body: some View {
        Menu {
            Picker("Source", selection: Binding(get: { displayedSourceID }, set: selectSource)) {
                if singleSourceID == nil {
                    Text("All").tag(String?.none)
                }
                ForEach(configuration.playlists.filter(\.isEnabled)) { source in
                    Text(verbatim: source.name).tag(Optional(source.id))
                }
                ForEach(configuration.servers.filter(\.isEnabled)) { source in
                    Text(verbatim: source.name).tag(Optional(source.id))
                }
            }
            .pickerStyle(.inline)
            Divider()
            Button(action: addSource) {
                Label {
                    Text(SettingsCopy.addSource)
                } icon: {
                    Image(systemName: "plus")
                }
            }
            .accessibilityIdentifier("live-tv-add-source")
        } label: {
            HStack(spacing: 6) {
                #if os(tvOS)
                sourceIcon
                #endif
                sourceLabel
                    #if os(iOS)
                    .font(.headline)
                    #endif
                    .lineLimit(1)
                    .truncationMode(.tail)
                #if os(tvOS)
                Spacer(minLength: 0)
                #endif
                Image(systemName: "chevron.down").font(.caption.weight(.semibold))
            }
            #if os(tvOS)
            .frame(maxWidth: .infinity, alignment: .leading)
            #else
            .frame(maxWidth: sizeClass == .compact ? 160 : 220)
            .fixedSize(horizontal: false, vertical: true)
            #endif
        }
        #if os(tvOS)
        .menuStyle(.button)
        #endif
        .menuOrder(.fixed)
        .accessibilityLabel("Source")
        .accessibilityValue(sourceLabel)
        .accessibilityIdentifier("live-tv-source")
    }

    #if os(tvOS)
    @ViewBuilder private var sourceIcon: some View {
        if let playlist = configuration.playlists.first(where: { $0.id == displayedSourceID && $0.isEnabled }) {
            LiveTVPlaylistSourceIcon(source: playlist, size: iconSize)
                .id(playlist.id)
        } else if let server = configuration.servers.first(where: { $0.id == displayedSourceID && $0.isEnabled }) {
            LiveTVSourceProviderIcon(source: serverChoices.first { $0.id == server.accountID }?.kind, size: iconSize)
                .accessibilityHidden(true)
        } else {
            Image(systemName: "antenna.radiowaves.left.and.right")
                .accessibilityHidden(true)
        }
    }
    #endif

    private var sourceLabel: Text {
        if let source = configuration.playlists.first(where: { $0.id == displayedSourceID && $0.isEnabled }) {
            Text(verbatim: source.name)
        } else if let source = configuration.servers.first(where: { $0.id == displayedSourceID && $0.isEnabled }) {
            Text(verbatim: source.name)
        } else {
            Text("All")
        }
    }
}

#if os(iOS)
import UIKit

struct PrototypeTouchBrowseToolbar: ToolbarContent {
    @Bindable var model: LiveTVPrototypeModel
    let configuration: LiveTVSourcesConfiguration
    let isSearching: Bool
    let showsDirectory: Bool
    let hasSidebar: Bool
    let isDisabled: Bool
    let showGuide: () -> Void
    let showCategories: () -> Void
    let selectSource: (String?) -> Void
    let addSource: () -> Void
    let selectCategory: (String?) -> Void
    let filters: () -> Void
    let search: () -> Void
    let sources: () -> Void
    var multiviews: (() -> Void)?
    let cancelSelection: (() -> Void)?
    let settings: (() -> Void)?
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some ToolbarContent {
        ToolbarItem(placement: cancelSelection == nil ? .topBarLeading : .cancellationAction) {
            if let cancelSelection {
                Button("Cancel", systemImage: "xmark", action: cancelSelection)
            } else if !hasSidebar && !showsDirectory && !isSearching {
                Button("Categories", systemImage: "chevron.backward", action: showCategories)
                    .labelStyle(.iconOnly)
                    .accessibilityIdentifier("live-tv-categories")
                    .disabled(isDisabled)
            }
        }
        ToolbarItemGroup(placement: .topBarLeading) {
            if (showsDirectory || hasSidebar) && !isSearching {
                PrototypeBrowseSourceMenu(
                    configuration: configuration, selectedSourceID: model.configuredSourceID,
                    includesLibraryChannels: model.includesLibraryChannels,
                    selectSource: selectSource, addSource: addSource
                )
                .disabled(isDisabled)
            }
        }
        if #available(iOS 26.0, *), !hasSidebar && !showsDirectory && !isSearching {
            ToolbarSpacer(.fixed, placement: .topBarLeading)
        }
        ToolbarItem(placement: .topBarLeading) {
            if !hasSidebar && !showsDirectory && !isSearching {
                Menu {
                    Picker("Category", selection: Binding(get: { model.category }, set: selectCategory)) {
                        Text("All channels").tag(String?.none)
                        ForEach(model.browsingCategories) { category in
                            Text(verbatim: category.name).tag(Optional(category.name))
                        }
                    }
                    .pickerStyle(.inline)
                } label: {
                    HStack(spacing: 6) {
                        categoryLabel.lineLimit(1).truncationMode(.tail)
                        Image(systemName: "chevron.down").font(.caption)
                    }
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: sizeClass == .compact ? 160 : 320)
                }
                .menuOrder(.fixed)
                .accessibilityLabel("Category")
                .accessibilityValue(categoryLabel)
                .accessibilityIdentifier("live-tv-category")
                .disabled(isDisabled)
            }
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            if !isSearching {
                Button("Search", systemImage: "magnifyingglass", action: search)
                    .labelStyle(.iconOnly)
                    .disabled(isDisabled)
                Menu {
                    if showsDirectory {
                        Button("Guide", systemImage: "list.bullet.rectangle", action: showGuide)
                            .accessibilityIdentifier("live-tv-open-guide")
                    }
                    Button("Filters", systemImage: "line.3.horizontal.decrease", action: filters)
                        .accessibilityIdentifier("live-tv-filters")
                    if !hasSidebar && !showsDirectory, let multiviews {
                        Button("Multiviews", systemImage: "rectangle.split.2x2", action: multiviews)
                            .accessibilityIdentifier("live-tv-multiview-favorites")
                    }
                    Divider()
                    Button("TV Sources", systemImage: "antenna.radiowaves.left.and.right", action: sources)
                        .accessibilityIdentifier("live-tv-sources")
                    if let settings {
                        Divider()
                        Button("Settings", systemImage: "gearshape", action: settings)
                            .accessibilityIdentifier("live-tv-settings")
                    }
                } label: {
                    Label("More", systemImage: "ellipsis")
                }
                .labelStyle(.iconOnly)
                .menuOrder(.fixed)
                .accessibilityIdentifier("live-tv-more")
                .disabled(isDisabled)
            }
        }
        .plozziOSPageActions()
    }

    private var categoryLabel: Text {
        if let category = model.category { Text(verbatim: category) }
        else { Text("All channels") }
    }
}

struct PrototypeToolbarBottomReader: UIViewControllerRepresentable {
    let onChange: (CGFloat) -> Void

    func makeUIViewController(context: Context) -> PrototypeToolbarBottomController {
        PrototypeToolbarBottomController()
    }

    func updateUIViewController(_ controller: PrototypeToolbarBottomController, context: Context) {
        controller.onChange = onChange
        controller.reportControlsBottom()
    }
}

final class PrototypeToolbarBottomController: UIViewController {
    var onChange: ((CGFloat) -> Void)?
    private var lastBottom: CGFloat?
    private var updatePending = false

    override func loadView() {
        view = UIView()
        view.isUserInteractionEnabled = false
        view.accessibilityElementsHidden = true
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        reportControlsBottom()
    }

    func reportControlsBottom() {
        guard !updatePending else { return }
        updatePending = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            updatePending = false
            guard let bar = navigationController?.navigationBar,
                  let window = view.window else { return }
            // Native toolbar buttons discard SwiftUI background geometry readers.
            // Read their public accessibility bounds in the shared window instead.
            func bottoms(in container: UIView) -> [CGFloat] {
                guard !container.isHidden, container.alpha > 0 else { return [] }
                if container is UIControl, container.isAccessibilityElement {
                    let frame = window.convert(container.accessibilityFrame, from: window.screen.coordinateSpace)
                    return frame.isEmpty ? [] : [frame.maxY]
                }
                return container.subviews.flatMap { bottoms(in: $0) }
            }
            let barFrame = bar.convert(bar.bounds, to: window)
            let bottom: CGFloat
            if bar.isHidden || barFrame.height > barFrame.width {
                bottom = window.safeAreaInsets.top
            } else {
                guard let controlsBottom = bottoms(in: bar).max() else { return }
                bottom = controlsBottom
            }
            guard bottom != lastBottom else { return }
            lastBottom = bottom
            onChange?(bottom)
        }
    }
}
#endif

private struct PrototypeToolbarLabelStyle: LabelStyle {
    let compact: Bool
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 8) {
            configuration.icon
            if !compact { configuration.title }
        }
    }
}

struct PrototypeSheetPresentation<SheetContent: View>: ViewModifier {
    @Binding var selection: PrototypeSheet?
    let onDismiss: () -> Void
    @ViewBuilder let sheetContent: (PrototypeSheet) -> SheetContent

    func body(content: Content) -> some View {
        #if os(tvOS)
        content
            .plozzFullScreenCover(item: binding(forManagement: true), onDismiss: onDismiss, content: sheetContent)
            .plozzSheet(item: binding(forManagement: false), onDismiss: onDismiss, content: sheetContent)
        #else
        content.plozzSheet(item: $selection, onDismiss: onDismiss, content: sheetContent)
        #endif
    }

    private func binding(forManagement management: Bool) -> Binding<PrototypeSheet?> {
        Binding(
            get: {
                guard let selection, selection.usesManagementPage == management else { return nil }
                return selection
            },
            set: { value in
                guard value != nil || selection?.usesManagementPage == management else { return }
                selection = value
            }
        )
    }
}

extension PrototypeSheet {
    var usesManagementPage: Bool {
        switch self {
        case .sources, .addSource, .addPlaylist, .serverSetup, .organization: true
        default: false
        }
    }
}

struct PrototypeSheetContent: View {
    @Bindable var model: LiveTVPrototypeModel
    let imports: LiveTVPrototypeImportModel
    let destination: PrototypeSheet
    let reload: () -> Void
    let showGuide: () -> Void
    @Binding var guideOffset: TimeInterval
    let goToNow: () -> Void
    let guideStart: Date
    let tune: (String) -> Void
    var replay: ((LiveTVPrototypeProgram) -> Void)? = nil
    let openMultiview: (LiveTVMultiviewFavorite) -> Void
    var isPortrait = false
    var channelActionTitle: LocalizedStringResource?
    var sourceManagement: ((PrototypeSheet) -> AnyView)? = nil
    var openLibraryItem: ((LibraryChannelItem) -> Void)?
    var canMutate: () -> Bool = { true }
    @Environment(\.dismiss) private var dismiss
    @Environment(\.themePalette) private var palette

    private var guideLookbackDays: Int {
        let playlists = imports.configuration.playlists.lazy.filter(\.isEnabled)
        var days = max(1, playlists.map(\.guideLookbackDays).max() ?? 1)
        for channel in model.channels {
            if days >= 7 { break }
            if let retention = channel.replayAvailability?.retentionDays,
               imports.serverChannelReferences[channel.id] != nil {
                days = max(days, min(7, retention))
            }
        }
        return days
    }

    var body: some View {
        #if os(tvOS)
        if case .multiviewFavorites = destination {
            LiveTVMultiviewFavoritesView(model: model, open: openMultiview, isPortrait: isPortrait)
        } else {
            navigationContent
        }
        #else
        if case .diagnostics(let report) = destination {
            PlaybackDiagnosticDetailsSheet(report: report)
        } else {
            navigationContent
        }
        #endif
    }

    private var navigationContent: some View {
        NavigationStack {
            Group {
                switch destination {
                case .organization:
                    LiveTVChannelOrganizationView(model: model, imports: imports, canMutate: canMutate)
                case .diagnostics(let report):
                    PlaybackDiagnosticDetailsView(report: report)
                case .multiviewFavorites:
                    LiveTVMultiviewFavoritesView(model: model, open: openMultiview, isPortrait: isPortrait)
                case .filters:
                    PrototypeFilterForm(model: model, imports: imports, canMutate: canMutate)
                        #if os(iOS)
                        .navigationTitle("Filters")
                        #else
                        .navigationTitle("Categories")
                        #endif
                case .guideTime:
                    PrototypeGuideTimeForm(guideOffset: $guideOffset, goToNow: goToNow, guideStart: guideStart,
                                           lookbackDays: guideLookbackDays)
                        .navigationTitle("Guide time")
                case .sources, .addSource, .addPlaylist, .serverSetup:
                    if let sourceManagement {
                        sourceManagement(destination)
                    } else {
                        PrototypeSourcesForm(model: model, imports: imports, reload: reload) {
                            showGuide()
                            dismiss()
                        }
                        .navigationTitle("Live TV sources")
                    }
                case .program(let program):
                    if let channel = model.channel(id: program.channelID),
                       imports.isProgramSearchResultAvailable(program, catalog: model) {
                        LiveTVProgramDetailsView(
                            program: program, channelName: channel.name, now: model.now,
                            guideSourceName: imports.guideSources.first {
                                $0.id == imports.selectedSourceByChannel[program.channelID]
                            }?.source.name,
                            isFavorite: model.favoriteIDs.contains(program.channelID),
                            toggleFavorite: { model.toggleFavoriteWithFeedback(program.channelID) },
                            watchTitle: channelActionTitle ?? "Watch channel",
                            openLibraryItem: channel.source == .plozz ? openLibraryItem : nil,
                            replay: channel.canReplay(program, at: model.now) ? replay.map { action in
                                {
                                    guard canMutate(), imports.isProgramSearchResultAvailable(program, catalog: model)
                                    else { return }
                                    action(program)
                                    dismiss()
                                }
                            } : nil
                        ) {
                            guard imports.isProgramSearchResultAvailable(program, catalog: model) else { return }
                            tune(program.channelID)
                            dismiss()
                        }
                    } else {
                        ContentUnavailableView(
                            "Program details unavailable", systemImage: "calendar.badge.exclamationmark",
                            description: Text("This listing is no longer available in the guide.")
                        )
                    }
                }
            }
            #if os(iOS)
            .toolbarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                #if os(iOS)
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", systemImage: "xmark") { dismiss() }
                        .labelStyle(.iconOnly)
                        .accessibilityIdentifier("live-tv-close-sheet")
                }
                #else
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
                #endif
            }
            .background { AppBackground(palette: palette) }
        }
    }
}

private struct PrototypeGuideTimeForm: View {
    @Binding var guideOffset: TimeInterval
    let goToNow: () -> Void
    let guideStart: Date
    let lookbackDays: Int
    @Environment(\.dismiss) private var dismiss
    private var earliestOffset: TimeInterval { -Double(min(7, lookbackDays)) * 86_400 }

    var body: some View {
        LiveTVSettingsPage(title: "Guide time") {
            SettingsSectionGroup {
                Text(guideStart, format: .dateTime.weekday(.wide).month(.abbreviated).day())
                Button("Earlier", systemImage: "chevron.backward") {
                    guideOffset = max(earliestOffset, guideOffset - 7_200)
                    dismiss()
                }
                .buttonStyle(SettingsFormButtonStyle())
                .disabled(guideOffset <= earliestOffset)
                Button("Now", systemImage: "clock") {
                    goToNow()
                    dismiss()
                }
                .buttonStyle(SettingsFormButtonStyle())
                Button("Later", systemImage: "chevron.forward") {
                    guideOffset = min(604_800, guideOffset + 7_200)
                    dismiss()
                }
                .buttonStyle(SettingsFormButtonStyle())
                .disabled(guideOffset >= 604_800)
            }
        }
    }
}

private struct PrototypeFilterForm: View {
    @Bindable var model: LiveTVPrototypeModel
    let imports: LiveTVPrototypeImportModel
    let canMutate: () -> Bool

    var body: some View {
        LiveTVSettingsPage(title: "Categories") {
            SettingsSectionGroup {
                NavigationLink {
                    LiveTVChannelOrganizationView(model: model, imports: imports, canMutate: canMutate)
                } label: {
                    Label("Manage IPTV channels", systemImage: "slider.horizontal.3")
                }
                .buttonStyle(SettingsFormButtonStyle())
            }
            SettingsSectionGroup("Browse filters") {
                PrototypeSelectionLink(
                    title: "Category", selection: $model.category,
                    options: [nil] + model.categories.map(Optional.some)
                ) { category in
                    if let category { Text(category) }
                    else { Text("All categories") }
                }
                PrototypeSelectionLink(
                    title: "Language", selection: $model.language,
                    options: [nil] + model.languages.map(Optional.some)
                ) { language in
                    if let language { Text(language) }
                    else { Text("All languages") }
                }
                PrototypeSelectionLink(
                    title: "Country", selection: $model.country,
                    options: [nil] + model.countries.map(Optional.some)
                ) { country in
                    if let country { Text(country) }
                    else { Text("All countries") }
                }
                Toggle("Favorites only", isOn: $model.favoritesOnly)
                Toggle("Channels with a guide", isOn: $model.guideOnly)
                PrototypeSelectionLink(title: "Sort", selection: $model.sort, options: LiveTVPrototypeSort.allCases) {
                    if $0 == .channelNumber { Text("Channel number") }
                    else { Text("Name") }
                }
            }
            SettingsSectionGroup {
                Button("Reset filters") { model.resetFilters() }
                    .buttonStyle(SettingsFormButtonStyle())
                Text("\(model.visibleChannels.count) matching channels")
            }
        }
        #if os(tvOS)
        .toggleStyle(SettingsSwitchToggleStyle(flushLeading: false))
        #elseif os(iOS)
        .toggleStyle(SettingsSwitchToggleStyle())
        #endif
    }
}

struct PrototypeSelectionLink<Option: Hashable, OptionLabel: View>: View {
    let title: LocalizedStringKey
    @Binding var selection: Option
    let options: [Option]
    @ViewBuilder let optionLabel: (Option) -> OptionLabel

    var body: some View {
        NavigationLink {
            PrototypeSelectionList(title: title, selection: $selection, options: options, optionLabel: optionLabel)
                .navigationTitle(title)
        } label: {
            SettingsRowLabel(icon: nil, title: Text(title), trailing: {
                optionLabel(selection).settingsRowSecondary()
            })
        }
        .buttonStyle(SettingsFocusButtonStyle(size: .contained))
    }
}

struct PrototypeSelectionList<Option: Hashable, OptionLabel: View>: View {
    let title: LocalizedStringKey
    @Binding var selection: Option
    let options: [Option]
    @ViewBuilder let optionLabel: (Option) -> OptionLabel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            SettingsSectionGroup {
                ForEach(options, id: \.self) { option in
                    Button {
                        selection = option
                        dismiss()
                    } label: {
                        HStack {
                            optionLabel(option)
                            Spacer()
                            if option == selection { SettingsSelectionIndicator() }
                        }
                    }
                    .buttonStyle(SettingsFormButtonStyle())
                    .accessibilityAddTraits(option == selection ? .isSelected : [])
                }
            }
        }
        .navigationTitle(title)
        #if os(iOS)
        .toolbarTitleDisplayMode(.inline)
        #endif
    }
}

private struct PrototypeSourcesForm: View {
    @Bindable var model: LiveTVPrototypeModel
    let imports: LiveTVPrototypeImportModel
    let reload: () -> Void
    let showGuide: () -> Void
    @State private var selectionFailed = false

    var body: some View {
        Form {
            Section {
                ForEach(imports.playlistSources) { status in
                    Text(status.source.name).font(.headline)
                    PrototypeSourceAddress(url: status.source.playlistURL).font(.caption)
                }
                if imports.playlistSources.isEmpty, let url = imports.playlistURL {
                    Text("IPTV playlist").font(.headline)
                    PrototypeSourceAddress(url: url).font(.caption)
                }
                Text("\(imports.entryCount) playlist entries")
                Text("\(imports.skippedEntryCount) unsupported or duplicate entries skipped")
            } header: {
                Text("Channels")
            } footer: {
                Text("Stream variants can share a station name. Availability varies by channel and region.")
            }
            Section {
                Text("\(imports.matchedChannelCount) channel matches")
                Text("\(model.guideChannelCount) channels with listings · \(imports.programCount) programs")
                if let start = imports.coverageStart, let end = imports.coverageEnd {
                    Text(start..<end, format: .interval.day().month().hour().minute())
                }
                if let date = imports.lastGuideRefresh {
                    Text("Last refreshed: \(date, format: .dateTime.month().day().hour().minute())")
                }
                Button("Show channels with guide listings", systemImage: "calendar", action: showGuide)
                    .disabled(model.guideChannelCount == 0)
            } header: {
                Text("Program guide")
            } footer: {
                Text("Each channel uses one guide. Exact channel IDs take priority; equally strong matches prefer available listings, then the source order below. Unknown channels remain watchable.")
            }
            ForEach(imports.guideSources) { status in
                Section {
                    Toggle(isOn: Binding(
                        get: { imports.enabledSourceIDs.contains(status.id) },
                        set: { enabled in
                            do {
                                try imports.setSourceEnabled(status.id, enabled: enabled, into: model)
                                reload()
                            } catch {
                                selectionFailed = true
                            }
                        }
                    )) {
                        Text(status.source.name).font(.headline)
                    }
                    .accessibilityIdentifier("live-tv-guide-source-\(status.id)")
                    PrototypeSourceAddress(url: status.source.url).font(.caption)
                    PrototypeGuideSourceStatus(
                        status: status, enabled: imports.enabledSourceIDs.contains(status.id)
                    )
                }
            }
            Section {
                PrototypeImportStatus(imports: imports, listedChannels: model.guideChannelCount)
                if imports.playlistPhase == .failed {
                    if let failure = imports.playlistFailure { Text(failure.userDescription) }
                    Text("The playlist could not be loaded. Check your connection and retry. Any previously loaded channels remain available.")
                }
                if imports.guidePhase == .failed {
                    if let failure = imports.guideFailure { Text(failure.userDescription) }
                    Text("The guide could not be loaded or parsed. Retry later; this does not prevent watching channels.")
                }
                Button("Reload sources", systemImage: "arrow.clockwise", action: reload)
                    .disabled(imports.isLoading)
            }
            #if DEBUG
            Section {
                Toggle("5,000 rows for scrolling", isOn: $model.isLargeCatalog)
            } header: {
                Text("Browse testing")
            } footer: {
                Text("Repeats the imported channels into labeled copies; it does not add stations. Favorites and recently watched channels are saved separately for each profile.")
            }
            Section {
                Text("Channel history is separate from movie and episode progress. Jellyfin, Emby, and Plex can play channels from a configured Live TV server.")
            }
            #endif
        }
        #if os(iOS)
        .toggleStyle(SettingsSwitchToggleStyle())
        #endif
        .alert("Guide selection could not be applied", isPresented: $selectionFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Reload the sources and try again. Your channels remain available.")
        }
    }
}

struct PrototypeSourceAddress: View {
    let url: URL

    var body: some View {
        if let host = url.host {
            Text(host).privacySensitive()
        } else {
            Text("Source address unavailable")
        }
    }
}

struct PrototypeGuideSourceStatus: View {
    let status: LiveTVGuideSourceStatus
    let enabled: Bool

    var body: some View {
        if !enabled {
            Text("Disabled")
        } else {
            switch status.phase {
            case .idle:
                Text("Waiting to load")
            case .loading:
                Label("Loading guide", systemImage: "arrow.down.circle")
            case .loaded:
                Text("\(status.matchedChannelCount) channel matches · \(status.programCount) programs")
            case .failed:
                if let failure = status.failure { Text(failure.userDescription) }
                if status.lastRefresh != nil { Text("Keeping previously loaded listings") }
            }
            if let date = status.lastRefresh {
                Text("Last refreshed: \(date, format: .dateTime.month().day().hour().minute())")
                    .font(.caption)
            }
        }
    }
}
